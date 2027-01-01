import SwiftUI

struct TestPanel: View {
    let snapshot: Snapshot
    let finished: [TestHistory.Run]
    let clear: (String?) -> Void
    let openConversation: (Conversation) -> Void
    let quit: () -> Void
    var exits: [String: CleanupMotion.Frame] = [:]
    private let rowHeight: CGFloat = 48
    private let finishedHeight: CGFloat = 29
    private let groupInset: CGFloat = 6
    private let titleHeight: CGFloat = 18
    private let emptyHeight: CGFloat = 39
    private let headerHeight: CGFloat = 43
    private let inset: CGFloat = 16
    private let maxHeight: CGFloat = 441

    private var empty: Bool { snapshot.jobs.isEmpty && finished.isEmpty }
    private var running: [Job] { snapshot.jobs.filter(\.ticket.running) }
    private var waiting: [Job] { snapshot.jobs.filter { !$0.ticket.running } }

    // Collapse the group's title and outer spacing with its last row during cleanup.
    private var historyProgress: CGFloat {
        guard !finished.isEmpty else { return 0 }
        guard exits.count == finished.count else { return 1 }
        return 1 - (exits.values.map(\.collapse).min() ?? 0)
    }
    private var emptyProgress: CGFloat { snapshot.jobs.isEmpty ? 1 - historyProgress : 0 }
    private func height(for run: TestHistory.Run) -> CGFloat {
        finishedHeight * (1 - (exits[run.id]?.collapse ?? 0))
    }
    private var listHeight: CGFloat {
        let historyHeight = finished.reduce(CGFloat.zero) { $0 + height(for: $1) }
        let liveGroups: CGFloat = (running.isEmpty ? 0 : 1) + (waiting.isEmpty ? 0 : 1)
        let groupSpace = (titleHeight + 2 * groupInset) * (liveGroups + historyProgress)
        return (historyHeight + CGFloat(snapshot.jobs.count) * rowHeight + groupSpace + emptyHeight * emptyProgress).rounded()
    }
    var size: CGSize {
        let warning: CGFloat = snapshot.warning != nil && !empty ? 30 : 0
        return CGSize(width: 344, height: headerHeight + min(maxHeight, listHeight) + warning)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack(alignment: .top) {
                if listHeight > maxHeight {
                    ScrollView { rows }
                } else {
                    rows
                }
                if emptyProgress > 0 {
                    Text(snapshot.warning ?? "No tests or pushes in the queue")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(emptyProgress)
                }
            }
            .frame(height: min(maxHeight, listHeight), alignment: .top)
            if let warning = snapshot.warning, !empty {
                Text(warning).font(.caption).foregroundStyle(.secondary).frame(height: 30)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("Queue Monitor")
                .font(.system(size: 13.5, weight: .bold))
            Spacer()
            PanelButton(symbol: "eraser", label: "Clear all finished tests") { clear(nil) }
                .disabled(finished.count == exits.count)
            PanelButton(symbol: "power", label: "Quit Queue Monitor. Tests and pushes will continue.", action: quit)
        }
        .padding(.leading, inset)
        .padding(.trailing, inset - 6)
        .frame(height: headerHeight)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            if !snapshot.jobs.isEmpty {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(spacing: 0) {
                        if !running.isEmpty { jobGroup("Running", jobs: running, at: context.date) }
                        if !waiting.isEmpty {
                            jobGroup("Queued", jobs: waiting, at: context.date)
                                .overlay(alignment: .top) {
                                    if !running.isEmpty { groupDivider }
                                }
                        }
                    }
                }
            }
            if !finished.isEmpty {
                historyRows
                    .padding(.vertical, groupInset * historyProgress)
                    .overlay(alignment: .top) {
                        if !snapshot.jobs.isEmpty { groupDivider.opacity(historyProgress) }
                    }
            }
        }
    }

    private var groupDivider: some View {
        Divider().padding(.horizontal, inset)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, inset)
            .frame(height: titleHeight)
            .accessibilityAddTraits(.isHeader)
    }

    private func jobGroup(_ title: String, jobs: [Job], at date: Date) -> some View {
        VStack(spacing: 0) {
            sectionTitle(title)
            ForEach(jobs) { job in
                let row = JobRow(job: job, date: date)
                ConversationRow(link: job.conversation, agent: job.agent,
                                details: row.tooltip, open: openConversation) {
                    row.padding(.horizontal, inset).frame(height: rowHeight)
                }
                .modifier(RowHighlight(enabled: job.conversation != nil))
            }
        }
        .padding(.vertical, groupInset)
    }

    private var historyRows: some View {
        VStack(spacing: 0) {
            sectionTitle("Finished")
                .opacity(exits.count == finished.count ? exits.values.map(\.opacity).max() ?? 0 : 1)
                .frame(height: titleHeight * historyProgress)
                .accessibilityHidden(exits.count == finished.count)
            ForEach(finished) { run in
                HStack(spacing: 6) {
                    ConversationRow(link: run.conversation, agent: run.agent,
                                    details: "\(run.branch)\n\(run.status) · \(run.detail)", open: openConversation) {
                        HStack(spacing: 6) {
                            BranchLabel(agent: run.agent, branch: run.branch, checkout: run.source?.checkout,
                                        state: run.outcome == .failed ? .failed : .finished)
                                .accessibilityLabel("\(run.agent), \(run.branch), finished, \(run.status)")
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, inset)
                        .frame(height: height(for: run))
                    }
                    PanelButton(symbol: "eraser", label: "Clear finished test for \(run.branch)") {
                        clear(run.id)
                    }
                    .padding(.trailing, inset - 6)
                }
                .frame(height: height(for: run))
                .modifier(RowHighlight(enabled: run.conversation != nil))
                .opacity(exits[run.id]?.opacity ?? 1)
                .allowsHitTesting(exits[run.id] == nil)
                .accessibilityHidden(exits[run.id] != nil)
            }
        }
    }
}

