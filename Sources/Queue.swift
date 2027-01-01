import Darwin
import Foundation

enum Lane: String, Sendable {
    case tests, push
}

func branchTitle(_ branch: String, checkout: String? = nil) -> String {
    // Older completed rows can predate recording the source branch.
    if branch.hasPrefix("Detached HEAD · ") {
        if let checkout, checkout.contains("/.git/turns/push-test-") { return "Push to main" }
        guard let checkout, checkout.contains("/.claude/worktrees/") else { return "Test run" }
        return branchTitle(URL(fileURLWithPath: checkout).lastPathComponent)
    }
    let parts = branch.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
    let hasAgent = parts.count == 2 && !parts[1].isEmpty && ["claude", "codex"].contains(parts[0].lowercased())
    var name = hasAgent ? String(parts[1]) : branch
    if let dash = name.lastIndex(of: "-"), dash != name.startIndex {
        let suffix = name[name.index(after: dash)...]
        let generated = suffix.count == 6 && suffix.allSatisfy(\.isHexDigit) && suffix.contains(where: \.isNumber)
        // Codex also uses the shorter worktree ID. Keep ordinary numbers such as release years.
        let worktree = suffix.count == 4 && checkout?.contains("/.codex/worktrees/\(suffix)/") == true
        if generated || worktree { name = String(name[..<dash]) }
    }
    return name
}

struct Ticket: Decodable, Equatable, Sendable {
    let who: String
    var folder: String
    let what: String
    let since: TimeInterval
    let running: Bool
    var trial: String?
    var places: Int?

    var parallelRunner: pid_t? {
        let prefix = "the tool's own ("
        guard what == "all the edit-mode tests", folder.hasPrefix(prefix), folder.hasSuffix(")"),
              let pid = pid_t(folder.dropFirst(prefix.count).dropLast()), pid > 0,
              let places, places > 0 else { return nil }
        return pid
    }

    // push_main.py records the source before building a temporary merge commit.
    var pushBranch: String? {
        let prefix = "putting ", suffix = " on main"
        guard what.hasPrefix(prefix), what.hasSuffix(suffix) else { return nil }
        let branch = what.dropFirst(prefix.count).dropLast(suffix.count)
        return branch.isEmpty || branch.contains(where: \.isWhitespace) ? nil : String(branch)
    }
}

struct Job: Identifiable, Equatable, Sendable {
    let id: String
    let lane: Lane
    let ticket: Ticket
    var branch: String
    var agent: String
    let pid: pid_t?
    var partOfPush = false
    var estimate: DurationEstimate?
    var conversation: Conversation?

    var isPush: Bool { lane == .push || partOfPush }

    var status: String {
        switch (lane, ticket.running) {
        case (.tests, true): "Running"
        case (.tests, false): "Queued"
        case (.push, true): "Push in progress"
        case (.push, false): "Push queued"
        }
    }

    var detail: String {
        if isPush { return "Push to main" }
        let parts = ticket.what.components(separatedBy: ", only ")
        if parts.count > 1 {
            let path = parts[1].prefix { $0 != ";" }.split(separator: ".")
            if path.count >= 2 {
                let name = String(path[path.count - 2])
                let count = estimate?.classes.count ?? 0
                return count > 1 ? "\(name) +\(count - 1)" : name
            }
        }
        switch parts[0] {
        case "edit-mode tests", "all the edit-mode tests": return "Edit Mode tests"
        case "play-mode tests": return "Play Mode tests"
        default: return ticket.what
        }
    }

    func elapsed(at date: Date) -> String? {
        guard lane == .tests, ticket.running else { return nil }
        let seconds = Int(max(0, date.timeIntervalSince1970 - ticket.since))
        if seconds >= 3600 { return "\(seconds / 3600)h \(seconds / 60 % 60)m" }
        if seconds >= 60 { return String(format: "%dm %02ds", seconds / 60, seconds % 60) }
        return "\(seconds)s"
    }

