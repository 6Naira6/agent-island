import Foundation

/// Sends a prompt into an existing session by resuming it headlessly:
///   claude -p --resume <id> "<prompt>"
///   codex exec resume <id> "<prompt>"
///   copilot -p "<prompt>" --resume <id> -s
///   Antigravity: a local HTTP call to its running app (see AntigravityBridge)
/// The reply is written to the same session log, so the feed shows it.
enum SessionSender {
    enum Agent { case claude, codex, copilot, antigravity }

    static func send(_ prompt: String, agent: Agent, sessionId: String, cwd: String,
                     completion: @escaping (_ error: String?) -> Void) {
        guard !sessionId.isEmpty else { completion("No session to send to yet"); return }
        let name: String, args: [String]
        switch agent {
        case .claude: name = "claude"; args = ["-p", "--resume", sessionId, prompt]
        case .codex: name = "codex"; args = ["exec", "resume", "--skip-git-repo-check", sessionId, prompt]
        case .copilot: name = "copilot"; args = ["-p", prompt, "--resume", sessionId, "-s"]
        case .antigravity:
            DispatchQueue.global(qos: .userInitiated).async {
                let err = AntigravityBridge.send(prompt, conversationId: sessionId)
                DispatchQueue.main.async { completion(err) }
            }
            return
        }
        guard let exe = findExecutable(name) else { completion("Couldn't find the \(name) command"); return }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if !cwd.isEmpty, FileManager.default.fileExists(atPath: cwd) {
            p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath.joined(separator: ":") + ":" + (env["PATH"] ?? "")
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        let errPipe = Pipe(), outPipe = Pipe()
        p.standardError = errPipe
        p.standardOutput = outPipe

        // Drain output as it comes so a chatty CLI can't block on a full pipe.
        let buffer = OutputBuffer()
        outPipe.fileHandleForReading.readabilityHandler = { buffer.append(\.out, $0.availableData) }
        errPipe.fileHandleForReading.readabilityHandler = { buffer.append(\.err, $0.availableData) }

        p.terminationHandler = { proc in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            let (out, err) = buffer.strings()
            DispatchQueue.main.async {
                if proc.terminationStatus == 0 { completion(nil); return }
                let msg = (err.isEmpty ? out : err).split(separator: "\n").last.map(String.init) ?? "exit \(proc.terminationStatus)"
                completion(msg)
            }
        }
        do { try p.run() } catch { completion(error.localizedDescription) }
    }

    private static var searchPath: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.claude/local",
                "\(home)/.npm-global/bin", "\(home)/.bun/bin", "/usr/bin"]
    }

    static func findExecutable(_ name: String) -> String? {
        searchPath.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// Keeps only the last bit of each stream (enough for an error message).
private final class OutputBuffer {
    var out = Data(), err = Data()
    private let lock = NSLock()
    func append(_ key: ReferenceWritableKeyPath<OutputBuffer, Data>, _ d: Data) {
        lock.lock(); defer { lock.unlock() }
        self[keyPath: key].append(d)
        if self[keyPath: key].count > 16_000 { self[keyPath: key] = self[keyPath: key].suffix(8_000) }
    }
    func strings() -> (String, String) {
        lock.lock(); defer { lock.unlock() }
        return (String(decoding: out, as: UTF8.self), String(decoding: err, as: UTF8.self))
    }
}

/// Antigravity has no CLI that can message an existing chat from outside the
/// app. Its running background server (language_server) does accept the same
/// call its own window makes, on a local HTTP port guarded by a token:
///   POST http://127.0.0.1:<port>/exa.language_server_pb.LanguageServerService/SendUserCascadeMessage
///   {"cascadeId": "<conversation id>", "items": [{"text": "<prompt>"}]}
/// The token is in the server's environment (ANTIGRAVITY_SERVER_CSRF_TOKEN) and
/// the port is in its log. This is an internal API, so it may change.
enum AntigravityBridge {
    /// Returns nil on success, else a short error. Call off the main thread.
    static func send(_ prompt: String, conversationId: String) -> String? {
        guard let pid = run("/usr/bin/pgrep", ["-f", "Antigravity.app/Contents/Resources/bin/language_server"])
            .split(separator: "\n").first.map(String.init) else {
            return "Open Antigravity to send it messages"
        }
        let env = run("/bin/ps", ["eww", "-o", "command=", "-p", pid])
        guard let token = env.split(separator: " ")
            .first(where: { $0.hasPrefix("ANTIGRAVITY_SERVER_CSRF_TOKEN=") })?
            .split(separator: "=", maxSplits: 1).last.map(String.init), !token.isEmpty else {
            return "Couldn't connect to Antigravity"
        }
        guard let port = httpPort(pid: pid) else { return "Couldn't find Antigravity's port" }

        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/exa.language_server_pb.LanguageServerService/SendUserCascadeMessage")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        for (k, v) in ["Content-Type": "application/json", "Connect-Protocol-Version": "1",
                       "x-codeium-csrf-token": token, "x-antigravity-csrf-token": token] {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "cascadeId": conversationId, "items": [["text": prompt]],
        ])
        var result: String? = "Antigravity didn't answer"
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, resp, error in
            defer { done.signal() }
            if let error { result = error.localizedDescription; return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 { result = nil; return }
            // Connect errors look like {"code":"...","message":"..."}.
            let msg = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["message"] as? String
            result = "Antigravity: " + (msg ?? "HTTP \(code)")
        }.resume()
        _ = done.wait(timeout: .now() + 25)
        return result
    }

    /// The server logs "listening on random port at <n> for HTTP"; check the
    /// newest such line is still a port this process listens on.
    private static func httpPort(pid: String) -> Int? {
        let log = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Antigravity/language_server.log")
        let listening = run("/usr/sbin/lsof", ["-nP", "-a", "-p", pid, "-iTCP", "-sTCP:LISTEN"])
        let text = readChunk(log, count: 2_000_000, fromEnd: true)
        var port: Int?
        for line in text.split(separator: "\n") where line.contains("for HTTP") && !line.contains("HTTPS") {
            if let r = line.range(of: #"port at (\d+) for HTTP"#, options: .regularExpression),
               let n = Int(line[r].filter(\.isNumber)) { port = n }
        }
        if let port, listening.isEmpty || listening.contains(":\(port) ") { return port }
        return nil
    }

    private static func run(_ exe: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
