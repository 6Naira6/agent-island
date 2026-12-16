import Foundation

/// Follows the most recent user-started Codex session
/// (~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl).
final class CodexFeed: Feed {
    init() { super.init(defaultTitle: "Codex") }

    private let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    private var tail = JSONLTail()
    private var timer: Timer?
    private var scanCounter = 0
    private var subagentFiles = Set<URL>()

    func start() {
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick() {
        if scanCounter % 4 == 0 || pinned != nil,
           let newest = pinned ?? activeSession(), newest != tail.url {
            reset()
            // File names end in the session id: rollout-<time>-<uuid>.jsonl
            sessionId = String(newest.deletingPathExtension().lastPathComponent.suffix(36))
            cwd = Self.cwdFromHead(newest)
            currentURL = newest
            for line in tail.open(newest, backlog: 3_000_000) { handle(line) }
            if phase == .writing, Date().timeIntervalSince(lastActivity) > 4 { phase = .done; status = "Done" }
            lookUpTitle()
        }
        scanCounter += 1
        for line in tail.read() { handle(line) }
        settleIfQuiet()
        if scanCounter % 20 == 0 { lookUpTitle() }
    }

    /// Day folders for today and the two days before (sessions can span midnight).
    private func recentDayDirs() -> [URL] {
        let cal = Calendar.current
        return (0..<3).compactMap { back in
            guard let d = cal.date(byAdding: .day, value: -back, to: Date()) else { return nil }
            let c = cal.dateComponents([.year, .month, .day], from: d)
            return home.appendingPathComponent(String(format: "sessions/%04d/%02d/%02d", c.year!, c.month!, c.day!))
        }
    }

    private let clock = ConversationClock { obj in
        guard let p = obj["payload"] as? [String: Any] else { return false }
        switch obj["type"] as? String {
        case "response_item": return true
        case "event_msg":
            let t = p["type"] as? String ?? ""
            return ["task_started", "task_complete", "item_completed", "agent_message", "user_message"].contains(t)
        default: return false
        }
    }

    private func activeSession() -> URL? {
        if tail.url != nil, isBusy, Date().timeIntervalSince(lastActivity) < 30 { return tail.url }
        // Chats are filed by start date but can stay in use for days, so look at
        // every chat file changed in the past week.
        var files: [URL] = []
        let cutoff = Date().addingTimeInterval(-7 * 86_400)
        if let e = FileManager.default.enumerator(at: home.appendingPathComponent("sessions"),
                                                  includingPropertiesForKeys: [.contentModificationDateKey]) {
            for case let f as URL in e where f.pathExtension == "jsonl" && !subagentFiles.contains(f) {
                guard modDate(f) > cutoff else { continue }
                if isSubagent(f) { subagentFiles.insert(f) } else { files.append(f) }
            }
        }
        let currentLast = tail.url.map { clock.lastConversation($0) } ?? .distantPast
        return clock.mostActive(files, current: tail.url, currentLast: currentLast) ?? tail.url ?? files.max { modDate($0) < modDate($1) }
    }

    private func newestSession() -> URL? {
        newestFile(in: recentDayDirs()) { [weak self] url in
            guard let self else { return false }
            if self.subagentFiles.contains(url) { return false }
            if self.isSubagent(url) { self.subagentFiles.insert(url); return false }
            return true
        }
    }

    override func recentSessions() -> [SessionInfo] {
        let root = home.appendingPathComponent("sessions")
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        var files: [(URL, Date)] = []
        for case let url as URL in e where url.pathExtension == "jsonl" {
            let d = modDate(url)
            if d > cutoff { files.append((url, d)) }
        }
        files.sort { $0.1 > $1.1 }

        // Thread names from the index (later lines win).
        var names: [String: String] = [:]
        if let idx = try? String(contentsOf: home.appendingPathComponent("session_index.jsonl"), encoding: .utf8) {
            for line in idx.split(separator: "\n") {
                if let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                   let id = o["id"] as? String, let n = o["thread_name"] as? String, !n.isEmpty { names[id] = n }
            }
        }
        var out: [SessionInfo] = []
        for (url, date) in files where !isSubagent(url) {
            let id = String(url.deletingPathExtension().lastPathComponent.suffix(36))
            let cwd = Self.cwdFromHead(url)
            out.append(SessionInfo(url: url, title: names[id] ?? "Untitled Codex chat",
                                   project: cwd.isEmpty ? "" : (cwd as NSString).lastPathComponent, modified: date))
            if out.count >= 15 { break }
        }
        return out
    }

    /// Codex runs helper threads (e.g. "guardian" reviews) in their own files; skip those.
    private func isSubagent(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 64_000) else { return false }
        let firstLine = head.prefix(while: { $0 != 0x0A })
        guard let obj = try? JSONSerialization.jsonObject(with: firstLine) as? [String: Any],
              let p = obj["payload"] as? [String: Any] else {
            // First line too long to parse here; fall back to a text check.
            return String(decoding: head.prefix(4000), as: UTF8.self).contains("\"subagent\"")
        }
        if let src = p["thread_source"] as? String { return src != "user" }
        return p["source"] is [String: Any]
    }

