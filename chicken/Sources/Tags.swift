import Foundation
import CoreGraphics

/// Things the model can put on screen. Coordinates are pixels in that screen's screenshot.
enum Mark: Equatable {
    case point(x: Double, y: Double, label: String, screen: Int)
    case circle(x: Double, y: Double, r: Double, label: String, screen: Int)
    case note(x: Double, y: Double, text: String, screen: Int)
    case box(x: Double, y: Double, w: Double, h: Double, label: String, screen: Int)
    case arrow(x1: Double, y1: Double, x2: Double, y2: Double, screen: Int)

    var screen: Int {
        switch self {
        case let .point(_, _, _, s), let .circle(_, _, _, _, s), let .note(_, _, _, s), let .box(_, _, _, _, _, s), let .arrow(_, _, _, _, s): return s
        }
    }
}

struct Parsed: Equatable {
    var text: String
    var marks: [Mark]
    var hasNext: Bool
}

enum Tags {
    private static let names = ["POINT", "CIRCLE", "BOX", "ARROW", "NEXT", "CLICK", "DOUBLECLICK", "RIGHTCLICK", "TYPE", "KEY", "SCROLL", "OPEN", "OPENURL", "WAIT", "DONE", "ASK", "BOARD", "NOTE"]
    private static let regex = try! NSRegularExpression(pattern: #"\[(POINT|CIRCLE|BOX|ARROW|NOTE|NEXT)(?::([^\]]*))?\]"#)

    /// Pulls tags out of (possibly still streaming) text. A half-written tag at the end is hidden.
    static func parse(_ input: String) -> Parsed {
        let raw = Board.strip(input) // the board's drawing lines never show as text
        var marks: [Mark] = []
        var hasNext = false
        let ns = raw as NSString
        for m in regex.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
            let kind = ns.substring(with: m.range(at: 1))
            let body = m.range(at: 2).location == NSNotFound ? "" : ns.substring(with: m.range(at: 2))
            if kind == "NEXT" { hasNext = true; continue }
            if let mark = mark(kind, body) { marks.append(mark) }
        }
        var text = regex.stringByReplacingMatches(in: raw, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        text = dropPartialTag(text)
        text = text.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" +([.,;:!?])"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Parsed(text: text, marks: marks, hasNext: hasNext)
    }

    private static func dropPartialTag(_ s: String) -> String {
        guard let open = s.lastIndex(of: "["), !s[open...].contains("]") else { return s }
        let tail = s[s.index(after: open)...]
        let word = String(tail.prefix(while: { $0.isLetter }))
        // still typing the tag name, or the name is complete and the body is streaming
        let looksLikeTag = word.count == tail.count ? names.contains { $0.hasPrefix(word) } : names.contains(word)
        return looksLikeTag ? String(s[..<open]) : s
    }

    private static func mark(_ kind: String, _ body: String) -> Mark? {
        var parts = body.split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard !parts.isEmpty else { return nil }
        var screen = 1
        if let last = parts.last, last.lowercased().hasPrefix("screen"), parts.count > 1 {
            screen = Int(last.dropFirst(6)) ?? 1
            parts.removeLast()
        }
        let nums = parts[0].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        let label = parts.dropFirst().joined(separator: ":")
        switch kind {
        case "POINT" where nums.count >= 2: return .point(x: nums[0], y: nums[1], label: label, screen: screen)
        case "CIRCLE" where nums.count >= 3: return .circle(x: nums[0], y: nums[1], r: nums[2], label: label, screen: screen)
        case "NOTE" where nums.count >= 2 && !label.isEmpty: return .note(x: nums[0], y: nums[1], text: label, screen: screen)
        case "BOX" where nums.count >= 4: return .box(x: nums[0], y: nums[1], w: nums[2], h: nums[3], label: label, screen: screen)
        case "ARROW" where nums.count >= 4: return .arrow(x1: nums[0], y1: nums[1], x2: nums[2], y2: nums[3], screen: screen)
        default: return nil
        }
    }

    /// Screenshot pixel -> AppKit global point (y up).
    static func toGlobal(_ x: Double, _ y: Double, pixelSize: CGSize, frame: CGRect) -> CGPoint {
        let px = min(max(x, 0), pixelSize.width), py = min(max(y, 0), pixelSize.height)
        return CGPoint(x: frame.minX + px * frame.width / pixelSize.width,
                       y: frame.maxY - py * frame.height / pixelSize.height)
    }

    /// AppKit global point -> screenshot pixel.
    static func toImage(_ p: CGPoint, pixelSize: CGSize, frame: CGRect) -> CGPoint {
        CGPoint(x: ((p.x - frame.minX) * pixelSize.width / frame.width).rounded(),
                y: ((frame.maxY - p.y) * pixelSize.height / frame.height).rounded())
    }
}
