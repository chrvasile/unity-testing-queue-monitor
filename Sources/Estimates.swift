import Foundation

struct DurationEstimate: Equatable, Sendable {
    let seconds: Double
    let basis: String
    var classes: [String] = []

    var label: String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        return "~\(minutes)min"
    }
}

private extension Array where Element == Double {
    var median: Double? {
        guard !isEmpty else { return nil }
        let values = sorted()
        return (values[(count - 1) / 2] + values[count / 2]) / 2
    }
}

enum TestMode: String {
    case edit = "EditMode", play = "PlayMode"
}

struct TestSelection: Equatable {
    let mode: TestMode
    let methods: Set<String>
    var filterPrefix = ""

    // turns.py only records the first 80 characters of the filter. Unity prints
    // the original arguments at the start of its log, one argument per line.
    static func read(_ log: URL) -> TestSelection? {
        guard let file = try? FileHandle(forReadingFrom: log) else { return nil }
        defer { try? file.close() }
        guard let bytes = try? file.read(upToCount: 256 * 1024) else { return nil }
        let lines = String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard let end = lines.firstIndex(of: "-testResults"),
              let index = lines[..<end].firstIndex(of: "-testPlatform"), index + 1 < end,
              let mode = TestMode(rawValue: String(lines[index + 1])) else { return nil }
        var selection = TestSelection(mode: mode, methods: [])
        if let filter = lines[..<end].firstIndex(of: "-testFilter") {
            guard filter + 1 < end else { return nil }
            let value = lines[filter + 1]
            let methods = Set(value.split(separator: ";").map(String.init))
            guard !methods.isEmpty else { return nil }
            selection = TestSelection(mode: mode, methods: methods, filterPrefix: String(value.prefix(80)))
        }
        return selection
    }

    var classes: [String] {
        Set(methods.compactMap { $0.split(separator: ".").dropLast().last.map(String.init) }).sorted()
    }
}

struct TimingSample {
    let selection: TestSelection
    let wall: Double
    let duration: Double
    let methods: [String: Double]

    static func read(_ folder: URL) -> TimingSample? {
        let log = folder.appendingPathComponent("unity.log")
        guard let start = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate,
              let end = try? log.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              let selection = TestSelection.read(log),
              let result = TestResults.read(folder) else { return nil }
        let wall = end.timeIntervalSince(start)
        guard let duration = result.duration, !result.durations.isEmpty,
              wall >= duration, wall < 86400 else { return nil }
        return TimingSample(selection: selection, wall: wall, duration: duration, methods: result.durations)
    }
}

struct TimingModel {
    var samples: [TimingSample]

    func provisional(mode: TestMode, prefix: String) -> DurationEstimate {
        let filtered = samples.filter { $0.selection.mode == mode && !$0.selection.methods.isEmpty }
        let similar = filtered.filter { $0.selection.filterPrefix == prefix }.prefix(9)
        if let median = similar.map(\.wall).median {
            return DurationEstimate(seconds: median, basis: "Previous runs starting with the same tests. The full list is available when Unity starts.")
        }
        return DurationEstimate(seconds: filtered.map(\.wall).median ?? (mode == .play ? 60 : 90),
                                basis: "Typical filtered run while waiting for Unity’s full test list")
    }

    func predict(_ selection: TestSelection, importing: Bool = false) -> DurationEstimate {
        let sameMode = samples.filter { $0.selection.mode == selection.mode }
        let matches = sameMode.filter { $0.selection.methods == selection.methods }.prefix(9)
        let classes = selection.classes
        if let median = matches.map(\.wall).median {
            let source = matches.count == 1 ? "One matching run" : "Median of \(matches.count) matching runs"
            return DurationEstimate(seconds: median, basis: source + ", including Unity setup", classes: classes)
        }
        if selection.methods.isEmpty {
            return DurationEstimate(seconds: 1200, basis: "Typical full Unity run, no matching history yet")
        }

        // Learn the cost outside the individual test cases. In this project's
        // Edit Mode runs, Unity's filter processing grows with the method count.
        let filtered = sameMode.filter { !$0.selection.methods.isEmpty }
        let overhead: Double
        let play = selection.mode == .play
        if play {
            overhead = filtered.map { $0.wall - $0.duration }.median ?? 40
        } else {
            let base = sameMode.filter { $0.selection.methods.isEmpty }.map { $0.wall - $0.duration }.median ?? 10
            let perMethod = filtered.filter { $0.selection.methods.count >= 10 }.map {
                max(0, $0.wall - $0.methods.values.reduce(0, +) - base) / Double($0.selection.methods.count)
            }.median ?? 0.75
            overhead = base + perMethod * Double(selection.methods.count) + (importing ? 35 : 0)
        }

        var total = overhead
        var known = 0
        let typical = sameMode.flatMap { $0.methods.values }.median ?? (play ? 15 : 0.5)
        for method in selection.methods {
            let timings = sameMode.compactMap { $0.methods[method] }
            if let time = Array(timings.prefix(9)).median {
                total += time
                known += 1
            } else {
                let prefix = method.split(separator: ".").dropLast().joined(separator: ".") + "."
                let similar = sameMode.flatMap { sample in
                    sample.methods.compactMap { $0.key.hasPrefix(prefix) ? $0.value : nil }
                }
                total += similar.median ?? typical
            }
        }
        let count = selection.methods.count
        let basis = "Unity setup and \(count) selected methods. \(known) timed previously, \(count - known) estimated from similar tests."
        return DurationEstimate(seconds: total, basis: basis, classes: classes)
    }
}

