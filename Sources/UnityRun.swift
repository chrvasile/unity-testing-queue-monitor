import Foundation

// The queue ticket disappears when the test ends. Keep the runner identity
// until then, including across app restarts, so retries on a branch stay distinct.
struct UnityRun: Codable, Equatable, Sendable {
    let checkout: String
    let since: TimeInterval
    let pid: pid_t?
    let copies: Int?

    init(_ job: Job) {
        checkout = job.ticket.folder
        since = job.ticket.since
        pid = job.pid
        copies = job.ticket.what == "all the edit-mode tests" ? job.ticket.places : nil
    }

    static func folders(in checkout: URL) -> [URL] {
        let logs = checkout.appendingPathComponent("Logs/tests")
        return (try? FileManager.default.contentsOfDirectory(at: logs, includingPropertiesForKeys: [.creationDateKey])) ?? []
    }

    func matches(_ folder: URL) -> Bool {
        if let pid, !folder.lastPathComponent.hasSuffix("-\(pid)") { return false }
        guard let start = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate else { return false }
        let delay = start.timeIntervalSince1970 - since
        // Parallel runners prepare their worktrees before they create log directories.
        guard copies != nil && pid != nil ? delay >= -1 : abs(delay) < 3 else { return false }
        let logs = URL(fileURLWithPath: checkout).appendingPathComponent("Logs/tests")
        return folder.deletingLastPathComponent().resolvingSymlinksInPath().path == logs.resolvingSymlinksInPath().path
    }

    var outcome: TestOutcome {
        guard let folder else { return .unknown }
        guard let copies else { return TestResults.read(folder)?.outcome ?? .unknown }
        let parts = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var passed = Set<Int>()
        for part in parts {
            guard let number = Int(part.lastPathComponent), number > 0, number <= copies else { continue }
            switch TestResults.read(part)?.outcome {
            case .failed: return .failed
            case .passed: passed.insert(number)
            default: break
            }
        }
        return passed.count == copies ? .passed : .unknown
    }

    var folder: URL? {
        let candidates = Self.folders(in: URL(fileURLWithPath: checkout)).filter(matches)
        return candidates.count == 1 ? candidates.first : nil
    }
}

enum TestOutcome: String, Codable, Sendable {
    case failed = "Failed"
    case passed = "Passed"
    case unknown = "Result unavailable"
}

// Unity writes an NUnit test-run summary, plus one test-case per parameter
// combination. Aggregate the latter by method for the runtime estimator.
final class TestResults: NSObject, XMLParserDelegate {
    private(set) var durations: [String: Double] = [:]
    private(set) var duration: Double?
    private(set) var outcome: TestOutcome = .unknown

    static func read(_ folder: URL) -> TestResults? {
        guard let parser = XMLParser(contentsOf: folder.appendingPathComponent("results.xml")) else { return nil }
        let result = TestResults()
        parser.delegate = result
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), parser.parserError == nil else { return nil }
        return result
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        if element == "test-run" {
            let failed = attributes["failed"].flatMap(Int.init) ?? 0
            let passed = attributes["passed"].flatMap(Int.init) ?? 0
            if failed > 0 || attributes["result"]?.hasPrefix("Failed") == true {
                outcome = .failed
            } else if passed > 0 || attributes["result"] == "Passed" {
                outcome = .passed
            }
        }
        if element == "test-case", attributes["result"] == "Failed" { outcome = .failed }
        guard let value = attributes["duration"].flatMap(Double.init), value.isFinite, value >= 0 else { return }
        if element == "test-run" { duration = value }
        guard element == "test-case", ["Passed", "Failed"].contains(attributes["result"]),
              let type = attributes["classname"], let method = attributes["methodname"] else { return }
        durations[type + "." + method, default: 0] += value
    }
}
