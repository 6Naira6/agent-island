import Foundation

/// Follows the most recently written Claude Code transcript
/// (~/.claude/projects/<project>/<session>.jsonl) and turns its entries
/// into something the island can show.
final class ClaudeFeed: Feed {
    init() { super.init(defaultTitle: "Claude") }

    private let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/projects")
    private var tail = JSONLTail()
    private var timer: Timer?
    private var scanCounter = 0

    func start() {
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick() {
        if scanCounter % 4 == 0 || pinned != nil,
           let newest = pinned ?? activeTranscript(), newest != tail.url {
            reset()
            sessionId = newest.deletingPathExtension().lastPathComponent
            cwd = CodexFeed.cwdFromHead(newest)   // the folder the session started in
            currentURL = newest
            for line in tail.open(newest) { handle(line, replay: true) }
            if title == defaultTitle, let t = Self.sessionTitle(newest) { title = t }
        }
        scanCounter += 1
        for line in tail.read() { handle(line, replay: false) }
        settleIfQuiet()
    }

    private let clock = ConversationClock { obj in
        let t = obj["type"] as? String
        return (t == "user" || t == "assistant") && (obj["isSidechain"] as? Bool) != true
    }

    /// The chat with the most recent real conversation. Stays put while the
    /// current chat is mid-reply.
    private func activeTranscript() -> URL? {
        if tail.url != nil, isBusy, Date().timeIntervalSince(lastActivity) < 30 { return tail.url }
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var files: [URL] = []
        for d in dirs {
            let items: [URL] = (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            files += items.filter { $0.pathExtension == "jsonl" }
        }
        let currentLast = tail.url.map { clock.lastConversation($0) } ?? .distantPast
        return clock.mostActive(files, current: tail.url, currentLast: currentLast) ?? tail.url ?? newestFile(in: dirs)
    }

    override func recentSessions() -> [SessionInfo] {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var files: [(URL, Date)] = []
        for dir in dirs {
            let items: [URL] = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for f in items where f.pathExtension == "jsonl" { files.append((f, modDate(f))) }
        }
        files.sort { $0.1 > $1.1 }
        var out: [SessionInfo] = []
        for (url, date) in files.prefix(40) {
            guard let title = Self.sessionTitle(url) else { continue }   // no real prompt: skip
            let cwd = CodexFeed.cwdFromHead(url)
            out.append(SessionInfo(url: url, title: title,
                                   project: cwd.isEmpty ? "" : (cwd as NSString).lastPathComponent, modified: date))
            if out.count >= 15 { break }
        }
        return out
    }

    /// The session's title if it has one, else its first prompt.
    static func sessionTitle(_ url: URL) -> String? {
        let tailText = readChunk(url, count: 300_000, fromEnd: true)
        if let r = tailText.range(of: #""customTitle":"((?:[^"\\]|\\.)*)""#, options: [.regularExpression, .backwards]) {
            let raw = tailText[r].dropFirst(15).dropLast()
            if let t = try? JSONSerialization.jsonObject(with: Data("\"\(raw)\"".utf8), options: .fragmentsAllowed) as? String,
               !t.isEmpty { return t }
        }
        for line in readChunk(url, count: 400_000).split(separator: "\n") where line.contains(#""type":"user""#) {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  (obj["isMeta"] as? Bool) != true, (obj["isSidechain"] as? Bool) != true,
                  let msg = obj["message"] as? [String: Any], let text = msg["content"] as? String else { continue }
            let t = clean(text)
            if !t.isEmpty, !t.hasPrefix("<") { return String(t.prefix(80)) }
        }
        return nil
    }

    private func handle(_ line: Data, replay: Bool) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = obj["type"] as? String else { return }
        if (obj["isSidechain"] as? Bool) == true { return }   // subagent chatter

        let stamp = (obj["timestamp"] as? String).flatMap { isoFormatter.date(from: $0) } ?? Date()

        switch type {
        case "custom-title":
            if let t = obj["customTitle"] as? String, !t.isEmpty { title = t }
        case "user":
            guard (obj["isMeta"] as? Bool) != true,
                  let msg = obj["message"] as? [String: Any] else { return }
            if let s = msg["content"] as? String {
                guard Self.isRealPrompt(s) else { return }
                prompt = Self.clean(s)
                text = ""
                phase = .thinking; status = "Thinking…"
                lastActivity = stamp
            } else if let blocks = msg["content"] as? [[String: Any]],
                      blocks.contains(where: { $0["type"] as? String == "text" }),
                      !blocks.contains(where: { $0["type"] as? String == "tool_result" }) {
                let s = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
                guard Self.isRealPrompt(s) else { return }
                prompt = Self.clean(s); text = ""
                phase = .thinking; status = "Thinking…"
                lastActivity = stamp
            } else {
                // tool result came back; Claude is working on the next step
                lastActivity = stamp
            }
        case "assistant":
            guard let msg = obj["message"] as? [String: Any],
                  let blocks = msg["content"] as? [[String: Any]] else { return }
            for b in blocks {
                switch b["type"] as? String {
                case "thinking":
                    phase = .thinking; status = "Thinking…"
                case "text":
                    if let t = b["text"] as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        text = text.isEmpty ? t : text + "\n\n" + t
                        phase = .writing; status = "Writing…"
                    }
                case "tool_use":
                    phase = .tool
                    status = Self.describeTool(name: b["name"] as? String ?? "Tool",
                                               input: b["input"] as? [String: Any] ?? [:])
                default: break
                }
            }
            lastActivity = stamp
        default:
            break
        }
        if replay, Date().timeIntervalSince(lastActivity) > 4, phase == .writing {
            phase = .done; status = "Done"
        }
    }

    // MARK: helpers

    static func describeTool(name: String, input: [String: Any]) -> String {
        var short = name
        if name.hasPrefix("mcp__"), let last = name.components(separatedBy: "__").last { short = last }
        short = short.replacingOccurrences(of: "_", with: " ")
        let detail: String? = {
            if let d = input["description"] as? String { return d }
            if let p = input["file_path"] as? String { return (p as NSString).lastPathComponent }
            if let c = input["command"] as? String { return c }
            if let p = input["pattern"] as? String { return p }
            if let q = input["query"] as? String { return q }
            if let u = input["url"] as? String { return u }
            return nil
        }()
        let verb: String
        switch name {
        case "Bash": verb = "Running"
        case "Read": verb = "Reading"
        case "Edit", "MultiEdit": verb = "Editing"
        case "Write": verb = "Writing"
        case "Grep", "Glob": verb = "Searching"
        case "WebSearch", "WebFetch": verb = "Browsing"
        case "Agent", "Task": verb = "Delegating"
        default: verb = short
        }
        if let detail { return "\(verb) · \(detail.replacingOccurrences(of: "\n", with: " "))" }
        return verb
    }

    /// Harness notes (interrupts, compaction summaries, command echoes,
    /// notifications) are logged as "user" lines but aren't a new question.
    static func isRealPrompt(_ raw: String) -> Bool {
        let t = clean(raw)
        if t.isEmpty || t.hasPrefix("<") || t.hasPrefix("[Request interrupted") { return false }
        if t.hasPrefix("This session is being continued from a previous conversation") { return false }
        return true
    }

    static func clean(_ s: String) -> String {
        // Strip XML-ish wrappers the harness adds (system reminders etc.)
        let stripped = s.replacingOccurrences(of: "<system-reminder>[\\s\\S]*?</system-reminder>",
                                              with: "", options: .regularExpression)
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
