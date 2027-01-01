import Foundation
import Darwin

@main
struct QueueTests {
    static func testClaudeLinks(in home: URL) throws {
        let sessions = home.appendingPathComponent(".claude/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let worktree = home.appendingPathComponent(".claude/worktrees/example").path
        func write(_ pid: Int, _ host: String) throws {
            let data = try JSONSerialization.data(withJSONObject: [
                "pid": pid, "startedAt": 2000, "cwd": worktree, "hostSessionId": host
            ])
            try data.write(to: sessions.appendingPathComponent("\(pid).json"))
        }
        func link(_ pid: pid_t?, at time: Double = 5) -> Conversation? {
            Conversation.resolve(agent: "Claude", agentPID: pid, checkout: worktree, since: time, home: home)
        }
        let first = UUID(), second = UUID()
        try write(1, "local_\(first)")
        precondition(link(1) == .claude(first) && link(nil) == .claude(first))
        precondition(link(1)?.url.absoluteString == "claude://code/continue?session=local_\(first.uuidString.lowercased())")
        precondition(link(1, at: 1) == nil && link(9) == nil)
        try write(2, "local_\(second)")
        precondition(link(2) == .claude(second) && link(nil) == nil)
        try write(3, "local_\(first)&other=1")
        precondition(link(3) == nil)
        try write(4, first.uuidString)
        precondition(link(4) == nil)
    }

    static func main() throws {
        testCleanupMotion()
        try testEstimates()
        try testOutcomes()
        try testParallelRun()
        let files = FileManager.default
        let repo = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: repo) }
        try testClaudeLinks(in: repo)
        let git = repo.appendingPathComponent(".git")
        let tests = git.appendingPathComponent("turns/tests")
        let push = git.appendingPathComponent("turns/push")
        let codex = repo.appendingPathComponent(".codex/worktrees/1234/project")
        let linked = git.appendingPathComponent("worktrees/project")
        var reader = QueueReader(project: repo) { file in
            let number = Int32(file.deletingPathExtension().lastPathComponent)!
            return Owner(pid: number, agent: number == 1 ? "Claude" : nil)
        }
        precondition(!QueueReader.isProject(repo))
        precondition(reader.read().warning != nil)
        for url in [git, codex, linked] {
            try files.createDirectory(at: url, withIntermediateDirectories: true)
        }
        precondition(QueueReader.isProject(repo))
        precondition(reader.read() == Snapshot())
        for url in [tests, push] {
            try files.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try Data("ref: refs/heads/main\n".utf8).write(to: git.appendingPathComponent("HEAD"))
        try Data("gitdir: \(linked.path)\n".utf8).write(to: codex.appendingPathComponent(".git"))
        try Data("abcd1234abcdef\n".utf8).write(to: linked.appendingPathComponent("HEAD"))
        precondition(!QueueReader.isProject(codex))
        let thread = UUID()
        let metadata = linked.appendingPathComponent("codex-thread.json")
        try JSONSerialization.data(withJSONObject: ["ownerThreadId": thread.uuidString]).write(to: metadata)
        var handles = [FileHandle]()
        defer { handles.forEach { try? $0.close() } }

        func add(_ directory: URL, _ number: Int, _ folder: URL, _ running: Bool,
                 _ since: Int, _ what: String, who: String? = nil, trial: String? = nil) throws -> FileHandle {
            let url = directory.appendingPathComponent(String(format: "%08d.ticket", number))
            var fields: [String: Any] = [
                "folder": folder.path, "who": who ?? folder.lastPathComponent, "what": what,
                "running": running, "since": since
            ]
            fields["trial"] = trial
            let data = try JSONSerialization.data(withJSONObject: fields)
            try data.write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            precondition(flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0)
            handles.append(handle)
            return handle
        }
        let main = try add(tests, 1, repo, true, 12, "edit-mode tests")
        let nested = try add(push, 1, repo, true, 10, "putting main on main")
        let queued = try add(tests, 2, codex, false, 20, "edit-mode tests, only A.PlayerTests.First")
        _ = try add(push, 3, repo, false, 22, "putting main on main")
        _ = try add(tests, 4, repo, true, 24, "play-mode tests")
        let first = reader.read()
        precondition(first.warning == nil && first.summary == "2 running · 2 queued")
        precondition(first.jobs.map(\.pid) == [1, 4, 2, 3])
        precondition(first.jobs.map(\.isPush) == [true, false, false, true])
        precondition(first.jobs[0].detail == "Push to main" && first.jobs[0].agent == "Claude")
        precondition(first.jobs[0].branch == "main" && first.jobs[1].agent == "Unknown")
        let job = first.jobs[2]
        precondition(job.conversation == .codex(thread))
        precondition(job.conversation?.url.absoluteString == "codex://threads/\(thread.uuidString.lowercased())")
        precondition(first.jobs[1].conversation == nil)
        precondition(job.agent == "Codex" && job.branch == "Worktree 1234 · abcd1234")
        precondition(job.detail == "PlayerTests" && job.status == "Queued")
        precondition(first.jobs[3].detail == "Push to main" && first.jobs[3].status == "Push queued")
        var waitingForPushTests = job
        waitingForPushTests.partOfPush = true
        precondition(waitingForPushTests.detail == "Push to main" && waitingForPushTests.status == "Queued")
        precondition(job.elapsed(at: .now) == nil && first.jobs[3].elapsed(at: .now) == nil)
        let running = first.jobs[0]
        precondition(running.elapsed(at: Date(timeIntervalSince1970: 75)) == "1m 03s")
        precondition(running.elapsed(at: Date(timeIntervalSince1970: 0)) == "0s")
        precondition(running.elapsed(at: Date(timeIntervalSince1970: 7272)) == "2h 1m")
        precondition(QueueReader.inferAgent("/tmp", "claude/fix") == "Claude")
        precondition(QueueReader.inferAgent("/tmp", "codex/feature") == "Codex")
        precondition(branchTitle("claude/fix") == "fix")
        precondition(branchTitle("claude/player-save-menu-a1b2c3") == "player-save-menu")
        precondition(branchTitle("claude/scene-load-screen-d4e5f6") == "scene-load-screen")
        precondition(branchTitle("codex/player-respawn-1234", checkout: codex.path) == "player-respawn")
        precondition(branchTitle("codex/level-update-2026", checkout: codex.path) == "level-update-2026")
        precondition(branchTitle("claude/player-input-guard") == "player-input-guard")
        precondition(branchTitle("claude/level-facade") == "level-facade")
        precondition(branchTitle("example-a1b2c3-test") == "example-a1b2c3-test")
        precondition(branchTitle("codex/feature/PlayerTests") == "feature/PlayerTests")
        precondition(branchTitle("feature/claude/fix") == "feature/claude/fix")
        precondition(branchTitle("main") == "main")
        precondition(branchTitle(job.branch) == job.branch)

        var history = TestHistory()
        history.observe(first)
        history.observe(Snapshot(warning: "Temporary read error"))
        precondition(history.finished.isEmpty)

        // turns.py rewrites the ticket in place when it grants a slot.
        try main.close()
        let afterTest = reader.read()
        precondition(afterTest.jobs.first?.pid == 4)
        precondition(afterTest.jobs.contains { $0.pid == 1 && $0.lane == .push })
        history.observe(afterTest)
        precondition(history.finished.map(\.id) == [running.id])
        try nested.close()
        try queued.truncate(atOffset: 0)
        try queued.seek(toOffset: 0)
        try queued.write(contentsOf: Data("{".utf8))
        precondition(reader.read().warning != nil)
        try queued.truncate(atOffset: 0)
        try queued.seek(toOffset: 0)
        try queued.write(contentsOf: try JSONSerialization.data(withJSONObject: [
            "folder": codex.path, "who": "project", "running": true, "since": 110, "what": "edit-mode tests"
        ]))
        let next = reader.read()
        precondition(next.jobs[0].conversation == .codex(thread))
        try Data(#"{"ownerThreadId":"invalid"}"#.utf8).write(to: metadata)
        precondition(Conversation.resolve(agent: "Codex", agentPID: nil, checkout: codex.path, since: 110) == nil)
        precondition(reader.read().jobs[0].conversation == .codex(thread))
        precondition(next.warning == nil && next.jobs.map(\.pid) == [2, 4, 3])
        precondition(next.jobs.first?.elapsed(at: Date(timeIntervalSince1970: 113)) == "3s")
        history.observe(next)
        precondition(history.finished.count == 1, "Starting tests and ending pushes must not add rows")
        let restored = try JSONDecoder().decode(TestHistory.self, from: JSONEncoder().encode(history))
        precondition(restored == history)
        history = restored
        try queued.close()
        let last = reader.read()
        precondition(last.jobs.map(\.pid) == [4, 3])
        history.observe(last)
        history.observe(last)
        precondition(history.finished.map(\.id) == [next.jobs[0].id, running.id])
        precondition(history.finished.map(\.agent) == ["Codex", "Claude"])
        let saved = try JSONDecoder().decode(TestHistory.self, from: JSONEncoder().encode(history))
        precondition(saved.finished.first?.conversation == .codex(thread))
        precondition(history.finished.first?.source?.checkout == codex.path)
        history.dismiss([running.id])
        precondition(history.finished.map(\.id) == [next.jobs[0].id])
        history.dismiss(Set(history.finished.map(\.id)))
        history.observe(last)
        precondition(history.finished.isEmpty)
        precondition(reader.read() == last, "Clearing history must not affect either queue")
        history.observe(Snapshot())
        precondition(history.finished.map(\.id) == [first.jobs[1].id], "Only the running test finished")
        history.observe(first)
        history.observe(Snapshot())
        precondition(history.finished.map(\.branch) == ["main", "main"])
        history.dismiss([first.jobs[1].id])
        precondition(history.finished.map(\.id) == [running.id], "Repeated branches need independent cleanup")
        let remaining = try files.contentsOfDirectory(atPath: tests.path)
        precondition(remaining.count == 3, "Abandoned tickets must remain untouched")

        // The checkout, the original branch and the temporary merge can all have different names.
        let temporary = git.appendingPathComponent("turns/push-test-1")
        let tempGit = temporary.appendingPathComponent(".git")
        try files.createDirectory(at: tempGit, withIntermediateDirectories: true)
        let commit = "a1b2c3d4" + String(repeating: "0", count: 32)
        try Data(commit.utf8).write(to: tempGit.appendingPathComponent("HEAD"))
        let branch = "codex/menu-navigation-b2c3d4"
        try JSONSerialization.data(withJSONObject: ["ownerThreadId": thread.uuidString]).write(to: metadata)
        _ = try add(push, 5, codex, true, 119, "putting \(branch) on main", trial: commit)
        _ = try add(tests, 5, temporary, true, 120, "edit-mode tests", who: codex.lastPathComponent)
        let merged = reader.read().jobs.filter { $0.pid == 5 }
        precondition(merged.count == 1 && merged[0].partOfPush && merged[0].conversation == .codex(thread))
        precondition(merged[0].branch == branch && branchTitle(merged[0].branch) == "menu-navigation")
        precondition(merged[0].ticket.folder == temporary.path && merged[0].ticket.since == 120)
        var withoutPID = QueueReader(project: repo) { _ in Owner() }
        precondition(withoutPID.read().jobs.contains { $0.partOfPush && $0.branch == branch })
        try Data("different".utf8).write(to: tempGit.appendingPathComponent("HEAD"))
        precondition(!withoutPID.read().jobs.contains { $0.partOfPush && $0.branch == branch })
        history.observe(Snapshot(jobs: merged))
        history.observe(Snapshot())
        precondition(history.finished.first?.branch == branch)
        precondition(branchTitle("Detached HEAD · a1b2c3d4", checkout: temporary.path) == "Push to main")
        print("Passed queue, runtime estimates, timing, attribution, history, outcomes, cleanup motion and read-only checks")
    }

    static func testParallelRun() throws {
        let files = FileManager.default
        let repo = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: repo) }
        let queue = repo.appendingPathComponent(".git/turns/tests")
        let tree = repo.appendingPathComponent("work")
        let git = repo.appendingPathComponent(".git/worktrees/work")
        let logs = tree.appendingPathComponent("Logs/tests/20250101-121500-444")
        for dir in [queue, git, logs] { try files.createDirectory(at: dir, withIntermediateDirectories: true) }
        try Data("\(tree.path)/.git\n".utf8).write(to: git.appendingPathComponent("gitdir"))
        try Data("gitdir: \(git.path)\n".utf8).write(to: tree.appendingPathComponent(".git"))
        try Data("ref: refs/heads/claude/work\n".utf8).write(to: git.appendingPathComponent("HEAD"))
        let file = queue.appendingPathComponent("00000005.ticket")
        let data = try JSONSerialization.data(withJSONObject: [
            "who": "work", "folder": "the tool's own (444)", "what": "all the edit-mode tests",
            "running": true, "since": Date().timeIntervalSince1970 - 10, "places": 4
        ])
        try data.write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        precondition(flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0)
        var reader = QueueReader(project: repo) { _ in Owner(pid: 444) }
        var snapshot = reader.read()
        precondition(snapshot.warning == nil && snapshot.jobs.count == 1)
        precondition(snapshot.jobs[0].branch == "claude/work" && snapshot.jobs[0].detail == "Edit Mode tests")
        precondition(reader.read() == snapshot)
        var estimator = RuntimeEstimator(project: repo)
        estimator.apply(to: &snapshot)
        precondition(snapshot.jobs[0].estimate?.label == "~5min")
        var history = TestHistory()
        history.observe(snapshot)
        let restored = try JSONDecoder().decode(TestHistory.self, from: JSONEncoder().encode(history))
        let source = restored.running[0].source!
        precondition(source.folder?.lastPathComponent == logs.lastPathComponent)
        func result(_ n: Int, _ state: String) throws {
            let part = logs.appendingPathComponent(String(n))
            try files.createDirectory(at: part, withIntermediateDirectories: true)
            try Data("<test-run result=\"\(state)\"/>".utf8).write(to: part.appendingPathComponent("results.xml"))
        }
        for n in 1...3 { try result(n, "Passed") }
        precondition(source.outcome == .unknown)
        try result(4, "Passed")
        precondition(source.outcome == .passed)
        try result(3, "Failed")
        try handle.close()
        var end = reader.read()
        end.readResults(for: restored.running)
        history.observe(end)
        precondition(history.finished.count == 1 && history.finished[0].outcome == .failed)
        let after = try Data(contentsOf: file)
        precondition(data == after)
    }

    static func testOutcomes() throws {
        let files = FileManager.default
        let repo = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: repo) }
        let failed = repo.appendingPathComponent("Logs/tests/20250102-120000-101")
        let passed = repo.appendingPathComponent("Logs/tests/20250102-120001-102")
        for folder in [failed, passed] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let since = try failed.resourceValues(forKeys: [.creationDateKey]).creationDate!.timeIntervalSince1970
        let ticket = Ticket(who: "demo", folder: repo.path, what: "edit-mode tests", since: since, running: true)
        let push = Job(id: "push-test", lane: .tests, ticket: ticket, branch: "main", agent: "Claude",
                       pid: 101, partOfPush: true)
        let retry = Job(id: "retry", lane: .tests, ticket: ticket, branch: "main", agent: "Claude", pid: 102)
        var history = TestHistory()
        history.observe(Snapshot(jobs: [push]))
        history = try JSONDecoder().decode(TestHistory.self, from: JSONEncoder().encode(history))
        let xml = failed.appendingPathComponent("results.xml")
        try Data(#"<test-run result="Failed(Child)" failed="1" passed="25"/>"#.utf8).write(to: xml)
        try Data(#"<test-run result="Skipped:Ignored" failed="0" passed="4" skipped="1"/>"#.utf8)
            .write(to: passed.appendingPathComponent("results.xml"))
        var next = Snapshot(jobs: [retry])
        next.readResults(for: history.running)
        history.observe(next)
        precondition(history.finished.first?.outcome == .failed)
        var end = Snapshot()
        end.readResults(for: history.running)
        history.observe(end)
        history = try JSONDecoder().decode(TestHistory.self, from: JSONEncoder().encode(history))
        precondition(history.finished.map(\.outcome) == [.passed, .failed])

        try Data(#"<test-run failed="2"/>"#.utf8).write(to: xml)
        precondition(TestResults.read(failed)?.outcome == .failed)
        try Data(#"<test-run result="Failed">"#.utf8).write(to: xml)
        precondition(TestResults.read(failed) == nil)
        let missing = Job(id: "missing", lane: .tests, ticket: ticket, branch: "main", agent: "Claude", pid: 103)
        precondition(UnityRun(missing).folder == nil)
        let legacy = Data(#"{"running":[],"finished":[{"id":"old","branch":"main","detail":"Claude"}]}"#.utf8)
        let restored = try JSONDecoder().decode(TestHistory.self, from: legacy)
        precondition(restored.finished.first?.status == "Result unavailable")
    }

    static func testEstimates() throws {
        let files = FileManager.default
        let project = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: project) }
        let tree = project.appendingPathComponent("other")
        let link = project.appendingPathComponent(".git/worktrees/other")
        let past = tree.appendingPathComponent("Logs/tests/20250101-080000-1")
        let running = project.appendingPathComponent("Logs/tests/20250102-080000-2")
        for dir in [link, past, running] { try files.createDirectory(at: dir, withIntermediateDirectories: true) }
        try Data("\(tree.path)/.git\n".utf8).write(to: link.appendingPathComponent("gitdir"))

        let a = "Game.Tests.MenuTests.First"
        let b = "Game.Tests.InputTests.Second"
        let methods: Set<String> = [a,b]
        let play = TestSelection(mode: .play, methods: methods)
        let header = "-runTests\n-testPlatform\nPlayMode\n-testFilter\n"
        let oldLog = past.appendingPathComponent("unity.log")
        try Data("\(header)\(a);\(b)\n-testResults\nresults.xml".utf8).write(to: oldLog)
        let xml = """
        <test-run duration="22">
          <test-case classname="Game.Tests.MenuTests" methodname="First" result="Passed" duration="3"/>
          <test-case classname="Game.Tests.MenuTests" methodname="First" result="Passed" duration="4"/>
          <test-case classname="Game.Tests.InputTests" methodname="Second" result="Failed" duration="15"/>
          <test-case classname="Game.Tests.InputTests" methodname="Second" result="Skipped" duration="99"/>
        </test-run>
        """
        try Data(xml.utf8).write(to: past.appendingPathComponent("results.xml"))
        let created = try past.resourceValues(forKeys: [.creationDateKey]).creationDate!
        try files.setAttributes([.modificationDate: created.addingTimeInterval(62)], ofItemAtPath: oldLog.path)
        let sample = TimingSample.read(past)!
        precondition(sample.selection.mode == play.mode && sample.selection.methods == methods)
        precondition(sample.methods == [a: 7, b: 15])
        let model = TimingModel(samples: [sample])
        let subset = model.predict(TestSelection(mode: .play, methods: [a]))
        precondition(abs(subset.seconds - 47) < 0.1 && subset.label == "~1min")
        precondition(DurationEstimate(seconds: 120, basis: "").label == "~2min")
        precondition(DurationEstimate(seconds: 123, basis: "").label == "~3min")
        let unseen = model.predict(TestSelection(mode: .play, methods: [a + "New"]))
        precondition(abs(unseen.seconds - 47) < 0.1)
        precondition(model.predict(TestSelection(mode: .edit, methods: methods)).seconds != sample.wall)
        let full = TestSelection(mode: .edit, methods: [])
        let runs = [1150.0,1200,1800].map { TimingSample(selection: full, wall: $0, duration: $0-10, methods: [:]) }
        let fullPrediction = TimingModel(samples: runs).predict(full)
        precondition(fullPrediction.label == "~20min")
        precondition(model.predict(full).seconds == 1200)

        let since = try running.resourceValues(forKeys: [.creationDateKey]).creationDate!.timeIntervalSince1970
        let ticket = Ticket(who:"demo", folder:project.path, what:"play-mode tests, only \(a);\(b)", since:since, running:true)
        let live = Job(id:"live", lane:.tests, ticket:ticket, branch:"main", agent:"Codex", pid:2)
        let push = Job(id:"push", lane:.push, ticket:ticket, branch:"main", agent:"Codex", pid:2)
        let queued = Ticket(who:"demo", folder:project.path, what:"edit-mode tests", since:since, running:false)
        let waiting = Job(id:"waiting", lane:.tests, ticket:queued, branch:"main", agent:"Claude", pid:3)
        let newLog = running.appendingPathComponent("unity.log")
        try Data("\(header)\(b);\(a)\n-testResults\nresults.xml".utf8).write(to: newLog)
        var snapshot = Snapshot(jobs:[live,push,waiting])
        var estimator = RuntimeEstimator(project:project)
        estimator.apply(to:&snapshot)
        precondition(snapshot.jobs[0].estimate?.label == "~2min")
        precondition(snapshot.jobs[0].detail == "MenuTests +1")
        precondition(snapshot.jobs[1].timing(at: .now) == nil)
        precondition(snapshot.jobs[2].elapsed(at: .now) == nil)
        precondition(snapshot.jobs[2].timing(at: .now) == "~20min")
        let queuedPush = Job(id:"push-waiting", lane:.push, ticket:queued, branch:"main", agent:"Claude", pid:4)
        let short = Ticket(who:"demo", folder:project.path, what:"play-mode tests, only \(a)", since:since, running:false)
        let queuedPlay = Job(id:"play-waiting", lane:.tests, ticket:short, branch:"main", agent:"Codex", pid:2)
        snapshot = Snapshot(jobs:[queuedPush, queuedPlay])
        estimator.apply(to:&snapshot)
        precondition(snapshot.jobs[0].timing(at: .now) == "~20min")
        precondition(snapshot.jobs[1].timing(at: .now) == "~1min")
        var timed = live
        timed.estimate = fullPrediction
        precondition(timed.timing(at: Date(timeIntervalSince1970:since+201)) == "3m 21s / ~20min")
        precondition(timed.timing(at: Date(timeIntervalSince1970:since+1300)) == "21m 40s / ~20min")

        let filter = a + ";" + b + ";" + String(repeating:"X",count:80) + ".Third"
        let prefix = String(filter.prefix(80))
        let similar = TimingSample(selection: TestSelection(mode:.play, methods:methods, filterPrefix:prefix),
                                   wall:234, duration:200, methods:[:])
        let provisional = TimingModel(samples:[similar,sample]).provisional(mode:.play, prefix:prefix)
        precondition(provisional.label == "~4min")
        let pending = Ticket(who:"demo", folder:project.path, what:"play-mode tests, only \(prefix)", since:since-10, running:false)
        snapshot = Snapshot(jobs:[Job(id:"pending", lane:.tests, ticket:pending, branch:"main", agent:"Codex", pid:2)])
        estimator.apply(to:&snapshot)
        precondition(snapshot.jobs[0].timing(at: .now) == "~2min")
        let partial = Ticket(who:"demo", folder:project.path, what:"play-mode tests, only \(filter.prefix(80))", since:since, running:true)
        let starting = Job(id:"starting", lane:.tests, ticket:partial, branch:"main", agent:"Codex", pid:2)
        try Data(header.utf8).write(to: newLog)
        snapshot = Snapshot(jobs:[starting])
        estimator.apply(to:&snapshot)
        precondition(snapshot.jobs[0].estimate?.classes.isEmpty == true)
        try Data("\(header)\(filter)\n-testResults\nresults.xml".utf8).write(to: newLog)
        estimator.apply(to:&snapshot)
        precondition(snapshot.jobs[0].estimate?.classes.count == 3)
    }

    static func testCleanupMotion() {
        for count in [1, 2, 30] {
            let motion = CleanupMotion(start: 0, count: count, reduceMotion: false)
            var previous = motion.frame(at: 0)
            precondition(previous.opacity == 1 && previous.collapse == 0)
            for tick in 1...400 {
                let frame = motion.frame(at: Double(tick) / 1000)
                precondition((0...previous.opacity).contains(frame.opacity))
                precondition((previous.collapse...1).contains(frame.collapse))
                precondition(frame.opacity == 0 || frame.collapse == 0)
                previous = frame
            }
            precondition(previous.collapse == 1)
            precondition((0.01...0.99).contains(motion.frame(at: 0.18).collapse))
        }
        let reduced = CleanupMotion(start: 0, count: 3, reduceMotion: true)
        let fading = reduced.frame(at: 0.04)
        precondition(fading.opacity > 0 && fading.opacity < 1 && fading.collapse == 0)
        precondition(reduced.frame(at: 0.12).collapse == 1)
    }
}
