import Foundation
import SQLite3

/// Follows Google Antigravity conversations. Each one is a SQLite database
/// (~/.gemini/antigravity/conversations/<id>.db) whose `steps` table holds
/// protobuf-encoded steps. Titles live in conversation_summaries.db.
///
/// Step types seen so far: 14 = user message, 15 = model reply (text and/or
/// tool calls), 132 = tool run. Status 3 = finished, 7 = failed.
final class AntigravityFeed: Feed {
    init() { super.init(defaultTitle: "Antigravity") }

    private let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity")
    private var convDir: URL { home.appendingPathComponent("conversations") }
    private var timer: Timer?
    private var lastStamp = Date.distantPast
    private let queue = DispatchQueue(label: "antigravity-feed")

    func start() {
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.tick() }
    }

    /// A conversation counts as changed when its .db or its -wal file changes.
    private func stamp(_ db: URL) -> Date {
        max(modDate(db), modDate(URL(fileURLWithPath: db.path + "-wal")))
    }

    private func tick() {
        let pinned = self.pinned, current = currentURL
        queue.async { [weak self] in
            guard let self else { return }
            let files = ((try? FileManager.default.contentsOfDirectory(at: self.convDir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "db" }
            guard let target = pinned ?? files.max(by: { self.stamp($0) < self.stamp($1) }) else { return }
            let st = self.stamp(target)
            let switched = target != current
            guard switched || st != self.lastStamp else {
                DispatchQueue.main.async { self.settleIfQuiet() }
                return
            }
            self.lastStamp = st
            let turn = Self.readLatestTurn(target)
            let id = target.deletingPathExtension().lastPathComponent
            let meta = self.summary(id)
            DispatchQueue.main.async { self.apply(turn, url: target, id: id, meta: meta, stamp: st, switched: switched) }
        }
    }

    private func apply(_ t: Turn, url: URL, id: String, meta: (title: String, cwd: String)?, stamp: Date, switched: Bool) {
        if switched {
            reset()
            sessionId = id
            currentURL = url
        }
        if let meta {
            if !meta.title.isEmpty, title != meta.title { title = meta.title }
            cwd = meta.cwd
        }
        if prompt != t.prompt { prompt = t.prompt }
        if text != t.text { text = t.text }
        lastActivity = stamp
        let recent = Date().timeIntervalSince(stamp) < 120
        if t.finished || !recent {
            phase = t.text.isEmpty && t.prompt.isEmpty ? .idle : .done
            status = phase == .idle ? "Idle" : "Done"
        } else if let tool = t.tool {
            phase = .tool; status = tool
        } else if !t.text.isEmpty {
            phase = .writing; status = "Writing…"
        } else {
            phase = .thinking; status = "Thinking…"
        }
    }

    // MARK: reading the database

    struct Turn { var prompt = ""; var text = ""; var tool: String?; var finished = false }

    /// Everything from the last user message on.
    static func readLatestTurn(_ url: URL) -> Turn {
        var turn = Turn()
        query(url, """
            SELECT step_type, status, step_payload FROM steps
            WHERE idx >= COALESCE((SELECT MAX(idx) FROM steps WHERE step_type = 14), 0) ORDER BY idx
            """) { stmt in
            let type = sqlite3_column_int(stmt, 0)
            let status = sqlite3_column_int(stmt, 1)
            let payload = blob(stmt, 2)
            let done = status == 3 || status == 7
            switch type {
            case 14:
                if let m = PB.message(payload, 19), let s = PB.string(m, 2) { turn.prompt = s }
                turn.text = ""; turn.tool = nil; turn.finished = false
            case 15:
                guard let reply = PB.message(payload, 20) else { break }
                let calls = PB.all(reply, 7)
                if let s = PB.string(reply, 1), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    turn.text = turn.text.isEmpty ? s : turn.text + "\n\n" + s
                }
                if let c = calls.last {
                    turn.tool = describe(PB.string(c, 2) ?? "tool", PB.string(c, 3) ?? "")
                    turn.finished = false
                } else {
                    turn.tool = nil
                    turn.finished = done && !turn.text.isEmpty
                }
            case 132:
                if let call = PB.message(payload, 5).flatMap({ PB.message($0, 4) }) {
                    turn.tool = describe(PB.string(call, 2) ?? "tool", PB.string(call, 3) ?? "")
                }
                turn.finished = false
            default:
                break
            }
        }
        return turn
    }

    private static func describe(_ name: String, _ args: String) -> String {
        let input = (try? JSONSerialization.jsonObject(with: Data(args.utf8)) as? [String: Any]) ?? [:]
        var lowered: [String: Any] = [:]
        for (k, v) in input { lowered[k.prefix(1).lowercased() + k.dropFirst()] = v }   // "Path" -> "path"
        if let p = lowered["path"] as? String { lowered["file_path"] = p }
        if let c = lowered["commandLine"] as? String { lowered["command"] = c }
        let mapped: String
        switch name {
        case "run_command": mapped = "Bash"
        case "read_file", "view_file": mapped = "Read"
        case "edit_file", "write_file": mapped = "Edit"
        case "search_web", "read_url": mapped = "WebSearch"
        case "grep_search", "find_by_name": mapped = "Grep"
        default: mapped = name
        }
        return ClaudeFeed.describeTool(name: mapped, input: lowered)
    }

    private func summary(_ id: String) -> (title: String, cwd: String)? {
        var out: (String, String)?
        Self.query(home.appendingPathComponent("conversation_summaries.db"),
                   "SELECT title, workspace_uris FROM conversation_summaries WHERE conversation_id = ?", bind: [id]) { stmt in
            out = (Self.text(stmt, 0), Self.pathFromURIs(Self.text(stmt, 1)))
        }
        return out
    }

    override func recentSessions() -> [SessionInfo] {
        var out: [SessionInfo] = []
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        let files = ((try? FileManager.default.contentsOfDirectory(at: convDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "db" }
            .map { ($0, stamp($0)) }.filter { $0.1 > cutoff }.sorted { $0.1 > $1.1 }
        for (url, date) in files.prefix(15) {
            let id = url.deletingPathExtension().lastPathComponent
            let meta = summary(id)
            let title = meta?.title.isEmpty == false ? meta!.title
                : (Self.readLatestTurn(url).prompt.prefix(80).description)
            let cwd = meta?.cwd ?? ""
            out.append(SessionInfo(url: url, title: title.isEmpty ? "Untitled Antigravity chat" : title,
                                   project: cwd.isEmpty ? "" : (cwd as NSString).lastPathComponent, modified: date))
        }
        return out
    }

    /// workspace_uris may hold one or more file:// URIs; take the first.
    private static func pathFromURIs(_ s: String) -> String {
        guard let r = s.range(of: #"file://[^\s,\]"]+"#, options: .regularExpression),
              let u = URL(string: String(s[r])) else { return "" }
        return u.path
    }

    // MARK: SQLite helpers

    static func query(_ url: URL, _ sql: String, bind: [String] = [], row: (OpaquePointer) -> Void) {
        // Normal read-only open first. With Antigravity closed, a WAL database
        // may have no -shm file, which a read-only connection can't create;
        // then read the file as an immutable snapshot instead.
        var db: OpaquePointer?, stmt: OpaquePointer?
        for immutable in [false, true] {
            let ok: Bool
            if immutable {
                var c = URLComponents(); c.scheme = "file"; c.path = url.path
                c.queryItems = [URLQueryItem(name: "immutable", value: "1")]
                ok = sqlite3_open_v2(c.string ?? "", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK
            } else {
                ok = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK
            }
            if ok {
                sqlite3_busy_timeout(db, 200)
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK { break }
            }
            sqlite3_close(db); db = nil; stmt = nil
        }
        guard let db, let stmt else { return }
        defer { sqlite3_finalize(stmt); sqlite3_close(db) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, v) in bind.enumerated() { sqlite3_bind_text(stmt, Int32(i + 1), v, -1, transient) }
        while sqlite3_step(stmt) == SQLITE_ROW { row(stmt) }
    }

    static func blob(_ stmt: OpaquePointer, _ col: Int32) -> Data {
        guard let p = sqlite3_column_blob(stmt, col) else { return Data() }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, col)))
    }

    private static func text(_ stmt: OpaquePointer, _ col: Int32) -> String {
        guard let p = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: p)
    }
}

