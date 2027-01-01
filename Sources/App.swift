import AppKit
import SwiftUI

private actor Monitor {
    private var reader: QueueReader
    private var estimator: RuntimeEstimator

    init(project: URL) {
        reader = QueueReader(project: project)
        estimator = RuntimeEstimator(project: project)
    }

    func snapshot(tracking previous: [TestHistory.Run]) -> Snapshot {
        var snapshot = reader.read()
        snapshot.readResults(for: previous)
        estimator.apply(to: &snapshot)
        return snapshot
    }
}

@main
@MainActor
final class QueueMonitor: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var snapshot: Snapshot?
    private var host: NSHostingController<TestPanel>?
    private var displayLink: CADisplayLink?
    private var exits: [String: CleanupMotion] = [:]
    private var eventMonitors: [Any] = []
    private var closingID: UUID?
    private weak var fadingWindow: NSWindow?
    private var historyKey = ""
    private var history = TestHistory() {
        didSet {
            guard history != oldValue, let data = try? JSONEncoder().encode(history) else { return }
            UserDefaults.standard.set(data, forKey: historyKey)
        }
    }

    static func main() {
        let app = NSApplication.shared
        let delegate = QueueMonitor()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    private func chooseProject() -> URL? {
        let defaults = UserDefaults.standard
        if !CommandLine.arguments.contains("--choose-project"),
           let path = defaults.string(forKey: "projectPath"),
           QueueReader.isProject(URL(fileURLWithPath: path)) {
            return URL(fileURLWithPath: path, isDirectory: true)
        }

        let picker = NSOpenPanel()
        picker.title = "Queue Monitor"
        picker.message = "Choose the main Git checkout where your runner writes .git/turns tickets."
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.prompt = "Monitor"
        NSApp.activate()
        while picker.runModal() == .OK, let project = picker.url {
            if QueueReader.isProject(project) {
                defaults.set(project.path, forKey: "projectPath")
                return project
            }
            picker.message = "Choose a folder containing a .git directory. For a linked worktree, select the main checkout."
        }
        return nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let project = chooseProject() else {
            NSApp.terminate(nil)
            return
        }
        let monitor = Monitor(project: project)
        historyKey = "testHistory:" + project.path
        if let data = UserDefaults.standard.data(forKey: historyKey),
           let saved = try? JSONDecoder().decode(TestHistory.self, from: data) {
            history = saved
        }
        if let button = status.button {
            button.image = NSImage(systemSymbolName: "flask.fill", accessibilityDescription: "Queue Monitor")
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(toggle)
            button.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        }
        popover.behavior = .applicationDefined
        popover.delegate = self
        history.restoreLinks()
        update(Snapshot(warning: "Reading the queue…"))
        Task {
            while !Task.isCancelled {
                update(await monitor.snapshot(tracking: history.running))
                try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(150))
            }
        }
    }

    private func update(_ next: Snapshot) {
        guard next != snapshot else { return }
        snapshot = next
        history.observe(next)
        status.button?.title = " \(next.warning == nil ? String(next.jobs.count) : "!")"
        status.button?.toolTip = "Queue Monitor · \(next.warning ?? next.summary)"
        // Finish moving the rows that were on screen when cleanup began.
        if displayLink == nil { render() }
    }

    private func render() {
        guard let snapshot else { return }
        let panel = TestPanel(snapshot: snapshot, finished: history.finished, clear: { [weak self] id in
            self?.clear(id)
        }, openConversation: { [weak self] link in
            self?.openConversation(link)
        }, quit: { NSApp.terminate(nil) })
        if let host {
            host.rootView = panel
        } else {
            let controller = NSHostingController(rootView: panel)
            controller.sizingOptions = []
            popover.contentViewController = controller
            host = controller
        }
        resize(to: panel.size)
    }

    private func openConversation(_ link: Conversation) {
        let workspace = NSWorkspace.shared
        guard let app = workspace.urlForApplication(withBundleIdentifier: link.bundleID) else {
            NSSound.beep()
            return
        }
        dismiss()
        workspace.open([link.url], withApplicationAt: app, configuration: .init()) { _, error in
            if error != nil { Task { @MainActor in NSSound.beep() } }
        }
    }

    private func clear(_ id: String?) {
        guard let host else { return }
        let ids = Set(host.rootView.finished.map(\.id).filter { (id == nil || $0 == id) && exits[$0] == nil })
        guard !ids.isEmpty else { return }
        // Commit immediately. The visible copy can finish fading even if a
        // fresh snapshot adds another completed test in the meantime.
        history.dismiss(ids)
        let motion = CleanupMotion(start: CACurrentMediaTime(), count: ids.count,
                                   reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        for key in ids { exits[key] = motion }
        guard displayLink == nil else { return }
        let link = host.view.displayLink(target: self, selector: #selector(animateCleanup(_:)))
        displayLink = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func animateCleanup(_ link: CADisplayLink) {
        guard let host else { return }
        var panel = host.rootView
        panel.exits = exits.mapValues { $0.frame(at: link.targetTimestamp) }
        if panel.exits.values.allSatisfy({ $0.collapse == 1 }) {
            finishCleanup()
        } else {
            host.rootView = panel
            resize(to: panel.size)
        }
    }

    private func finishCleanup() {
        guard let displayLink else { return }
        displayLink.invalidate()
        exits.removeAll()
        render()
        self.displayLink = nil
    }

    private func resize(to size: CGSize) {
        guard popover.contentSize != size else { return }
        // During cleanup, a separate AppKit resize animation would lag behind the list.
        let previous = popover.animates
        if displayLink != nil { popover.animates = false }
        popover.contentSize = size
        popover.animates = previous
    }

    @objc private func toggle() {
        guard let button = status.button else { return }
        if closingID != nil, let window = host?.view.window {
            // A second click during the fade should reopen from its current opacity.
            closingID = nil
            window.ignoresMouseEvents = false
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.1
                window.animator().alphaValue = 1
            }
        } else if popover.isShown {
            dismiss()
        } else {
            popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            button.highlight(true)
        }
    }

    func popoverWillShow(_ notification: Notification) {
        // Global monitors see other apps' clicks. The local monitor handles
        // this app's events and leaves the status button to its own action.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            self?.dismiss()
        }) {
            eventMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [clicks, .keyDown], handler: { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                guard event.keyCode == 53 else { return event } // Escape
                dismiss()
                return nil
            }
            let toggleClick = event.type == .leftMouseDown && event.window === status.button?.window
            if event.window !== host?.view.window && !toggleClick {
                dismiss()
            }
            return event
        }) {
            eventMonitors.append(local)
        }
    }

    private func dismiss() {
        guard popover.isShown, closingID == nil else { return }
        guard let window = host?.view.window else {
            popover.close()
            return
        }
        let id = UUID()
        closingID = id
        fadingWindow = window
        window.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.09 : 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.closingID == id else { return }
                // Avoid a second, native close animation after the fade.
                self.popover.animates = false
                self.popover.close()
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        eventMonitors.forEach { NSEvent.removeMonitor($0) }
        eventMonitors.removeAll()
        closingID = nil
        fadingWindow?.alphaValue = 1
        fadingWindow?.ignoresMouseEvents = false
        fadingWindow = nil
        finishCleanup()
        status.button?.highlight(false)
    }
}