    func timing(at date: Date) -> String? {
        if !ticket.running { return estimate?.label }
        guard let elapsed = elapsed(at: date) else { return nil }
        guard let estimate else { return elapsed }
        return "\(elapsed) / \(estimate.label)"
    }
}

struct Snapshot: Equatable, Sendable {
    var jobs: [Job] = []
    var warning: String?
    var outcomes: [String: TestOutcome] = [:]
    var running: Int { jobs.filter(\.ticket.running).count }
    var summary: String { "\(running) running · \(jobs.count - running) queued" }

    mutating func readResults(for previous: [TestHistory.Run]) {
        guard warning == nil else { return }
        let liveIDs = Set(jobs.map(\.id))
        for run in previous where !liveIDs.contains(run.id) {
            outcomes[run.id] = run.source?.outcome ?? .unknown
        }
    }
}

struct TestHistory: Codable, Equatable {
    struct Run: Identifiable, Codable, Equatable, Sendable {
        let id: String
        let branch: String
        let detail: String
        var source: UnityRun?
        var outcome: TestOutcome?
        var conversation: Conversation?

        var status: String { (outcome ?? .unknown).rawValue }
        var agent: String {
            // Saved rows already include the sender in their tooltip detail.
            let sender = detail.components(separatedBy: " · ")[0]
            if sender == "Claude" || sender == "Codex" { return sender }
            return QueueReader.inferAgent(source?.checkout ?? "", branch)
        }
    }

    private(set) var running: [Run] = []
    private(set) var finished: [Run] = []

    mutating func restoreLinks() {
        for i in finished.indices where finished[i].conversation == nil {
            let run = finished[i]
            guard let source = run.source else { continue }
            finished[i].conversation = Conversation.resolve(agent: run.agent, agentPID: nil,
                checkout: source.checkout, since: source.since)
        }
    }

    mutating func observe(_ snapshot: Snapshot) {
        // A queued ticket changes identity when it gets a slot. Only track actual
        // test runs, including the test phase of a push, never the push itself.
        guard snapshot.warning == nil else { return }
        let current = snapshot.jobs.compactMap { job -> Run? in
            guard job.lane == .tests && job.ticket.running else { return nil }
            let task = job.partOfPush ? "Push to main" : job.ticket.what
            return Run(id: job.id, branch: job.branch, detail: "\(job.agent) · \(task)", source: UnityRun(job),
                       conversation: job.conversation ?? running.first { $0.id == job.id }?.conversation)
        }
        guard current != running else { return }
        let liveIDs = Set(current.map(\.id))
        finished.removeAll { liveIDs.contains($0.id) }
        let completed = running.filter { !liveIDs.contains($0.id) }.map { run in
            var completed = run
            completed.outcome = snapshot.outcomes[run.id] ?? .unknown
            return completed
        }
        finished.insert(contentsOf: completed, at: 0)
        running = current
    }

    mutating func dismiss(_ ids: Set<String>) {
        finished.removeAll { ids.contains($0.id) }
    }
}

struct Owner: Sendable {
    var pid: pid_t?
    var agent: String?
    var agentPID: pid_t?
    var parallelCheckout: String?
    var conversation: Conversation?

    // Look only at processes holding this ticket and their parents. Never read command
    // arguments or environments. A push and its own Unity run share a Python PID.
    static func find(_ url: URL) -> Owner {
        var pids = [pid_t](repeating: 0, count: 16)
        let bytes = pids.withUnsafeMutableBytes { buffer in
            proc_listpidspath(UInt32(PROC_UID_ONLY), getuid(), url.path, 0,
                              buffer.baseAddress, Int32(buffer.count))
        }
        for pid in pids.prefix(max(0, Int(bytes)) / MemoryLayout<pid_t>.size) where pid != getpid() {
            guard let name = executable(pid), name.hasPrefix("python") else { continue }
            var parent = pid
            for _ in 0..<16 {
                var info = proc_bsdshortinfo()
                let size = Int32(MemoryLayout.size(ofValue: info))
                guard proc_pidinfo(parent, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { break }
                parent = pid_t(info.pbsi_ppid)
                guard parent > 1, let name = executable(parent) else { break }
                if name == "claude" { return Owner(pid: pid, agent: "Claude", agentPID: parent) }
                if name == "codex" || name == "chatgpt" { return Owner(pid: pid, agent: "Codex") }
            }
            return Owner(pid: pid)
        }
        return Owner()
    }

    private static func executable(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let count = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard count > 0 else { return nil }
        return buffer.withUnsafeBufferPointer { path in
            URL(fileURLWithPath: String(cString: path.baseAddress!)).lastPathComponent.lowercased()
        }
    }
}

struct QueueReader {
    static func isProject(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return url.isFileURL && FileManager.default.fileExists(
            atPath: url.appendingPathComponent(".git").path, isDirectory: &directory
        ) && directory.boolValue
    }

