import Foundation

// Only identifiers are saved. A ticket or checkout can never supply an arbitrary URL.
enum Conversation: Codable, Equatable, Hashable, Sendable {
    case claude(UUID)
    case codex(UUID)

    var url: URL {
        switch self {
        case .claude(let id): URL(string: "claude://code/continue?session=local_\(id.uuidString.lowercased())")!
        case .codex(let id): URL(string: "codex://threads/\(id.uuidString.lowercased())")!
        }
    }

    var bundleID: String {
        switch self {
        case .claude: "com.anthropic.claudefordesktop"
        case .codex: "com.openai.codex"
        }
    }

    private struct ThreadOwner: Decodable {
        let ownerThreadId: UUID
    }

    private struct Session: Decodable {
        let pid: pid_t
        let startedAt: Double
        let cwd: String
        let hostSessionId: String
    }

    static func resolve(agent: String, agentPID: pid_t?, checkout: String, since: TimeInterval,
                        home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Conversation? {
        if agent == "Codex" {
            let git = QueueReader.gitDirectory(for: URL(fileURLWithPath: checkout, isDirectory: true))
            guard let data = try? Data(contentsOf: git.appendingPathComponent("codex-thread.json")),
                  let owner = try? JSONDecoder().decode(ThreadOwner.self, from: data) else { return nil }
            return .codex(owner.ownerThreadId)
        }
        guard agent == "Claude" else { return nil }
        let sessions = home.appendingPathComponent(".claude/sessions")
        func match(_ file: URL) -> Conversation? {
            guard let data = try? Data(contentsOf: file),
                  let session = try? JSONDecoder().decode(Session.self, from: data),
                  file.lastPathComponent == "\(session.pid).json",
                  session.startedAt <= since * 1000,
                  agentPID != nil || session.cwd == checkout,
                  session.hostSessionId.hasPrefix("local_"),
                  let id = UUID(uuidString: String(session.hostSessionId.dropFirst(6))) else { return nil }
            return .claude(id)
        }
        // The launching process is authoritative even when it runs a command in another checkout.
        if let agentPID { return match(sessions.appendingPathComponent("\(agentPID).json")) }
        // Without ancestry only use a unique match in a dedicated Claude worktree.
        guard checkout.contains("/.claude/worktrees/"),
              let files = try? FileManager.default.contentsOfDirectory(at: sessions, includingPropertiesForKeys: nil)
        else { return nil }
        let matches = Set(files.filter { $0.pathExtension == "json" }.compactMap(match))
        return matches.count == 1 ? matches.first : nil
    }
}