private struct RowHighlight: ViewModifier {
    let enabled: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background(.primary.opacity(enabled && hovered ? 0.065 : 0))
            .onHover { hovered = $0 }
    }
}

private struct ConversationRow<Content: View>: View {
    let link: Conversation?
    let agent: String
    let details: String
    let open: (Conversation) -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        if let link {
            Button { open(link) } label: {
                content().contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open conversation in \(agent)\n\(details)")
            .accessibilityHint("Open conversation in \(agent)")
        } else {
            content().help("\(details)\nConversation unavailable")
        }
    }
}

private struct PanelButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(hovered && enabled ? .primary : .secondary)
                .frame(width: 24, height: 24)
                .background(.primary.opacity(hovered && enabled ? 0.09 : 0), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct AgentMark: View {
    enum Status { case queued, running, finished, failed }

    let agent: String
    let state: Status
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private static let claude = load("com.anthropic.claudefordesktop", "TrayIconTemplate@3x.png")
    private static let codex = load("com.openai.codex",
        "Spot.app/Contents/Resources/Package_MainDotTranscript.bundle/Contents/Resources/codex.svg")

    private static func load(_ id: String, _ path: String) -> NSImage? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let url = app.appendingPathComponent("Contents/Resources").appendingPathComponent(path)
        return NSImage(contentsOf: url)
    }

    private var tint: Color {
        if state == .failed { return .red }
        if state != .running { return .primary }
        return switch agent {
        case "Claude":
            scheme == .dark ? Color(red: 1, green: 0.55, blue: 0.37)
                            : Color(red: 0.78, green: 0.29, blue: 0.13)
        case "Codex":
            scheme == .dark ? Color(red: 0.34, green: 0.72, blue: 1)
                            : Color(red: 0.04, green: 0.39, blue: 0.86)
        default: .purple
        }
    }

    @ViewBuilder private var mark: some View {
        if let icon = agent == "Claude" ? Self.claude : agent == "Codex" ? Self.codex : nil {
            // Compensate for the different transparent insets in the two marks.
            let side: CGFloat = agent == "Claude" ? 19.5 : 16
            Rectangle()
                .frame(width: side, height: side)
                .mask {
                    Image(nsImage: icon).renderingMode(.template)
                        .resizable().scaledToFit().foregroundStyle(.white)
                }
        } else {
            Image(systemName: "flask.fill").font(.system(size: 11))
        }
    }

    var body: some View {
        if state == .running && !reduceMotion {
            // Use the same phase across rows, independent of the one-second timer.
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                let phase = context.date.timeIntervalSinceReferenceDate * 2 * .pi / 1.35
                let minimum = contrast == .increased ? 0.65 : 0.28
                let brightness = (1 + cos(phase)) / 2
                mark.foregroundStyle(tint).opacity(minimum + (1 - minimum) * brightness)
            }
        } else if state == .finished || state == .failed {
            mark.modifier(DetailStyle()).foregroundStyle(tint)
        } else {
            mark.foregroundStyle(tint)
        }
    }
}

private struct DetailStyle: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.foregroundStyle(.secondary)
            .opacity(contrast == .increased ? 1 : 0.70)
    }
}

private struct BranchLabel: View {
    let agent: String
    let branch: String
    let checkout: String?
    let state: AgentMark.Status

    private var title: some View {
        Text(branchTitle(branch, checkout: checkout))
            .allowsTightening(true)
            .minimumScaleFactor(0.96)
            .truncationMode(.middle)
    }

    var body: some View {
        HStack(spacing: 5) {
            AgentMark(agent: agent, state: state)
                .frame(width: 13, height: 16)
            if state == .finished || state == .failed {
                Text("/").modifier(DetailStyle())
                title.modifier(DetailStyle())
            } else {
                Text("/").foregroundStyle(.secondary)
                title
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(agent), \(branch)")
    }
}

private struct JobRow: View {
    let job: Job
    let date: Date
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            BranchLabel(agent: job.agent, branch: job.branch, checkout: job.ticket.folder,
                        state: job.ticket.running ? .running : .queued)
            HStack(spacing: 0) {
                Text(job.detail).allowsTightening(true).minimumScaleFactor(0.95)
                Spacer(minLength: 8)
                if let timing = job.timing(at: date) {
                    Text(timing).monospacedDigit().fixedSize()
                        .opacity(contrast == .increased ? 1 : 0.8)
                }
            }
            .font(.system(size: 10.5, weight: .medium))
            .modifier(DetailStyle())
        }
        .lineLimit(1)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel([job.branch, job.agent, job.detail, job.status, job.timing(at: date)]
            .compactMap { $0 }.joined(separator: ", "))
    }

    var tooltip: String {
        var lines = [job.branch, "\(job.agent) · \(job.status)\(job.partOfPush ? " for push to main" : "")"]
        if let estimate = job.estimate {
            lines.append(estimate.classes.isEmpty ? job.ticket.what : estimate.classes.joined(separator: ", "))
            lines.append("Estimated test time \(estimate.label) · \(estimate.basis)")
        } else {
            lines.append(job.ticket.what)
        }
        lines.append(job.ticket.folder)
        return lines.joined(separator: "\n")
    }
}