    let root: URL
    private let lookup: (URL) -> Owner
    private var owners: [String: Owner] = [:]

    init(project: URL, lookup: @escaping (URL) -> Owner = Owner.find) {
        root = project.appendingPathComponent(".git/turns")
        self.lookup = lookup
    }

    mutating func read() -> Snapshot {
        var result = Snapshot()
        var active: [String: Owner] = [:]
        var jobs: [Job] = []
        for lane in [Lane.tests, .push] {
            let directory = root.appendingPathComponent(lane.rawValue)
            do {
                let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                for file in files.filter({ $0.pathExtension == "ticket" }).sorted(by: { $0.path < $1.path }) {
                    do {
                        guard var ticket = try Self.readTicket(file) else { continue }
                        let id = "\(file.path)-\(ticket.since)"
                        var owner = owners[id] ?? lookup(file)
                        // A parallel run reserves Unity slots with a label instead of a path.
                        // Its logs and source branch still belong to the launching checkout.
                        if !ticket.folder.hasPrefix("/") {
                            guard lane == .tests, let pid = ticket.parallelRunner,
                                  owner.pid == nil || owner.pid == pid else { throw POSIXError(.EINVAL) }
                            guard let checkout = owner.parallelCheckout ?? parallelCheckout(for: ticket, pid: pid) else {
                                result.warning = "Can’t identify the checkout for \(ticket.who)"
                                continue
                            }
                            ticket.folder = checkout
                            owner.parallelCheckout = checkout
                            owner.pid = pid
                        }
                        let branch = (lane == .push ? ticket.pushBranch : nil) ?? Self.branch(for: ticket)
                        let agent = owner.agent ?? Self.inferAgent(ticket.folder, branch)
                        if owners[id] == nil {
                            owner.conversation = Conversation.resolve(agent: agent, agentPID: owner.agentPID,
                                checkout: ticket.folder, since: ticket.since)
                        }
                        active[id] = owner
                        jobs.append(Job(id: id, lane: lane, ticket: ticket, branch: branch,
                                        agent: agent, pid: owner.pid, conversation: owner.conversation))
                    } catch {
                        result.warning = "Couldn’t read \(lane.rawValue)/\(file.lastPathComponent)"
                    }
                }
            } catch {
                if (error as NSError).code == NSFileReadNoSuchFileError {
                    if !FileManager.default.fileExists(atPath: root.deletingLastPathComponent().path) {
                        result.warning = "Project repository unavailable"
                    }
                } else {
                    result.warning = "Can’t access the \(lane.rawValue) queue"
                }
            }
        }
        owners = active
        // Keep the test's position and timer while its parent push holds both tickets.
        var visible = jobs.filter { $0.lane == .tests }
        for job in jobs where job.lane == .push {
            let matches = visible.indices.filter { index in
                let test = visible[index]
                guard !test.isPush && job.ticket.running else { return false }
                if let a = test.pid, let b = job.pid { return a == b }
                guard ["edit-mode tests", "all the edit-mode tests"].contains(test.ticket.what), test.ticket.since >= job.ticket.since else { return false }
                if test.ticket.folder == job.ticket.folder { return true }
                guard let trial = job.ticket.trial, test.ticket.who == job.ticket.who,
                      test.ticket.folder.hasPrefix(root.path + "/push-test-") else { return false }
                let git = Self.gitDirectory(for: URL(fileURLWithPath: test.ticket.folder, isDirectory: true))
                return Self.line(git.appendingPathComponent("HEAD")) == trial
            }
            if matches.count == 1, let match = matches.first {
                // Keep Unity's checkout for results, but identify the work by its source.
                visible[match].partOfPush = true
                visible[match].branch = job.branch
                if job.agent != "Unknown" { visible[match].agent = job.agent }
                visible[match].conversation = job.conversation ?? visible[match].conversation
            } else {
                visible.append(job)
            }
        }
        result.jobs = visible.filter(\.ticket.running) + visible.filter { !$0.ticket.running }
        return result
    }

