import Foundation

enum ClaudeError: LocalizedError {
    case notFound, loggedOut, failed(String)
    var errorDescription: String? {
        switch self {
        case .notFound: return "Claude Code isn't installed on this Mac. Install it, run claude once in Terminal to log in, then try again"
        case .loggedOut: return "Claude Code is logged out. Run claude in Terminal and use /login, then try again"
        case .failed(let s): return s
        }
    }
}

/// Finds and runs the `claude` CLI the user already has, so everything runs on their own plan.
enum ClaudeCLI {
    /// Apps opened from Finder get a bare PATH, so borrow the one from the user's shell (nvm, npm, brew).
    static let env: [String: String] = {
        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        var dirs = ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin",
                    "\(home)/.npm-global/bin", "\(home)/.bun/bin"]
        let nvm = "\(home)/.nvm/versions/node"
        dirs += ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []).sorted().reversed().map { "\(nvm)/\($0)/bin" }
        dirs += loginPath().split(separator: ":").map(String.init)
        dirs += ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        env["PATH"] = dirs.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
        env.removeValue(forKey: "CLAUDECODE")
        return env
    }()

    static let path: String? = {
        for dir in (env["PATH"] ?? "").split(separator: ":") {
            let p = "\(dir)/claude"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }()

    private static func loginPath() -> String {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        // login shell, not interactive: an interactive one can sit on an rc-file prompt and stall
        let out = run(shell, ["-lc", "printf '__NIB__%s' \"$PATH\""], timeout: 3)
        guard let r = out.range(of: "__NIB__") else { return "" }
        return String(out[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func version() -> String? {
        guard let path else { return nil }
        let v = run(path, ["--version"], timeout: 8).trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    /// Small blocking helper for quick commands. Capped so a hanging shell rc file can't freeze Chicken.
    private static func run(_ exe: String, _ args: [String], timeout: TimeInterval) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if exe != ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh" { p.environment = env }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        var data = Data()
        let reader = DispatchQueue(label: "chicken.run")
        reader.async { data = out.fileHandleForReading.readDataToEndOfFile() }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(30_000) }
        if p.isRunning { p.terminate() }
        reader.sync {}
        return String(data: data, encoding: .utf8) ?? ""
    }
}

/// One `claude -p` run. The message and screenshots go in on stdin as stream-json, so the model
/// sees the images directly instead of spending a turn reading files.
final class ClaudeRun {
    var onText: ((String) -> Void)?      // text of the current assistant message so far
    var onTool: ((String) -> Void)?      // a tool the model started using
    var onFinish: ((Result<String, Error>) -> Void)?
    private(set) var sessionID: String?

    private let args: [String]
    private let cwd: URL
    private let message: String
    private let images: [Data]
    private var partial = true
    private var process: Process?
    private var buffer = Data()
    private var current = ""
    private var sawPartial = false
    private var finalText: String?
    private var errorText: String?
    private var stderrText = ""
    private var cancelled = false
    private var finished = false

    init(args: [String], cwd: URL, message: String, images: [Data] = []) {
        self.args = args
        self.cwd = cwd
        self.message = message
        self.images = images
    }

    func start() {
        guard let path = ClaudeCLI.path else { return finish(.failure(ClaudeError.notFound)) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
            + (partial ? ["--include-partial-messages"] : []) + args
        p.currentDirectoryURL = cwd
        p.environment = ClaudeCLI.env
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            DispatchQueue.main.async { self?.consume(data) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let s = String(data: h.availableData, encoding: .utf8) ?? ""
            DispatchQueue.main.async { self?.stderrText += s }
        }
        p.terminationHandler = { [weak self] proc in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            let rest = outPipe.fileHandleForReading.readDataToEndOfFile()
            let status = proc.terminationStatus
            DispatchQueue.main.async {
                self?.consume(rest)
                self?.consume(Data("\n".utf8))
                self?.ended(status)
            }
        }
        process = p
        do { try p.run() } catch { return finish(.failure(ClaudeError.failed("Couldn't start Claude Code: \(error.localizedDescription)"))) }

        var content: [[String: Any]] = images.map {
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": $0.base64EncodedString()]]
        }
        content.append(["type": "text", "text": message])
        let msg: [String: Any] = ["type": "user", "message": ["role": "user", "content": content], "parent_tool_use_id": NSNull()]
        let writer = inPipe.fileHandleForWriting
        DispatchQueue.global().async {
            if var data = try? JSONSerialization.data(withJSONObject: msg) {
                data.append(0x0A)
                try? writer.write(contentsOf: data)
            }
            try? writer.close()
        }
    }

    func cancel() {
        cancelled = true
        process?.terminate()
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard !line.isEmpty, let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            handle(obj)
        }
    }

    private func handle(_ obj: [String: Any]) {
        if let sid = obj["session_id"] as? String, !sid.isEmpty { sessionID = sid }
        switch obj["type"] as? String {
        case "stream_event":
            guard let ev = obj["event"] as? [String: Any] else { return }
            switch ev["type"] as? String {
            case "message_start":
                current = ""
            case "content_block_start":
                if let block = ev["content_block"] as? [String: Any], block["type"] as? String == "tool_use", let name = block["name"] as? String { onTool?(name) }
            case "content_block_delta":
                if let delta = ev["delta"] as? [String: Any], delta["type"] as? String == "text_delta", let t = delta["text"] as? String {
                    sawPartial = true
                    current += t
                    onText?(current)
                }
            default: break
            }
        case "assistant":
            guard let msg = obj["message"] as? [String: Any], let blocks = msg["content"] as? [[String: Any]] else { return }
            for b in blocks where b["type"] as? String == "tool_use" { if !sawPartial, let n = b["name"] as? String { onTool?(n) } }
            let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
            if !sawPartial && !text.isEmpty { current = text; onText?(current) }
        case "result":
            let isError = obj["is_error"] as? Bool ?? false
            let result = obj["result"] as? String
            if isError || obj["subtype"] as? String != "success" {
                errorText = result ?? (obj["subtype"] as? String ?? "Claude Code stopped")
            } else {
                finalText = result ?? current
            }
        default: break
        }
    }

    private func ended(_ status: Int32) {
        guard !finished else { return }
        if cancelled { return finish(.failure(CancellationError())) }
        if let finalText {
            onText?(finalText)
            return finish(.success(finalText))
        }
        if partial, stderrText.contains("include-partial-messages") {
            // older Claude Code without token streaming: run again without it
            partial = false
            buffer = Data(); stderrText = ""; current = ""
            return start()
        }
        let detail = errorText ?? stderrText.split(separator: "\n").suffix(3).joined(separator: " ")
        let lower = detail.lowercased()
        if lower.contains("login") || lower.contains("api key") || lower.contains("authenticat") {
            return finish(.failure(ClaudeError.loggedOut))
        }
        finish(.failure(ClaudeError.failed(detail.isEmpty ? "Claude Code exited (\(status))" : String(detail.prefix(300)))))
    }

    private func finish(_ r: Result<String, Error>) {
        guard !finished else { return }
        finished = true
        onFinish?(r)
    }
}
