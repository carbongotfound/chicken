import AppKit
import Network
import ScreenCaptureKit
import ServiceManagement

/// Chicken Remote: runs on the MacBook, shows itself on the local network, and carries out signed commands
/// (screenshot, click, type, keys) sent from the Mac mini. The menu bar icon turns orange while it's being driven.
@main
struct AgentMain {
    static func main() {
        let app = NSApplication.shared
        let agent = Agent()
        app.delegate = agent
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class Agent: NSObject, NSApplicationDelegate {
    private var listener: NWListener?
    private var item: NSStatusItem!
    private var status: NSMenuItem!
    private var seen: [String: Int] = [:]
    private var lastCommand = Date.distantPast
    private var scale: CGFloat = 1 // screenshot pixels to screen points
    private var awake: NSObjectProtocol? // keeps the display on (so the Mac doesn't lock) while the mini is driving

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        status = NSMenuItem(title: "Chicken Remote: waiting for the Mac mini", action: nil, keyEquivalent: "")
        menu.addItem(status)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Chicken Remote", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        paint()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.paint() }

        // ask once for what it needs: control (Accessibility) and seeing the screen (Screen Recording); start at login
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        try? SMAppService.mainApp.register()
        listen()
    }

    private func paint() {
        let busy = Date().timeIntervalSince(lastCommand) < 4
        let image = NSImage(systemSymbolName: busy ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right",
                            accessibilityDescription: "Chicken Remote")
        image?.isTemplate = !busy
        item.button?.image = image
        item.button?.contentTintColor = busy ? NSColor(red: 0.94, green: 0.41, blue: 0.24, alpha: 1) : nil
        let driven = Date().timeIntervalSince(lastCommand) < 30 * 60
        if driven, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled],
                                                          reason: "Being controlled from the Mac mini")
        } else if !driven, let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil }
        if busy { status.title = "Chicken Remote: being controlled from the Mac mini" }
        else if status.title.hasPrefix("Chicken Remote: being") { status.title = "Chicken Remote: connected, idle" }
    }

    private func listen() {
        do {
            let l = try NWListener(using: .tcp)
            l.service = NWListener.Service(name: Host.current().localizedName ?? "MacBook", type: Remote.service)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { [weak self] state in
                if case .failed = state { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.listen() } }
            }
            l.start(queue: .main)
            listener = l
        } catch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.listen() }
        }
    }

    private func accept(_ c: NWConnection) {
        guard Remote.isLocal(c.endpoint) else { c.cancel(); return }
        c.start(queue: .main)
        serve(Lines(c))
    }

    private func serve(_ lines: Lines) {
        lines.read { [weak self] data in
            guard let self, let data else { lines.conn.cancel(); return }
            self.handle(data) { reply in
                lines.send((try? JSONEncoder().encode(reply)) ?? Data("{\"ok\":false}".utf8))
                self.serve(lines)
            }
        }
    }

    private func handle(_ data: Data, done: @escaping (Reply) -> Void) {
        let now = Int(Date().timeIntervalSince1970)
        guard let env = try? JSONDecoder().decode(Envelope.self, from: data), Remote.verify(env),
              abs(now - env.ts) <= Remote.maxAge, seen[env.nonce] == nil else { return done(Reply(ok: false, error: "rejected")) }
        seen[env.nonce] = env.ts
        seen = seen.filter { now - $0.value <= Remote.maxAge * 2 }
        guard let cmd = try? JSONDecoder().decode(Command.self, from: Data(env.body.utf8)) else { return done(Reply(ok: false, error: "bad command")) }
        lastCommand = Date()
        paint()

        if ["move", "click", "drag", "scroll", "type", "key"].contains(cmd.cmd) && !AXIsProcessTrusted() {
            return done(Reply(ok: false, error: "Chicken Remote needs Accessibility on the MacBook"))
        }
        func pt(_ x: Double?, _ y: Double?) -> CGPoint { CGPoint(x: CGFloat(x ?? 0) * scale, y: CGFloat(y ?? 0) * scale) }
        switch cmd.cmd {
        case "screenshot":
            Task { @MainActor in done(await self.screenshot()) }
            return
        case "move":
            mouse(.mouseMoved, pt(cmd.x, cmd.y))
        case "click":
            let p = pt(cmd.x, cmd.y), right = cmd.button == "right"
            mouse(.mouseMoved, p)
            for n in 1...max(1, min(cmd.count ?? 1, 3)) {
                mouse(right ? .rightMouseDown : .leftMouseDown, p, right ? .right : .left, clicks: n)
                mouse(right ? .rightMouseUp : .leftMouseUp, p, right ? .right : .left, clicks: n)
            }
        case "drag":
            let a = pt(cmd.x, cmd.y), b = pt(cmd.x2, cmd.y2)
            mouse(.mouseMoved, a)
            mouse(.leftMouseDown, a)
            for i in 1...20 {
                let t = CGFloat(i) / 20
                mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                usleep(8000)
            }
            mouse(.leftMouseUp, b)
        case "scroll":
            mouse(.mouseMoved, pt(cmd.x, cmd.y))
            CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(-(cmd.dy ?? 3)), wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
        case "type":
            type(cmd.text ?? "")
        case "key":
            guard key(cmd.text ?? "") else { return done(Reply(ok: false, error: "unknown key")) }
        case "open":
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-a", cmd.text ?? ""]
            try? p.run()
            p.waitUntilExit()
            if p.terminationStatus != 0 { return done(Reply(ok: false, error: "couldn't open \(cmd.text ?? "")")) }
        case "info":
            let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
            let size = NSScreen.main?.frame.size ?? .zero
            return done(Reply(ok: true, info: "front app: \(front); screen: \(Int(size.width))x\(Int(size.height)) pt; "
                + "accessibility: \(AXIsProcessTrusted()); screen recording: \(CGPreflightScreenCaptureAccess())"))
        default:
            return done(Reply(ok: false, error: "unknown command \(cmd.cmd)"))
        }
        done(Reply(ok: true))
    }

    // MARK: actions

    @MainActor private func screenshot() async -> Reply {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
                return Reply(ok: false, error: "no display")
            }
            let config = SCStreamConfiguration()
            let k = min(1, 1568 / CGFloat(max(display.width, display.height)))
            config.width = Int(CGFloat(display.width) * k)
            config.height = Int(CGFloat(display.height) * k)
            config.showsCursor = true
            let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: config)
            scale = CGFloat(display.width) / CGFloat(image.width)
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return Reply(ok: false, error: "encode failed") }
            return Reply(ok: true, png: png.base64EncodedString(), width: image.width, height: image.height)
        } catch {
            return Reply(ok: false, error: "screen recording isn't allowed for Chicken Remote yet (\(error.localizedDescription))")
        }
    }

    private func mouse(_ type: CGEventType, _ p: CGPoint, _ button: CGMouseButton = .left, clicks: Int = 1) {
        let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button)
        e?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        e?.post(tap: .cghidEventTap)
        usleep(12000)
    }

    private func type(_ text: String) {
        var chars = Array(text.utf16)[...]
        while !chars.isEmpty {
            // one character per event: Terminal and some other apps drop multi-character unicode events
            let n = chars.first.map { UTF16.isLeadSurrogate($0) ? 2 : 1 } ?? 1
            let chunk = Array(chars.prefix(n))
            chars = chars.dropFirst(n)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                e?.post(tap: .cghidEventTap)
            }
            usleep(4000)
        }
    }

    private static let codes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
        "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51, "backspace": 51,
        "escape": 53, "esc": 53, "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "forwarddelete": 117, "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
    ]

    /// "cmd+shift+g", "return", "escape"...
    private func key(_ combo: String) -> Bool {
        var flags: CGEventFlags = []
        var code: CGKeyCode?
        for part in combo.lowercased().split(separator: "+").map(String.init) {
            switch part {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "alt", "option", "opt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default: code = Self.codes[part]
            }
        }
        guard let code else { return false }
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
        return true
    }
}
