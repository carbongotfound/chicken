import AppKit
import SwiftUI
import WebKit

/// Chicken's whiteboard. The model draws an SVG inside [BOARD]...[/BOARD] in the same reply and it's shown in a
/// paper-like window, each object popping in. (The older compact line format is still understood.)
struct Board: Equatable {
    enum Item: Equatable {
        case text(x: Double, y: Double, size: Double, String)
        case box(x: Double, y: Double, w: Double, h: Double, String)
        case circle(x: Double, y: Double, r: Double)
        case arrow(x1: Double, y1: Double, x2: Double, y2: Double)
        case line(x1: Double, y1: Double, x2: Double, y2: Double)
    }
    var title: String
    var items: [Item]
    var svg: String? = nil

    static let size = CGSize(width: 800, height: 500)
    private static let block = try! NSRegularExpression(pattern: #"\[BOARD(?::([^\]]*))?\]([\s\S]*?)\[/BOARD\]"#)

    static func parse(_ raw: String) -> Board? {
        let ns = raw as NSString
        guard let m = block.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let title = m.range(at: 1).location == NSNotFound ? "Board" : ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        let body = ns.substring(with: m.range(at: 2))
        let name = title.isEmpty ? "Board" : title
        if let a = body.range(of: "<svg"), let b = body.range(of: "</svg>", options: .backwards), a.lowerBound < b.lowerBound {
            return Board(title: name, items: [], svg: sanitize(String(body[a.lowerBound..<b.upperBound])))
        }
        let items = body.split(separator: "\n").compactMap { item(String($0)) }
        return items.isEmpty ? nil : Board(title: name, items: Array(items.prefix(30)))
    }

    /// Model-written SVG is shown with scripts off and no network, but strip anything active anyway.
    static func sanitize(_ svg: String) -> String {
        var s = svg
        let rules: [(String, String)] = [(#"<script[\s\S]*?(</script>|$)"#, ""), (#"<foreignObject[\s\S]*?(</foreignObject>|$)"#, ""),
                                         (#"\son[a-zA-Z]+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#, ""),
                                         (##"\s(xlink:)?href\s*=\s*("[^"#][^"]*"|'[^'#][^']*')"##, "")]
        for (pattern, with) in rules {
            s = s.replacingOccurrences(of: pattern, with: with, options: [.regularExpression, .caseInsensitive])
        }
        if let open = s.range(of: #"<svg[^>]*>"#, options: .regularExpression), !s[open].contains("viewBox") {
            s.replaceSubrange(open, with: s[open].replacingOccurrences(of: "<svg", with: #"<svg viewBox="0 0 800 500""#))
        }
        return s
    }

    /// The page the board window shows: dotted paper, handwritten type, a touch of hand-drawn wobble, pop-in animation.
    static func page(_ svg: String) -> String {
        let delays = (1...80).map { "svg > :nth-child(\($0)){animation-delay:\(String(format: "%.2f", Double($0 - 1) * 0.45))s}" }.joined()
        let rough = #"<defs><filter id="chicken-rough" x="-5%" y="-5%" width="110%" height="110%"><feTurbulence type="fractalNoise" baseFrequency="0.035" numOctaves="2" seed="7"/><feDisplacementMap in="SourceGraphic" scale="1.8"/></filter></defs>"#
        var art = svg
        if let open = art.range(of: #"<svg[^>]*>"#, options: .regularExpression) { art.insert(contentsOf: rough, at: open.upperBound) }
        // every outline gets a unit length so CSS can draw it in like a pen, then fill it
        art = art.replacingOccurrences(of: #"<(path|circle|ellipse|rect|line|polyline|polygon)\b(?![^>]*pathLength)"#,
                                       with: #"<$1 pathLength="1""#, options: .regularExpression)
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
        <style>
        html,body{margin:0;height:100%;overflow:hidden;background:#FBF7EF}
        body{background-image:radial-gradient(#E0D3BE 1.4px,transparent 1.6px);background-size:26px 26px;background-position:13px 13px}
        svg{position:absolute;left:18px;top:14px;width:calc(100% - 36px);height:calc(100% - 28px);overflow:visible}
        svg text{font-family:"Chalkboard SE","Marker Felt","Comic Sans MS",sans-serif;font-weight:700}
        svg .h{font-size:36px}
        svg > :not(defs):not(style):not(title){filter:url(#chicken-rough)}
        svg * {animation-delay:inherit}
        svg :is(path,circle,ellipse,rect,line,polyline,polygon){stroke-dasharray:1;stroke-dashoffset:1;fill-opacity:0;
          animation:draw 1.3s ease-in-out both;animation-delay:inherit}
        svg text{opacity:0;animation:fade .5s ease-out both;animation-delay:inherit}
        @keyframes draw{0%{stroke-dashoffset:1;fill-opacity:0}62%{stroke-dashoffset:0;fill-opacity:0}100%{stroke-dashoffset:0;fill-opacity:1}}
        @keyframes fade{from{opacity:0;transform:translateY(4px)}to{opacity:1;transform:none}}
        \(delays)
        </style></head><body>\(art)</body></html>
        """
    }

    /// The bubble never shows the drawing instructions, finished or still streaming.
    static func strip(_ raw: String) -> String {
        var s = block.stringByReplacingMatches(in: raw, range: NSRange(location: 0, length: (raw as NSString).length), withTemplate: "")
        if let open = s.range(of: "[BOARD") { s = String(s[..<open.lowerBound]) }
        return s
    }

    /// Old-style line boards (an older conversation can still produce them) drawn as cartoon SVG on the same paper.
    static func svg(from items: [Item]) -> String {
        let fills = ["#F6CB6A", "#F4A7A3", "#A8D5BA", "#A9C7EE", "#D7BDF0"], ink = "#3B2A22"
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }
        var out = ##"<svg viewBox="0 0 800 500"><defs><marker id="tip" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto"><path d="M0,0 L10,5 L0,10 z" fill="#3B2A22"/></marker></defs>"##
        for (i, item) in items.enumerated() {
            let fill = fills[i % fills.count]
            switch item {
            case let .text(x, y, size, s):
                out += #"<g><text x="\#(x)" y="\#(y + size * 0.8)" font-size="\#(size)" fill="\#(ink)">\#(esc(s))</text></g>"#
            case let .box(x, y, w, h, s):
                out += #"<g><rect x="\#(x)" y="\#(y)" width="\#(w)" height="\#(h)" rx="16" fill="\#(fill)" stroke="\#(ink)" stroke-width="3"/>"#
                    + #"<text x="\#(x + w / 2)" y="\#(y + h / 2 + 7)" font-size="20" text-anchor="middle" fill="\#(ink)">\#(esc(s))</text></g>"#
            case let .circle(x, y, r):
                out += #"<g><circle cx="\#(x)" cy="\#(y)" r="\#(r)" fill="\#(fill)" stroke="\#(ink)" stroke-width="3"/></g>"#
            case let .arrow(x1, y1, x2, y2):
                out += #"<g><line x1="\#(x1)" y1="\#(y1)" x2="\#(x2)" y2="\#(y2)" stroke="\#(ink)" stroke-width="3" stroke-linecap="round" marker-end="url(#tip)"/></g>"#
            case let .line(x1, y1, x2, y2):
                out += #"<g><line x1="\#(x1)" y1="\#(y1)" x2="\#(x2)" y2="\#(y2)" stroke="\#(ink)" stroke-width="3" stroke-linecap="round"/></g>"#
            }
        }
        return out + "</svg>"
    }

    private static func item(_ line: String) -> Item? {
        let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let kind = parts.first?.lowercased() else { return nil }
        let rest = Array(parts.dropFirst())
        func nums(_ n: Int) -> [Double]? {
            let v = rest.prefix(n).compactMap(Double.init)
            return v.count == n ? v : nil
        }
        func label(after n: Int) -> String { rest.dropFirst(n).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) }
        switch kind {
        case "text": guard let v = nums(3) else { return nil }; return .text(x: v[0], y: v[1], size: min(64, max(10, v[2])), label(after: 3))
        case "box": guard let v = nums(4) else { return nil }; return .box(x: v[0], y: v[1], w: v[2], h: v[3], label(after: 4))
        case "circle": guard let v = nums(3) else { return nil }; return .circle(x: v[0], y: v[1], r: v[2])
        case "arrow": guard let v = nums(4) else { return nil }; return .arrow(x1: v[0], y1: v[1], x2: v[2], y2: v[3])
        case "line": guard let v = nums(4) else { return nil }; return .line(x1: v[0], y1: v[1], x2: v[2], y2: v[3])
        default: return nil
        }
    }
}

final class BoardModel: ObservableObject {
    @Published var board: Board?
    @Published var started = Date()
}

/// The board lives in a real Chicken window that opens next to whatever you're doing.
final class BoardController: NSObject, NSWindowDelegate {
    static let shared = BoardController()
    private let model = BoardModel()
    private var panel: NSPanel?
    private var host: NSView?
    private var web: WKWebView?

    func show(_ board: Board) {
        let p = panel ?? make()
        model.board = board
        model.started = Date()
        p.title = board.title
        // every board uses the paper page; old line boards are converted first
        if let svg = board.svg ?? Optional(Board.svg(from: board.items)) {
            let w = web ?? makeWeb()
            p.appearance = NSAppearance(named: .aqua)
            p.backgroundColor = NSColor(red: 0.984, green: 0.969, blue: 0.937, alpha: 1)  // warm cream paper
            p.contentView = w
            w.loadHTMLString(Board.page(svg), baseURL: nil)
        } else {
            p.appearance = NSAppearance(named: .darkAqua)
            p.backgroundColor = .clear
            p.contentView = host
        }
        if !p.isVisible {
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            if let vf = screen?.visibleFrame { p.setFrameOrigin(CGPoint(x: vf.midX - p.frame.width / 2, y: vf.midY - p.frame.height / 2)) }
            p.alphaValue = 0
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                p.animator().alphaValue = 1
            }
        }
        Sound.open.play()
    }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Board.size.width + 40, height: Board.size.height + 76),
                        styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        p.styleMask.insert(.resizable)
        p.contentMinSize = NSSize(width: 480, height: 320)
        p.isFloatingPanel = true
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.appearance = NSAppearance(named: .darkAqua)
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.delegate = self
        let host = NSHostingView(rootView: BoardView(model: model))
        host.sizingOptions = []
        self.host = host
        p.contentView = host
        panel = p
        return p
    }

    private func makeWeb() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let w = WKWebView(frame: .zero, configuration: config)
        w.setValue(false, forKey: "drawsBackground")
        web = w
        return w
    }
}

struct BoardView: View {
    @ObservedObject var model: BoardModel
    static let stagger = 0.2, draw = 0.45

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.board?.title ?? "")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.text)
                .padding(.leading, 72) // clear of the window buttons
                .frame(height: 22)
            let items = model.board?.items ?? []
            let total = Double(items.count) * Self.stagger + Self.draw + 0.3
            TimelineView(.animation(paused: Date().timeIntervalSince(model.started) > total)) { tl in
                let t = tl.date.timeIntervalSince(model.started)
                ZStack(alignment: .topLeading) {
                    DotGrid().fill(Color.white.opacity(0.07))
                    ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                        BoardItemView(item: item, progress: min(1, max(0, (t - Double(i) * Self.stagger) / Self.draw)))
                    }
                }
                .frame(width: Board.size.width, height: Board.size.height, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.25)))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 20)
        .frame(width: Board.size.width + 40, height: Board.size.height + 76, alignment: .topLeading)
        .background(Glass(cornerRadius: 0, tint: NSColor(white: 0.05, alpha: 0.55)).ignoresSafeArea())
    }
}

private struct BoardItemView: View {
    let item: Board.Item
    let progress: Double

    var body: some View {
        let ease = 1 - pow(1 - progress, 3)
        switch item {
        case let .text(x, y, size, words):
            Text(String(words.prefix(Int((Double(words.count) * ease).rounded(.up)))))
                .font(.system(size: size, weight: .medium, design: .rounded))
                .foregroundStyle(Theme.text)
                .fixedSize()
                .offset(x: x, y: y - size * 0.6)
        case let .box(x, y, w, h, label):
            ZStack {
                Hand.box(w, h).trim(from: 0, to: ease).stroke(Theme.marker, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                if !label.isEmpty {
                    Text(label).font(.system(size: 16, weight: .medium, design: .rounded)).foregroundStyle(Theme.text)
                        .multilineTextAlignment(.center).padding(8).opacity(ease)
                }
            }
            .frame(width: w, height: h)
            .offset(x: x, y: y)
        case let .circle(x, y, r):
            Hand.circle(r).trim(from: 0, to: ease).stroke(Theme.marker, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: r * 2.4, height: r * 2.4)
                .offset(x: x - r * 1.2, y: y - r * 1.2)
        case let .arrow(x1, y1, x2, y2):
            Hand.arrow(CGPoint(x: x1, y: y1), CGPoint(x: x2, y: y2)).trim(from: 0, to: ease)
                .stroke(Theme.text2, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        case let .line(x1, y1, x2, y2):
            Hand.line(CGPoint(x: x1, y: y1), CGPoint(x: x2, y: y2)).trim(from: 0, to: ease)
                .stroke(Theme.text2, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
    }
}

/// Marker-ish shapes: a touch of wobble so the board feels drawn, not rendered.
private enum Hand {
    struct P: Shape {
        let build: (CGRect) -> Path
        func path(in r: CGRect) -> Path { build(r) }
    }

    static func box(_ w: Double, _ h: Double) -> P {
        P { _ in
            var p = Path()
            let pts = [CGPoint(x: 2, y: 1), CGPoint(x: w - 1, y: 3), CGPoint(x: w - 2, y: h - 1), CGPoint(x: 1, y: h - 3), CGPoint(x: 3, y: 2)]
            p.move(to: pts[0])
            for i in 1..<pts.count {
                let a = pts[i - 1], b = pts[i]
                p.addQuadCurve(to: b, control: CGPoint(x: (a.x + b.x) / 2 + 1.5, y: (a.y + b.y) / 2 - 1.5))
            }
            return p
        }
    }

    static func circle(_ r: Double) -> P {
        P { rect in
            var p = Path()
            let c = CGPoint(x: rect.midX, y: rect.midY)
            for i in 0...72 {
                let a = -2.0 + (2 * .pi + 0.4) * Double(i) / 72
                let k = 1 + 0.04 * sin(a * 3)
                let pt = CGPoint(x: c.x + cos(a) * r * 1.05 * k, y: c.y + sin(a) * r * 0.95 * k)
                i == 0 ? p.move(to: pt) : p.addLine(to: pt)
            }
            return p
        }
    }

    static func line(_ a: CGPoint, _ b: CGPoint) -> P {
        P { _ in
            var p = Path()
            p.move(to: a)
            p.addQuadCurve(to: b, control: CGPoint(x: (a.x + b.x) / 2 + 2, y: (a.y + b.y) / 2 - 3))
            return p
        }
    }

    static func arrow(_ a: CGPoint, _ b: CGPoint) -> P {
        P { _ in
            var p = Path()
            let ctrl = CGPoint(x: (a.x + b.x) / 2 + 2, y: (a.y + b.y) / 2 - 6)
            p.move(to: a)
            p.addQuadCurve(to: b, control: ctrl)
            let ang = atan2(b.y - ctrl.y, b.x - ctrl.x)
            for side in [-1.0, 1.0] {
                p.move(to: b)
                p.addLine(to: CGPoint(x: b.x - cos(ang + side * 0.45) * 13, y: b.y - sin(ang + side * 0.45) * 13))
            }
            return p
        }
    }
}

private struct DotGrid: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        stride(from: 20.0, to: r.width, by: 24).forEach { x in
            stride(from: 20.0, to: r.height, by: 24).forEach { y in p.addEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)) }
        }
        return p
    }
}