/// Scan the shared checkouts when tickets arrive or start. Reuse parsed
/// results and estimates across one-second polls.
struct RuntimeEstimator {
    private let project: URL
    private var records: [URL: TimingSample] = [:]
    private var estimates: [String: DurationEstimate] = [:]
    private var tracked: Set<String> = []

    init(project: URL) { self.project = project }

    mutating func apply(to snapshot: inout Snapshot) {
        let jobs = snapshot.jobs.indices.filter { snapshot.jobs[$0].lane == .tests || !snapshot.jobs[$0].ticket.running }
        let ids = Set(jobs.map { snapshot.jobs[$0].id })
        if !ids.isSubset(of: tracked) {
            refresh(excluding: snapshot.jobs.filter { $0.lane == .tests && $0.ticket.running })
        }
        tracked = ids
        estimates = estimates.filter { ids.contains($0.key) }
        for index in jobs {
            let job = snapshot.jobs[index]
            snapshot.jobs[index].estimate = estimates[job.id] ?? estimate(job)
        }
    }

    private mutating func estimate(_ job: Job) -> DurationEstimate {
        let mode: TestMode = job.ticket.what.hasPrefix("play-mode") ? .play : .edit
        let checkout = URL(fileURLWithPath: job.ticket.folder, isDirectory: true)
        let filtered = job.ticket.what.contains(", only ")
        let recent = records.sorted { $0.key.lastPathComponent > $1.key.lastPathComponent }
        let model = TimingModel(samples: recent.map(\.value))
        let selection: TestSelection
        if filtered {
            let folder = job.ticket.running ? UnityRun(job).folder : nil
            if let folder, let selectionFromLog = TestSelection.read(folder.appendingPathComponent("unity.log")),
               selectionFromLog.mode == mode, !selectionFromLog.methods.isEmpty {
                selection = selectionFromLog
            } else {
                let filter = job.ticket.what.components(separatedBy: ", only ").last ?? ""
                if filter.count < 80 {
                    selection = TestSelection(mode: mode, methods: Set(filter.split(separator: ";").map(String.init)))
                } else {
                    let provisional = model.provisional(mode: mode, prefix: filter)
                    // Starting a test changes the ticket ID. Once running, retry
                    // on each poll until Unity has written the complete filter.
                    if !job.ticket.running { estimates[job.id] = provisional }
                    return provisional
                }
            }
        } else {
            selection = TestSelection(mode: mode, methods: [])
        }
        let database = checkout.appendingPathComponent("Library/ArtifactDB")
        let created = try? database.resourceValues(forKeys: [.creationDateKey]).creationDate
        let importing = (created?.timeIntervalSince1970 ?? job.ticket.since) >= job.ticket.since - 1
        var prediction = model.predict(selection, importing: importing)
        if let copies = job.ticket.places, copies > 1, job.ticket.what == "all the edit-mode tests" {
            // Only the test work is split. All copies still need to start Unity.
            let work = recent.map(\.value).filter { $0.selection == selection }.prefix(9).map(\.duration).median
            let setup = max(0, prediction.seconds - (work ?? prediction.seconds))
            prediction = DurationEstimate(seconds: setup + (prediction.seconds - setup) / Double(copies),
                                          basis: "Rough estimate splitting the full suite across \(copies) Unity copies")
        }
        if job.lane == .push {
            prediction = DurationEstimate(seconds: prediction.seconds, basis: "Full test duration if this push needs tests. \(prediction.basis)")
        }
        estimates[job.id] = prediction
        return prediction
    }

    private mutating func refresh(excluding active: [Job]) {
        let checkouts = QueueReader.checkouts(in: project)
        let recent = checkouts.flatMap(UnityRun.folders).filter {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("results.xml").path)
        }.sorted { $0.lastPathComponent > $1.lastPathComponent }.prefix(64)
        var updated: [URL: TimingSample] = [:]
        for folder in recent {
            // Unity can write results while the process is still shutting down.
            if active.contains(where: { UnityRun($0).matches(folder) }) { continue }
            updated[folder] = records[folder] ?? TimingSample.read(folder)
        }
        records = updated
    }
}
