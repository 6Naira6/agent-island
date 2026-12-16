import Foundation
import SQLite3

struct TokenTotals: Equatable {
    var input = 0      // fresh (uncached) input, incl. cache writes
    var cached = 0     // input served from cache
    var output = 0
    var responses = 0
    var requests = 0   // prompts you sent (Copilot bills per request)
    var total: Int { input + cached + output }

    static func += (a: inout TokenTotals, b: TokenTotals) {
        a.input += b.input; a.cached += b.cached; a.output += b.output
        a.responses += b.responses; a.requests += b.requests
    }
}

struct RateLimit: Equatable {
    var usedPercent: Double
    var windowMinutes: Int
    var resetsAt: Date
}

/// Adds up today's token use from Claude Code, Codex, Copilot and Antigravity logs.
/// Files are read incrementally on a background queue every few seconds.
final class UsageTracker: ObservableObject {
    @Published private(set) var claude = TokenTotals()
    @Published private(set) var codex = TokenTotals()
    @Published private(set) var copilot = TokenTotals()
    @Published private(set) var antigravity = TokenTotals()
    @Published private(set) var codexLimits: [RateLimit] = []   // [5h, weekly]
    @Published private(set) var claudeLimits: [RateLimit] = []  // from the status-line file
    @Published private(set) var updated = Date.distantPast

    private struct FileState {
        var offset: UInt64 = 0
        var partial = Data()
        var totals = TokenTotals()
        var seen = Set<String>()
    }

