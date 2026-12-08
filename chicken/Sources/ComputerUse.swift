import AppKit
import ApplicationServices

/// Something the model wants done on the Mac. Coordinates are pixels in that screen's screenshot.
enum Action: Equatable {
    case click(x: Double, y: Double, screen: Int, count: Int, right: Bool)
    case type(String)
    case key(String)
    case scroll(x: Double, y: Double, amount: Int, screen: Int)
    case open(String)
    case openURL(String)
    case wait(Double)
}

struct ActParsed: Equatable {
    var text: String
    var actions: [Action]
    var done: Bool
    var ask: Bool
}

enum ActTags {
    private static let regex = try! NSRegularExpression(
        pattern: #"\[(CLICK|DOUBLECLICK|RIGHTCLICK|TYPE|KEY|SCROLL|OPENURL|OPEN|WAIT|DONE|ASK)(?::([^\]]*))?\]"#)

    static func parse(_ raw: String) -> ActParsed {
        var actions: [Action] = []
        var done = false, ask = false
        let ns = raw as NSString
        for m in regex.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
            let kind = ns.substring(with: m.range(at: 1))
            let body = m.range(at: 2).location == NSNotFound ? "" : ns.substring(with: m.range(at: 2))
            switch kind {
            case "DONE": done = true
            case "ASK": ask = true
            case "TYPE": if !body.isEmpty { actions.append(.type(body)) }
            case "KEY": if !body.isEmpty { actions.append(.key(body.trimmingCharacters(in: .whitespaces).lowercased())) }
            case "OPEN": if !body.isEmpty { actions.append(.open(body.trimmingCharacters(in: .whitespaces))) }
            case "OPENURL": actions.append(.openURL(body.trimmingCharacters(in: .whitespaces)))
            case "WAIT": actions.append(.wait(min(5, max(0.2, Double(body.trimmingCharacters(in: .whitespaces)) ?? 1))))
            default:
                let (nums, screen) = numbers(body)
                if kind == "SCROLL", nums.count >= 3 {
                    actions.append(.scroll(x: nums[0], y: nums[1], amount: Int(nums[2]), screen: screen))
                } else if nums.count >= 2 {
                    actions.append(.click(x: nums[0], y: nums[1], screen: screen,
                                          count: kind == "DOUBLECLICK" ? 2 : 1, right: kind == "RIGHTCLICK"))
                }
            }
        }
        var text = regex.stringByReplacingMatches(in: raw, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        text = Tags.parse(text).text // same clean-up as answers, hides half-written tags
        return ActParsed(text: text, actions: actions, done: done, ask: ask)
    }

    private static func numbers(_ body: String) -> ([Double], Int) {
        var parts = body.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
        var screen = 1
        if let last = parts.last, last.lowercased().hasPrefix("screen") {
            screen = Int(last.dropFirst(6)) ?? 1
            parts.removeLast()
        }
        return ((parts.first ?? "").split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }, screen)
    }
}

/// Posts real mouse and keyboard events. Needs Accessibility permission.
enum Executor {
    static var trusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    private static let source = CGEventSource(stateID: .hidSystemState)

    /// AppKit global point (y up) -> Quartz global point (y down from the top of the main display).
    static func quartz(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - p.y)
    }

    static func click(at p: CGPoint, count: Int, right: Bool) {
        let q = quartz(p)
        let (down, up, button): (CGEventType, CGEventType, CGMouseButton) = right ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: q, mouseButton: button)?.post(tap: .cghidEventTap)
        usleep(30_000)
        for n in 1...max(1, count) {
            for type in [down, up] {
                let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: q, mouseButton: button)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                e?.post(tap: .cghidEventTap)
                usleep(12_000)
            }
            usleep(40_000)
        }
    }

    static func type(_ text: String) {
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            let chunk = Array(units[i..<min(i + 16, units.count)])
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                e?.flags = []
                e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                e?.post(tap: .cghidEventTap)
            }
            usleep(12_000)
            i += 16
        }
    }

    /// "cmd+shift+t", "return", "escape" ... Returns false for a key it doesn't know.
    @discardableResult
    static func key(_ combo: String) -> Bool {
        var flags: CGEventFlags = []
        var code: CGKeyCode?
        for part in combo.split(separator: "+").map({ String($0).trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "alt", "option", "opt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default: code = keyCodes[part]
            }
        }
        guard let code else { return false }
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
            usleep(15_000)
        }
        return true
    }

    static func scroll(at p: CGPoint, amount: Int) {
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: quartz(p), mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(30_000)
        let steps = max(1, min(20, abs(amount)))
        for _ in 0..<steps {
            CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: Int32(amount > 0 ? -3 : 3), wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
            usleep(16_000)
        }
    }

    static func open(app name: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", name]
        try? p.run()
    }

    static func open(url: String) {
        guard let u = URL(string: url), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return }
        NSWorkspace.shared.open(u)
    }

    static let keyCodes: [String: CGKeyCode] = {
        var m: [String: CGKeyCode] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
            "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
            "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
            "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
            ".": 47, "`": 50,
            "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
            "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
            "left": 123, "right": 124, "down": 125, "up": 126,
        ]
        let f: [CGKeyCode] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for (i, c) in f.enumerated() { m["f\(i + 1)"] = c }
        return m
    }()
}
