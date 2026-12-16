import Foundation

/// Follows GitHub Copilot (CLI and desktop app) sessions:
/// ~/.copilot/session-state/<session-id>/events.jsonl
final class CopilotFeed: Feed {
    init() { super.init(defaultTitle: "Copilot") }

    private let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".copilot/session-state")
    private var tail = JSONLTail()
    private var timer: Timer?
    private var scanCounter = 0

    func start() {
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick() {
        if scanCounter % 4 == 0 || pinned != nil,
           let newest = pinned ?? activeSession(), newest != tail.url {
            reset()
            let dir = newest.deletingLastPathComponent()
            sessionId = dir.lastPathComponent
            let ws = Self.workspace(dir)
            cwd = ws["cwd"] ?? ""
            currentURL = newest
            for line in tail.open(newest, backlog: 2_000_000) { handle(line) }
            if phase == .writing, Date().timeIntervalSince(lastActivity) > 4 { phase = .done; status = "Done" }
            title = Self.sessionTitle(dir) ?? defaultTitle
        }
        scanCounter += 1
        for line in tail.read() { handle(line) }
        settleIfQuiet()
    }

    private let clock = ConversationClock { obj in
        let t = obj["type"] as? String ?? ""
        return ["user.message", "assistant.message", "assistant.turn_start", "tool.execution_start"].contains(t)
    }

    private func sessionFiles(since cutoff: Date) -> [URL] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.map { $0.appendingPathComponent("events.jsonl") }
            .filter { FileManager.default.fileExists(atPath: $0.path) && modDate($0) > cutoff }
    }

    private func activeSession() -> URL? {
        if tail.url != nil, isBusy, Date().timeIntervalSince(lastActivity) < 30 { return tail.url }
        let files = sessionFiles(since: Date().addingTimeInterval(-7 * 86_400))
        let currentLast = tail.url.map { clock.lastConversation($0) } ?? .distantPast
        return clock.mostActive(files, current: tail.url, currentLast: currentLast)
            ?? tail.url ?? files.max { modDate($0) < modDate($1) }
    }

    override func recentSessions() -> [SessionInfo] {
        let files = sessionFiles(since: Date().addingTimeInterval(-30 * 86_400))
            .map { ($0, modDate($0)) }.sorted { $0.1 > $1.1 }
        var out: [SessionInfo] = []
        for (url, date) in files {
            let dir = url.deletingLastPathComponent()
            let cwd = Self.workspace(dir)["cwd"] ?? ""
            out.append(SessionInfo(url: url, title: Self.sessionTitle(dir) ?? "Untitled Copilot chat",
                                   project: cwd.isEmpty ? "" : (cwd as NSString).lastPathComponent, modified: date))
            if out.count >= 15 { break }
        }
        return out
    }

    /// workspace.yaml is flat `key: value` lines; that's all we need from it.
    static func workspace(_ dir: URL) -> [String: String] {
        guard let s = try? String(contentsOf: dir.appendingPathComponent("workspace.yaml"), encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for line in s.split(separator: "\n") {
            guard let c = line.firstIndex(of: ":"), !line.hasPrefix(" ") else { continue }
            out[String(line[..<c])] = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    /// The session's name if the user gave one, else its first prompt.
    static func sessionTitle(_ dir: URL) -> String? {
        if let n = workspace(dir)["name"], !n.isEmpty, n != "New session" { return n }
        for line in readChunk(dir.appendingPathComponent("events.jsonl"), count: 400_000).split(separator: "\n")
        where line.contains(#""type":"user.message""#) {
            if let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
               let d = obj["data"] as? [String: Any], let c = d["content"] as? String {
                let t = c.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return String(t.prefix(80)) }
            }
        }
        return nil
    }

    private func handle(_ line: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = obj["type"] as? String else { return }
        let d = obj["data"] as? [String: Any] ?? [:]
        let stamp = (obj["timestamp"] as? String).flatMap { isoFormatter.date(from: $0) } ?? Date()

        switch type {
        case "user.message":
            let s = (d["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty else { return }
            prompt = s; text = ""
            phase = .thinking; status = "Thinking…"; lastActivity = stamp
        case "assistant.turn_start":
            if phase != .writing { phase = .thinking; status = "Thinking…" }
            lastActivity = stamp
        case "assistant.message":
            if let s = d["content"] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                text = text.isEmpty ? s : text + "\n\n" + s
                phase = .writing; status = "Writing…"
            }
            lastActivity = stamp
        case "tool.execution_start":
            let name = d["toolName"] as? String ?? "tool"
            let args = d["arguments"] as? [String: Any] ?? [:]
            phase = .tool
            status = ClaudeFeed.describeTool(name: Self.toolName(name), input: args)
            lastActivity = stamp
        case "hook.start":
            // The agentStop hook fires when a reply is finished.
            if d["hookType"] as? String == "agentStop", phase != .idle {
                phase = .done; status = "Done"; lastActivity = stamp
            }
        case "session.shutdown":
            if phase != .idle { phase = .done; status = "Done" }
        default:
            break
        }
    }

    /// Map Copilot's tool names onto the verbs describeTool knows.
    private static func toolName(_ n: String) -> String {
        switch n {
        case "bash", "shell": return "Bash"
        case "view", "read_file": return "Read"
        case "edit", "str_replace", "create": return "Edit"
        case "grep", "glob", "rg": return "Grep"
        case "web_fetch", "web_search": return "WebFetch"
        default: return n
        }
    }
}