    private func lookUpTitle() {
        guard !sessionId.isEmpty,
              let data = try? String(contentsOf: home.appendingPathComponent("session_index.jsonl"), encoding: .utf8)
        else { return }
        for line in data.split(separator: "\n").reversed() where line.contains(sessionId) {
            if let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
               let name = obj["thread_name"] as? String, !name.isEmpty {
                if title != name { title = name }
                return
            }
        }
    }

    private func handle(_ line: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = obj["type"] as? String,
              let p = obj["payload"] as? [String: Any] else { return }
        let stamp = (obj["timestamp"] as? String).flatMap { isoFormatter.date(from: $0) } ?? Date()

        if type == "session_meta" {
            sessionId = p["id"] as? String ?? sessionId
            if let c = p["cwd"] as? String { cwd = c }
            return
        }
        switch p["type"] as? String {
        case "task_started":
            phase = .thinking; status = "Thinking…"; lastActivity = stamp
        case "task_complete":
            if let last = p["last_agent_message"] as? String, text.isEmpty { text = last }
            phase = .done; status = "Done"; lastActivity = stamp
        case "reasoning":
            if phase != .writing { phase = .thinking; status = "Thinking…" }
            lastActivity = stamp
        case "item_completed":
            guard let item = p["item"] as? [String: Any] else { return }
            lastActivity = stamp
            switch item["type"] as? String {
            case "UserMessage":
                var s = Self.joinText(item["content"])
                // Codex prefixes attached-file lists; keep only the actual request.
                if let r = s.range(of: "## My request") {
                    s = s[r.upperBound...].drop(while: { $0 != ":" }).dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if !s.isEmpty { prompt = s; text = ""; phase = .thinking; status = "Thinking…" }
            case "AgentMessage":
                let s = Self.joinText(item["content"])
                if !s.isEmpty {
                    text = text.isEmpty ? s : text + "\n\n" + s
                    phase = .writing; status = "Writing…"
                }
            case "CommandExecution":
                var cmd = ""
                if let parts = item["command"] as? [String] { cmd = parts.last ?? "" }
                else if let c = item["command"] as? String { cmd = c }
                phase = .tool
                status = "Ran · " + cmd.replacingOccurrences(of: "\n", with: " ")
            default:
                break
            }
        case "custom_tool_call", "function_call":
            let name = p["name"] as? String ?? "tool"
            var detail = ""
            if let input = p["input"] as? String { detail = input }
            else if let args = p["arguments"] as? String { detail = args }
            // Pull a shell command out of exec_command({cmd:"..."}) if there is one.
            if let r = detail.range(of: #"cmd:\s*\"([^\"]*)"#, options: .regularExpression) {
                detail = String(detail[r]).replacingOccurrences(of: #"^cmd:\s*\""#, with: "", options: .regularExpression)
            }
            phase = .tool
            status = "\(name == "exec" ? "Running" : name) · " +
                detail.replacingOccurrences(of: "\n", with: " ").prefix(160)
            lastActivity = stamp
        default:
            break
        }
    }

    /// The first line (session_meta) holds the working folder.
    static func cwdFromHead(_ url: URL) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 200_000) else { return "" }
        let s = String(decoding: head, as: UTF8.self)
        guard let r = s.range(of: #""cwd":"((?:[^"\\]|\\.)*)""#, options: .regularExpression) else { return "" }
        let raw = String(s[r]).dropFirst(7).dropLast()
        return (try? JSONSerialization.jsonObject(with: Data("\"\(raw)\"".utf8), options: .fragmentsAllowed) as? String) ?? String(raw)
    }

    private static func joinText(_ content: Any?) -> String {
        guard let blocks = content as? [[String: Any]] else { return "" }
        return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