    private func parallelCheckout(for ticket: Ticket, pid: pid_t) -> String? {
        let project = root.deletingLastPathComponent().deletingLastPathComponent()
        let candidates = Self.checkouts(in: project).filter { $0.lastPathComponent == ticket.who }
        if candidates.count == 1 { return candidates[0].path }
        // Several Codex worktrees can share a name. Only use a unique runner log.
        let matches = candidates.filter { checkout in
            UnityRun.folders(in: checkout).contains { folder in
                guard folder.lastPathComponent.hasSuffix("-\(pid)"),
                      let created = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate
                else { return false }
                return created.timeIntervalSince1970 >= ticket.since - 1
            }
        }
        return matches.count == 1 ? matches[0].path : nil
    }

    private static func readTicket(_ file: URL) throws -> Ticket? {
        // turns.py owns an exclusive lock for the lifetime of the ticket. Probe it
        // without waiting, after reading, so a newly created empty file is left alone.
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(.EIO)
        }
        let handle = FileHandle(fileDescriptor: fd)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 65536), !data.isEmpty else { return nil }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 { return nil } // abandoned, leave cleanup to turns.py
        guard errno == EWOULDBLOCK else { throw POSIXError(.EIO) }
        let ticket = try JSONDecoder().decode(Ticket.self, from: data)
        guard ticket.since >= 0 else { throw POSIXError(.EINVAL) }
        return ticket
    }

    private static func line(_ file: URL) -> String? {
        try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func checkouts(in project: URL) -> [URL] {
        let git = project.appendingPathComponent(".git/worktrees")
        let worktrees = (try? FileManager.default.contentsOfDirectory(at: git, includingPropertiesForKeys: nil)) ?? []
        var checkouts = [project]
        for worktree in worktrees {
            if let path = try? String(contentsOf: worktree.appendingPathComponent("gitdir"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines), path.hasSuffix("/.git") {
                checkouts.append(URL(fileURLWithPath: path).deletingLastPathComponent())
            }
        }
        return checkouts
    }

    static func gitDirectory(for folder: URL) -> URL {
        let git = folder.appendingPathComponent(".git")
        if let pointer = line(git), pointer.hasPrefix("gitdir: ") {
            return URL(fileURLWithPath: String(pointer.dropFirst(8)), relativeTo: folder)
        }
        return git
    }

    static func branch(for ticket: Ticket) -> String {
        let folder = URL(fileURLWithPath: ticket.folder, isDirectory: true)
        let git = gitDirectory(for: folder)
        guard let head = line(git.appendingPathComponent("HEAD")), !head.isEmpty else { return ticket.who }
        if head.hasPrefix("ref: refs/heads/") { return String(head.dropFirst("ref: refs/heads/".count)) }
        let label = folder.deletingLastPathComponent().lastPathComponent
        if ticket.folder.contains("/.codex/worktrees/") { return "Worktree \(label) · \(head.prefix(8))" }
        return ticket.who.isEmpty ? folder.lastPathComponent : ticket.who
    }

    static func inferAgent(_ folder: String, _ branch: String) -> String {
        if folder.contains("/.claude/") { return "Claude" }
        if folder.contains("/.codex/") { return "Codex" }
        if branch.lowercased().hasPrefix("claude/") { return "Claude" }
        if branch.lowercased().hasPrefix("codex/") { return "Codex" }
        return "Unknown"
    }
}