    private let queue = DispatchQueue(label: "usage", qos: .utility)
    private var claudeFiles: [URL: FileState] = [:]
    private var codexFiles: [URL: FileState] = [:]
    private var copilotFiles: [URL: FileState] = [:]
    private var antigravityDBs: [URL: (Date, TokenTotals)] = [:]
    private var latestLimits: (Date, [RateLimit])?
    private var day = Calendar.current.startOfDay(for: Date())
    private var timer: Timer?
    private let home = FileManager.default.homeDirectoryForCurrentUser

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        queue.async { [weak self] in self?.scan() }
    }

    private func scan() {
        let today = Calendar.current.startOfDay(for: Date())
        if today != day {
            day = today; claudeFiles = [:]; codexFiles = [:]; copilotFiles = [:]; antigravityDBs = [:]
            latestLimits = nil
        }

        var c = TokenTotals()
        for url in files(under: home.appendingPathComponent(".claude/projects"), modifiedSince: today) {
            var st = claudeFiles[url] ?? FileState()
            for line in readNew(url, &st) { parseClaude(line, into: &st, today: today) }
            claudeFiles[url] = st
            c += st.totals
        }

        var x = TokenTotals()
        for url in files(under: home.appendingPathComponent(".codex/sessions"), modifiedSince: today) {
            var st = codexFiles[url] ?? FileState()
            for line in readNew(url, &st) { parseCodex(line, into: &st, today: today) }
            codexFiles[url] = st
            x += st.totals
        }

        var g = TokenTotals()
        for url in files(under: home.appendingPathComponent(".copilot/session-state"), modifiedSince: today)
        where url.lastPathComponent == "events.jsonl" {
            var st = copilotFiles[url] ?? FileState()
            for line in readNew(url, &st) { parseCopilot(line, into: &st, today: today) }
            copilotFiles[url] = st
            g += st.totals
        }

        var a = TokenTotals()
        let convDir = home.appendingPathComponent(".gemini/antigravity/conversations")
        for db in (try? FileManager.default.contentsOfDirectory(at: convDir, includingPropertiesForKeys: nil)) ?? []
        where db.pathExtension == "db" {
            let stamp = max(modDate(db), modDate(URL(fileURLWithPath: db.path + "-wal")))
            guard stamp >= today else { continue }
            if let cached = antigravityDBs[db], cached.0 == stamp { a += cached.1; continue }
            let t = Self.antigravityUsage(db, since: today)
            antigravityDBs[db] = (stamp, t)
            a += t
        }

        if latestLimits == nil { loadLimitsFromLastCodexSession() }
        let limits = latestLimits?.1 ?? []
        let cLimits = readClaudeLimits()
        DispatchQueue.main.async {
            if self.claude != c { self.claude = c }
            if self.codex != x { self.codex = x }
            if self.copilot != g { self.copilot = g }
            if self.antigravity != a { self.antigravity = a }
            if self.codexLimits != limits { self.codexLimits = limits }
            if self.claudeLimits != cLimits { self.claudeLimits = cLimits }
            self.updated = Date()
        }
    }

    /// Claude Code hands its plan limits to the status-line script
    /// (~/.claude/island/statusline.sh), which saves them to status.json.
    private func readClaudeLimits() -> [RateLimit] {
        let url = home.appendingPathComponent(".claude/island/status.json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rl = obj["rate_limits"] as? [String: Any] else { return [] }

        func date(_ v: Any?) -> Date {
            if let s = v as? String {
                return isoFormatter.date(from: s) ?? ISO8601DateFormatter().date(from: s) ?? .distantFuture
            }
            if let n = v as? Double { return Date(timeIntervalSince1970: n > 1e12 ? n / 1000 : n) }
            return .distantFuture
        }
        func pct(_ v: Any?) -> Double? {
            guard let d = v as? Double else { return nil }
            return d
        }

        var out: [RateLimit] = []
        // Current shape: limits[] rows with a kind.
        if let rows = rl["limits"] as? [[String: Any]] {
            for (kind, minutes) in [("session", 300), ("weekly_all", 10080)] {
                if let r = rows.first(where: { $0["kind"] as? String == kind }), let p = pct(r["percent"]) {
                    out.append(RateLimit(usedPercent: p, windowMinutes: minutes, resetsAt: date(r["resets_at"])))
                }
            }
        }
        // Older shape: five_hour / seven_day objects.
        if out.isEmpty {
            for (key, minutes) in [("five_hour", 300), ("seven_day", 10080)] {
                if let w = rl[key] as? [String: Any],
                   let p = pct(w["used_percentage"] ?? w["utilization"] ?? w["percent"]) {
                    out.append(RateLimit(usedPercent: p, windowMinutes: minutes, resetsAt: date(w["resets_at"])))
                }
            }
        }
        return out
    }

    /// No Codex use today yet: take the limits from the most recent session in the past week.
    private func loadLimitsFromLastCodexSession() {
        let weekAgo = Date().addingTimeInterval(-8 * 86_400)
        let recent = files(under: home.appendingPathComponent(".codex/sessions"), modifiedSince: weekAgo)
        let newest = recent.max { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return da < db
        }
        guard let url = newest else { return }
        var st = FileState()
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
        st.offset = size > 500_000 ? size - 500_000 : 0
        // Parse with a far-future "today" so no tokens are counted, only limits.
        for line in readNew(url, &st) { parseCodex(line, into: &st, today: .distantFuture) }
    }

    private func files(under root: URL, modifiedSince: Date) -> [URL] {
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles]) else { return [] }
        var out: [URL] = []
        for case let url as URL in e where url.pathExtension == "jsonl" {
            let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if d >= modifiedSince { out.append(url) }
        }
        return out
    }

    private func readNew(_ url: URL, _ st: inout FileState) -> [Data] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        guard (try? h.seek(toOffset: st.offset)) != nil,
              let data = try? h.readToEnd(), !data.isEmpty else { return [] }
        st.offset += UInt64(data.count)
        var buf = st.partial + data
        var lines: [Data] = []
        while let nl = buf.firstIndex(of: 0x0A) {
            lines.append(buf[buf.startIndex..<nl])
            buf = buf[(nl + 1)...]
        }
        st.partial = Data(buf)
        return lines
    }

    private static let assistantMarker = Data(#""type":"assistant""#.utf8)
    private static let usageMarker = Data(#""token_usage_record""#.utf8)
    private static let countMarker = Data(#""token_count""#.utf8)

    private func date(_ obj: [String: Any]) -> Date? {
        (obj["timestamp"] as? String).flatMap { isoFormatter.date(from: $0) }
    }

    private func parseClaude(_ line: Data, into st: inout FileState, today: Date) {
        guard line.range(of: Self.assistantMarker) != nil,
              let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let msg = obj["message"] as? [String: Any],
              let u = msg["usage"] as? [String: Any],
              let t = date(obj), t >= today else { return }
        // One API response is logged as several lines (one per block) sharing an id.
        let id = (msg["id"] as? String) ?? (obj["requestId"] as? String) ?? UUID().uuidString
        guard st.seen.insert(id).inserted else { return }
        st.totals.input += (u["input_tokens"] as? Int ?? 0) + (u["cache_creation_input_tokens"] as? Int ?? 0)
        st.totals.cached += u["cache_read_input_tokens"] as? Int ?? 0
        st.totals.output += u["output_tokens"] as? Int ?? 0
        st.totals.responses += 1
    }

    private static let copilotUsageMarker = Data(#""session.usage_record""#.utf8)

    /// Copilot logs one usage record per model call. inputTokens includes the
    /// cache reads, so split those out.
    private func parseCopilot(_ line: Data, into st: inout FileState, today: Date) {
        guard line.range(of: Self.copilotUsageMarker) != nil,
              let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let d = obj["data"] as? [String: Any], let u = d["usage"] as? [String: Any],
              let t = date(obj), t >= today else { return }
        let input = u["inputTokens"] as? Int ?? 0
        let cached = u["cacheReadTokens"] as? Int ?? 0
        st.totals.input += max(0, input - cached)
        st.totals.cached += cached
        st.totals.output += u["outputTokens"] as? Int ?? 0
        st.totals.responses += 1
        if u["initiator"] as? String == "user" { st.totals.requests += 1 }
    }

    /// Antigravity keeps one gen_metadata row per model call. Its usage block
    /// (field 1.4) has 2 = fresh input, 5 = cached input, 3 = output incl.
    /// thinking. The call's time comes from the step it ran at (last_step_index).
    static func antigravityUsage(_ db: URL, since: Date) -> TokenTotals {
        var stepTimes: [Int: Date] = [:]
        AntigravityFeed.query(db, "SELECT idx, metadata FROM steps") { stmt in
            let meta = AntigravityFeed.blob(stmt, 1)
            if let created = PB.message(meta, 1), let secs = PB.varint(created, 1) {
                stepTimes[Int(sqlite3_column_int(stmt, 0))] = Date(timeIntervalSince1970: TimeInterval(secs))
            }
        }
        var t = TokenTotals()
        AntigravityFeed.query(db, "SELECT data FROM gen_metadata") { stmt in
            guard let m = PB.message(AntigravityFeed.blob(stmt, 0), 1), let u = PB.message(m, 4) else { return }
            var step = -1
            for kv in PB.all(m, 20) where PB.string(kv, 1) == "last_step_index" {
                step = Int(PB.string(kv, 2) ?? "") ?? -1
            }
            guard let when = stepTimes[step] ?? stepTimes[step + 1], when >= since else { return }
            t.input += Int(PB.varint(u, 2) ?? 0)
            t.cached += Int(PB.varint(u, 5) ?? 0)
            t.output += Int(PB.varint(u, 3) ?? 0)
            t.responses += 1
        }
        return t
    }

    private func parseCodex(_ line: Data, into st: inout FileState, today: Date) {
        if line.range(of: Self.usageMarker) != nil {
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let p = obj["payload"] as? [String: Any],
                  let u = p["usage"] as? [String: Any],
                  let t = date(obj), t >= today else { return }
            let input = u["input_tokens"] as? Int ?? 0
            let cached = u["cached_input_tokens"] as? Int ?? 0
            st.totals.input += max(0, input - cached)
            st.totals.cached += cached
            st.totals.output += u["output_tokens"] as? Int ?? 0
            st.totals.responses += 1
        } else if line.range(of: Self.countMarker) != nil {
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let p = obj["payload"] as? [String: Any],
                  let rl = p["rate_limits"] as? [String: Any],
                  let t = date(obj) else { return }
            if let (prev, _) = latestLimits, prev > t { return }
            let limits = ["primary", "secondary"].compactMap { key -> RateLimit? in
                guard let w = rl[key] as? [String: Any], let used = w["used_percent"] as? Double else { return nil }
                return RateLimit(usedPercent: used,
                                 windowMinutes: w["window_minutes"] as? Int ?? 0,
                                 resetsAt: Date(timeIntervalSince1970: w["resets_at"] as? Double ?? 0))
            }
            if !limits.isEmpty { latestLimits = (t, limits) }
        }
    }
}
