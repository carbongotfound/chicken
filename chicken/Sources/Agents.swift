import AppKit
import UserNotifications

struct AgentTask: Codable, Identifiable, Equatable {
    enum Status: String, Codable { case running, done, failed, stopped }
    var id = UUID()
    var prompt: String
    var folder: String
    var status = Status.running
    var started = Date()
    var ended: Date?
    var activity = "Starting"
    var result = ""
    var sessionID: String?
}

/// Background Claude Code runs, each in its own folder under ~/Chicken Agents.
final class Agents: ObservableObject {
    @Published private(set) var tasks: [AgentTask]
    private var runs: [UUID: ClaudeRun] = [:]
    static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Chicken Agents", isDirectory: true)

    var runningCount: Int { tasks.filter { $0.status == .running }.count }

    init() {
        var saved = Store.load("agents.json", as: [AgentTask].self) ?? []
        for i in saved.indices where saved[i].status == .running { saved[i].status = .stopped; saved[i].activity = "Stopped when Chicken quit" }
        tasks = saved
    }

    func start(_ prompt: String) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        Task { @MainActor in
            let shots = (try? await Capture.all()) ?? []
            let stamp = DateFormatter()
            stamp.dateFormat = "yyyy-MM-dd HHmm"
            let slug = prompt.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.prefix(5).joined(separator: "-")
            let folder = Self.root.appendingPathComponent("\(stamp.string(from: Date())) \(slug)", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            let task = AgentTask(prompt: prompt, folder: folder.path)
            tasks.insert(task, at: 0)
            save()

            let full = Settings.shared.agentFullAccess
            var args = ["--model", Settings.shared.agentModel.rawValue, "--append-system-prompt", Prompts.agent]
            if full {
                args += ["--dangerously-skip-permissions"]
            } else {
                args += ["--permission-mode", "acceptEdits",
                         "--allowedTools", "Read,Write,Edit,MultiEdit,Glob,Grep,LS,WebSearch,WebFetch,TodoWrite"]
            }
            let message = "Task: \(prompt)" + (shots.isEmpty ? "" : "\n\nScreens attached:\n" + Capture.describe(shots))
            let run = ClaudeRun(args: args, cwd: folder, message: message, images: shots.map(\.jpeg))
            run.onTool = { [weak self] name in self?.update(task.id) { $0.activity = Self.friendly(name) } }
            run.onText = { [weak self] text in
                let line = text.split(separator: "\n").last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
                if !line.isEmpty { self?.update(task.id) { $0.activity = String(line.prefix(90)) } }
            }
            run.onFinish = { [weak self, weak run] result in self?.finished(task.id, result, session: run?.sessionID) }
            runs[task.id] = run
            run.start()
        }
    }

    func stop(_ id: UUID) {
        runs[id]?.cancel()
        update(id) { $0.status = .stopped; $0.ended = Date(); $0.activity = "Stopped" }
    }

    func remove(_ id: UUID) {
        guard tasks.first(where: { $0.id == id })?.status != .running else { return }
        tasks.removeAll { $0.id == id }
        save()
    }

    func openFolder(_ t: AgentTask) { NSWorkspace.shared.open(URL(fileURLWithPath: t.folder)) }

    /// Opens Terminal in the agent's folder with an interactive Claude Code session picking up where it left off.
    func continueInTerminal(_ t: AgentTask) {
        let folder = URL(fileURLWithPath: t.folder)
        let script = folder.appendingPathComponent(".chicken-continue.command")
        let resume = t.sessionID.map { "claude --resume \($0)" } ?? "claude --continue"
        let body = "#!/bin/zsh -l\ncd \(shellQuote(t.folder)) && \(resume)\n"
        do {
            try body.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            NSWorkspace.shared.open(script)
        } catch {
            NSLog("Chicken: \(error)")
        }
    }

    private func finished(_ id: UUID, _ result: Result<String, Error>, session: String?) {
        runs[id] = nil
        guard tasks.first(where: { $0.id == id })?.status == .running else { return }
        update(id) { t in
            t.ended = Date()
            t.sessionID = session
            switch result {
            case .success(let text): t.status = .done; t.result = text; t.activity = "Done"
            case .failure(let error): t.status = .failed; t.result = error.localizedDescription; t.activity = "Failed"
            }
        }
        if let t = tasks.first(where: { $0.id == id }) { notify(t) }
    }

    private func notify(_ t: AgentTask) {
        let content = UNMutableNotificationContent()
        content.title = t.status == .done ? "Agent finished" : "Agent failed"
        content.body = t.prompt
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: t.id.uuidString, content: content, trigger: nil))
    }

    private func update(_ id: UUID, _ change: (inout AgentTask) -> Void) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        change(&tasks[i])
        save()
    }

    private func save() { Store.save(tasks, "agents.json") }

    private func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func friendly(_ tool: String) -> String {
        switch tool {
        case "WebSearch": return "Searching the web"
        case "WebFetch": return "Reading a page"
        case "Write", "Edit", "MultiEdit": return "Writing files"
        case "Read", "Glob", "Grep", "LS": return "Reading files"
        case "Bash": return "Running a command"
        case "TodoWrite": return "Planning"
        default: return tool.hasPrefix("mcp__") ? "Using \(tool.split(separator: "_").dropFirst(2).first ?? "a tool")" : "Using \(tool)"
        }
    }
}
