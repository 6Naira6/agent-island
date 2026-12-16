import Foundation

/// What one agent (Claude, Codex, Antigravity or Copilot) is doing right now, for the island to show.
class Feed: ObservableObject {
    enum Phase: Equatable { case idle, thinking, tool, writing, done }

    let defaultTitle: String
    @Published var title: String
    @Published var phase: Phase = .idle
    @Published var status = "Waiting for a session…"
    @Published var text = ""          // assistant text of the current turn
    @Published var prompt = ""        // last user prompt
    @Published var lastActivity = Date.distantPast
    /// A session the user picked in the island; nil = follow the latest one.
    @Published var pinned: URL?
    var currentURL: URL?

    var sessionId = ""                // to resume the session from the island
    var cwd = ""                      // folder the session runs in

    var isBusy: Bool {
        (phase == .thinking || phase == .tool || phase == .writing)
            && Date().timeIntervalSince(lastActivity) < 120
    }

    init(defaultTitle: String) {
        self.defaultTitle = defaultTitle
        self.title = defaultTitle
    }

    func reset() {
        title = defaultTitle
        text = ""; prompt = ""; phase = .idle; status = "Idle"
        sessionId = ""; cwd = ""
    }

    /// Recent sessions the user can switch to, newest first. Slow-ish: call off the main thread.
    func recentSessions() -> [SessionInfo] { [] }

    /// Mark a reply as finished once nothing new has arrived for a while.
    func settleIfQuiet() {
        if phase == .writing, Date().timeIntervalSince(lastActivity) > 4 {
            phase = .done; status = "Done"
        }
    }
}

/// Reads lines appended to a JSONL file since the last call.
struct JSONLTail {
    private(set) var url: URL?
    private var offset: UInt64 = 0
    private var partial = Data()

    /// Point at a new file. Starts `backlog` bytes before the end so recent
    /// history is replayed; returns those lines (minus a cut-off first line).
    mutating func open(_ url: URL, backlog: UInt64 = 400_000) -> [Data] {
        self.url = url
        partial = Data()
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
        offset = size > backlog ? size - backlog : 0
        var lines = read()
        if size > backlog, !lines.isEmpty { lines.removeFirst() }
        return lines
    }

    mutating func read() -> [Data] {
        guard let url, let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        guard (try? h.seek(toOffset: offset)) != nil,
              let data = try? h.readToEnd(), !data.isEmpty else { return [] }
        offset += UInt64(data.count)
        var buf = partial + data
        var lines: [Data] = []
        while let nl = buf.firstIndex(of: 0x0A) {
            lines.append(buf[buf.startIndex..<nl])
            buf = buf[(nl + 1)...]
        }
        partial = Data(buf)
        return lines
    }
}

func newestFile(in dirs: [URL], ext: String = "jsonl", where accept: (URL) -> Bool = { _ in true }) -> URL? {
    var best: (URL, Date)?
    for dir in dirs {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
        for f in files where f.pathExtension == ext {
            let d = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if (best == nil || d > best!.1), accept(f) { best = (f, d) }
        }
    }
    return best?.0
}

let isoFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()

struct SessionInfo: Identifiable, Equatable {
    var id: URL { url }
    let url: URL
    let title: String
    let project: String
    let modified: Date
}

func modDate(_ url: URL) -> Date {
    (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
}

/// Reads up to `count` bytes from the start (or the end) of a file as text.
func readChunk(_ url: URL, count: Int, fromEnd: Bool = false) -> String {
    guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
    defer { try? h.close() }
    if fromEnd, let size = try? h.seekToEnd(), size > UInt64(count) {
        try? h.seek(toOffset: size - UInt64(count))
    } else {
        try? h.seek(toOffset: 0)
    }
    return String(decoding: (try? h.read(upToCount: count)) ?? Data(), as: UTF8.self)
}

/// Finds when a session last had real conversation (not bookkeeping lines
/// like cost or title updates, which Claude Code also writes to idle chats).
final class ConversationClock {
    private var cache: [URL: (UInt64, Date)] = [:]
    private let isConversation: ([String: Any]) -> Bool

    init(isConversation: @escaping ([String: Any]) -> Bool) { self.isConversation = isConversation }

    func lastConversation(_ url: URL) -> Date {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
        if let c = cache[url], c.0 == size { return c.1 }
        var result = Date.distantPast
        for line in readChunk(url, count: 600_000, fromEnd: true).split(separator: "\n").reversed() {
            guard line.contains("\"timestamp\""),
                  let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  isConversation(obj),
                  let ts = (obj["timestamp"] as? String).flatMap({ isoFormatter.date(from: $0) }) else { continue }
            result = ts
            break
        }
        cache[url] = (size, result)
        return result
    }

    /// The candidate with the most recent conversation, if it's newer than `current`'s.
    func mostActive(_ candidates: [URL], current: URL?, currentLast: Date) -> URL? {
        var best: (URL, Date)?
        for url in candidates where url != current {
            // Cheap filter first: a file not written since our last activity can't be newer.
            guard modDate(url) > currentLast else { continue }
            let t = lastConversation(url)
            if t > currentLast.addingTimeInterval(1), best == nil || t > best!.1 { best = (url, t) }
        }
        return best?.0
    }
}
