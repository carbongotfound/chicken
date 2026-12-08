import Foundation
import Network

/// mbctl: the Mac mini side. Finds Chicken Remote on the network by itself (Bonjour, no IP needed) and sends it commands.
///   mbctl watch <folder>   relay: runs every <name>.json dropped in <folder>/inbox, answers in <folder>/outbox
///   mbctl '<json>'         one command, e.g. mbctl '{"cmd":"click","x":100,"y":200}'
///   mbctl selftest
@main
struct Client {
    static func main() {
        let args = CommandLine.arguments.dropFirst()
        switch args.first {
        case "selftest": selftest()
        case "watch": watch(URL(fileURLWithPath: args.dropFirst().first ?? FileManager.default.currentDirectoryPath))
        case let json?:
            guard let cmd = try? JSONDecoder().decode(Command.self, from: Data(json.utf8)) else { fail("not a command: \(json)") }
            let reply = Relay().send(cmd)
            if let png = reply.png, let data = Data(base64Encoded: png) {
                let out = URL(fileURLWithPath: "mbctl-screenshot.png")
                try? data.write(to: out)
                print("screenshot \(reply.width ?? 0)x\(reply.height ?? 0) saved to \(out.path)")
            } else { print(reply.ok ? "ok \(reply.info ?? "")" : "error: \(reply.error ?? "?")") }
        default: fail("usage: mbctl watch <folder> | mbctl '<json command>' | mbctl selftest")
        }
    }

    static func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }

    static func watch(_ dir: URL) {
        let fm = FileManager.default, inbox = dir.appendingPathComponent("inbox"), outbox = dir.appendingPathComponent("outbox")
        try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        try? fm.createDirectory(at: outbox, withIntermediateDirectories: true)
        let relay = Relay()
        print("watching \(inbox.path)")
        while true {
            let jobs = ((try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            for job in jobs {
                let name = job.deletingPathExtension().lastPathComponent
                var reply: Reply
                if let data = try? Data(contentsOf: job), let cmd = try? JSONDecoder().decode(Command.self, from: data) {
                    reply = relay.send(cmd)
                } else { reply = Reply(ok: false, error: "couldn't read \(job.lastPathComponent)") }
                if let png = reply.png, let data = Data(base64Encoded: png) {
                    try? data.write(to: outbox.appendingPathComponent(name + ".png"))
                    reply.png = nil
                }
                try? fm.removeItem(at: job)
                try? JSONEncoder().encode(reply).write(to: outbox.appendingPathComponent(name + ".json"))
                print("\(name): \(reply.ok ? "ok" : reply.error ?? "error")")
            }
            usleep(200_000)
        }
    }

    static func selftest() {
        let env = Remote.envelope(#"{"cmd":"info"}"#)
        precondition(Remote.verify(env), "signature should verify")
        var bad = env
        bad.body = #"{"cmd":"type","text":"x"}"#
        precondition(!Remote.verify(bad), "a changed command must fail")
        precondition(Remote.isPrivate(v4: [192, 168, 1, 20]) && Remote.isPrivate(v4: [10, 0, 0, 5]) && Remote.isPrivate(v4: [172, 20, 1, 1]))
        precondition(!Remote.isPrivate(v4: [8, 8, 8, 8]) && !Remote.isPrivate(v4: [172, 32, 0, 1]))
        print("selftest ok")
    }
}

/// Finds the MacBook and sends one command per connection; finds it again if it moved.
final class Relay {
    private var endpoint: NWEndpoint?
    private let queue = DispatchQueue(label: "mbctl")

    func send(_ cmd: Command) -> Reply {
        for attempt in 0..<2 {
            if endpoint == nil || attempt > 0 { endpoint = discover() }
            guard let endpoint else { return Reply(ok: false, error: "couldn't find Chicken Remote on the network (is it running on the MacBook?)") }
            if let reply = exchange(cmd, with: endpoint) { return reply }
        }
        return Reply(ok: false, error: "Chicken Remote didn't answer")
    }

    private func discover(timeout: Double = 6) -> NWEndpoint? {
        let browser = NWBrowser(for: .bonjour(type: Remote.service, domain: nil), using: .tcp)
        let found = DispatchSemaphore(value: 0)
        var result: NWEndpoint?
        browser.browseResultsChangedHandler = { results, _ in
            if result == nil, let first = results.first { result = first.endpoint; found.signal() }
        }
        browser.start(queue: queue)
        _ = found.wait(timeout: .now() + timeout)
        browser.cancel()
        return result
    }

    private func exchange(_ cmd: Command, with endpoint: NWEndpoint) -> Reply? {
        guard let body = try? String(decoding: JSONEncoder().encode(cmd), as: UTF8.self),
              let line = try? JSONEncoder().encode(Remote.envelope(body)) else { return nil }
        let conn = NWConnection(to: endpoint, using: .tcp)
        let lines = Lines(conn)
        let done = DispatchSemaphore(value: 0)
        var reply: Reply?
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                lines.send(line)
                lines.read { data in
                    if let data { reply = try? JSONDecoder().decode(Reply.self, from: data) }
                    done.signal()
                }
            case .failed, .cancelled: done.signal()
            default: break
            }
        }
        conn.start(queue: queue)
        _ = done.wait(timeout: .now() + 20)
        conn.cancel()
        return reply
    }
}