/// Just enough protobuf wire-format reading to pull fields out by number.
enum PB {
    /// All length-delimited values of field `number` at the top level of `data`.
    static func all(_ data: Data, _ number: Int) -> [Data] {
        let b = [UInt8](data)
        var i = 0, out: [Data] = []
        func varint() -> UInt64? {
            var v: UInt64 = 0, shift: UInt64 = 0
            while i < b.count {
                let c = b[i]; i += 1
                v |= UInt64(c & 0x7f) << shift
                if c < 0x80 { return v }
                shift += 7
                if shift > 63 { return nil }
            }
            return nil
        }
        while i < b.count {
            guard let key = varint() else { break }
            let field = Int(key >> 3)
            switch key & 7 {
            case 0: guard varint() != nil else { return out }
            case 1: i += 8
            case 5: i += 4
            case 2:
                guard let n = varint(), i + Int(n) <= b.count else { return out }
                if field == number { out.append(Data(b[i..<(i + Int(n))])) }
                i += Int(n)
            default: return out
            }
        }
        return out
    }

    static func message(_ data: Data, _ number: Int) -> Data? { all(data, number).first }

    /// The first varint value of field `number` at the top level of `data`.
    static func varint(_ data: Data, _ number: Int) -> UInt64? {
        let b = [UInt8](data)
        var i = 0
        func read() -> UInt64? {
            var v: UInt64 = 0, shift: UInt64 = 0
            while i < b.count {
                let c = b[i]; i += 1
                v |= UInt64(c & 0x7f) << shift
                if c < 0x80 { return v }
                shift += 7
                if shift > 63 { return nil }
            }
            return nil
        }
        while i < b.count {
            guard let key = read() else { return nil }
            switch key & 7 {
            case 0:
                guard let v = read() else { return nil }
                if Int(key >> 3) == number { return v }
            case 1: i += 8
            case 5: i += 4
            case 2: guard let n = read() else { return nil }; i += Int(n)
            default: return nil
            }
        }
        return nil
    }
    static func string(_ data: Data, _ number: Int) -> String? {
        all(data, number).first.flatMap { String(data: $0, encoding: .utf8) }
    }
}
