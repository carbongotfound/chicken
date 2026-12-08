import AppKit
import Combine
import SwiftUI

enum Levels {
    static let overlay = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    static let cover = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)   // just over the menu bar items
    static let bubbleLow = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2) // bubble while a picker menu is open: still over the cover
    // above other notch apps' full-screen layers (HeyClicky's sit at 1000), or they swallow clicks at the notch
    static let bubble = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
    static let buddy = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 3)
}

final class BuddyModel: ObservableObject {
    enum Mood { case idle, looking, talking, happy }
    @Published var mood: Mood = .idle
    @Published var tipAngle: Double = -2.36
    @Published var look: CGSize = .zero
    @Published var label: String?
    @Published var blink = false
    @Published var squash: CGFloat = 1
    @Published var flipped = false
    @Published var shown = true
    @Published var below = false     // near the top of the screen the bubble hangs under the chick instead
    @Published var speech: String?   // a speech bubble above the chick: what you said, then its answer
}

/// The buddy lives in its own small click-through window that moves with the cursor.
final class BuddyController {
    static let windowSize = CGSize(width: 380, height: 260)
    static let rowHeight: CGFloat = 80                      // the chick's row sits at the bottom of the window
    static let body: CGFloat = 40
    static let inset: CGFloat = 16 + body / 2   // chick centre from the window's near edge
    static let followOffset = CGPoint(x: 34, y: -40) // well clear of the pointer, never on top of it

    let model = BuddyModel()
    private let panel: NSPanel
    private var timer: Timer?
    private var pos = NSEvent.mouseLocation
    private var vel = CGPoint.zero
    private var lastMouse = NSEvent.mouseLocation
    private var stillSince = Date()
    private var mode = Mode.follow
    private var fullscreen = false
    private var bag = Set<AnyCancellable>()
    private var lastTick = CACurrentMediaTime()
    private var speechToken = 0
    /// true while the bubble is open, so the buddy shows up even if it's turned off in settings
    var engaged = false { didSet { refreshShown() } }
    /// The open bubble's frame: the chick ducks out of sight while the pointer is over it, so it never covers the text.
    var avoid: CGRect? { didSet { refreshShown() } }

    private enum Mode {
        case follow
        case flying(from: CGPoint, to: CGPoint, control: CGPoint, start: CFTimeInterval, duration: Double, target: CGPoint, label: String)
        case parked(at: CGPoint, target: CGPoint)
    }

    var isParked: Bool { if case .follow = mode { return false } else { return true } }

    init() {
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.windowSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = Levels.buddy
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: BuddyView(model: model))
        host.sizingOptions = []
        panel.contentView = host
        pos = Self.add(NSEvent.mouseLocation, Self.followOffset)
        place()
        panel.orderFrontRegardless()

        timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer!, forMode: .common)
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.checkFullscreen() }
        scheduleBlink()
        Settings.shared.$buddyEnabled.sink { [weak self] _ in DispatchQueue.main.async { self?.refreshShown() } }.store(in: &bag)
    }

    // MARK: actions

    @discardableResult
    func point(at target: CGPoint, label: String) -> Double {
        // sit just below-right of the target so the beak touches it, like a second cursor
        let dest = CGPoint(x: target.x + 9, y: target.y - 9)
        let dist = hypot(dest.x - pos.x, dest.y - pos.y)
        let mid = CGPoint(x: (pos.x + dest.x) / 2, y: (pos.y + dest.y) / 2)
        let control = CGPoint(x: mid.x, y: mid.y + min(160, dist * 0.28)) // arc upward
        let duration = min(0.95, max(0.45, 0.35 + Double(dist) / 2400))
        withAnimation(Theme.quick) { model.label = nil }
        mode = .flying(from: pos, to: dest, control: control, start: CACurrentMediaTime(), duration: duration, target: target, label: label)
        return duration
    }

    func home() {
        guard isParked else { return }
        vel = .zero
        mode = .follow
        withAnimation(Theme.quick) { model.label = nil }
    }

    func setMood(_ mood: BuddyModel.Mood) {
        guard model.mood != mood else { return }
        model.mood = mood
        switch mood {
        case .looking:
            withAnimation(Theme.spring) { model.look = CGSize(width: 1.2, height: -1.2) }
            if !isParked { withAnimation(Theme.quick) { model.label = "Looking" } }
        case .happy:
            withAnimation(.easeOut(duration: 0.1)) { model.squash = 0.8 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) { self.model.squash = 1 } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { if self.model.mood == .happy { self.setMood(.idle) } }
            fallthrough
        default:
            withAnimation(Theme.spring) { model.look = .zero }
            if !isParked, model.label == "Looking" { withAnimation(Theme.quick) { model.label = nil } }
        }
    }

    func say(_ text: String?, for seconds: Double? = nil) {
        withAnimation(Theme.quick) { model.label = text }
        if let seconds, let text {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { if self.model.label == text { withAnimation(Theme.quick) { self.model.label = nil } } }
        }
    }

    /// Speech bubble near the cursor. `hold` keeps it up (live transcript, streaming answer); otherwise it reads, then fades.
    func speak(_ text: String?, hold: Bool = false) {
        speechToken += 1
        let token = speechToken
        let t = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (t?.isEmpty ?? true) ? nil : t
        if (model.speech == nil) != (value == nil) { withAnimation(Theme.spring) { model.speech = value } } else { model.speech = value }
        guard let value, !hold else { return }
        let seconds = min(16, 3.5 + Double(value.count) * 0.055)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.speechToken == token else { return }
            withAnimation(.easeOut(duration: 0.25)) { self.model.speech = nil }
        }
    }

    // MARK: motion

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(1.0 / 30, now - lastTick)
        lastTick = now
        let mouse = NSEvent.mouseLocation
        if mouse != lastMouse { lastMouse = mouse; stillSince = Date() }

        switch mode {
        case .follow:
            let target = Self.add(mouse, Self.followOffset)
            // slightly underdamped spring: a little lag, a tiny settle, never bouncy
            let k: CGFloat = 190, c: CGFloat = 2 * sqrt(190) * 0.82
            vel.x += (k * (target.x - pos.x) - c * vel.x) * dt
            vel.y += (k * (target.y - pos.y) - c * vel.y) * dt
            pos.x += vel.x * dt
            pos.y += vel.y * dt
            setTip(toward: mouse)
        case let .flying(from, to, control, start, duration, target, label):
            let t = min(1, (now - start) / duration)
            let e = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
            let p = Self.bezier(from, control, to, CGFloat(e))
            if t < 0.98 { setTip(toward: CGPoint(x: p.x + (p.x - pos.x) * 4, y: p.y + (p.y - pos.y) * 4)) }
            pos = p
            if t >= 1 {
                mode = .parked(at: to, target: target)
                setTip(toward: target)
                if !label.isEmpty { say(label); Sound.point.play() }
            }
        case let .parked(at, target):
            pos = at
            setTip(toward: target)
        }
        place()
    }

    private func place() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -2, dy: -2).contains(pos) }) ?? NSScreen.main else { return }
        let flip = pos.x + Self.windowSize.width - Self.inset > screen.frame.maxX
        if flip != model.flipped { model.flipped = flip }
        var bob: CGFloat = 0
        if case .follow = mode, Date().timeIntervalSince(stillSince) > 2 { bob = sin(CACurrentMediaTime() * 2.1) * 1.2 }
        let x = flip ? pos.x - Self.windowSize.width + Self.inset : pos.x - Self.inset
        let below = pos.y + Self.windowSize.height - Self.rowHeight / 2 > screen.frame.maxY
        if below != model.below { model.below = below }
        let y = below ? pos.y - Self.windowSize.height + Self.rowHeight / 2 : pos.y - Self.rowHeight / 2
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: (y + bob).rounded()))
    }

    private func setTip(toward p: CGPoint) {
        let dx = p.x - pos.x, dy = -(p.y - pos.y) // view coordinates are y-down
        guard hypot(dx, dy) > 2 else { return }
        let a = atan2(dy, dx)
        if abs(a - model.tipAngle) > 0.01 { model.tipAngle = Self.nearestAngle(a, to: model.tipAngle) }
        if model.mood != .looking {
            let look = CGSize(width: (cos(a) * 1.4 * 4).rounded() / 4, height: (sin(a) * 1.2 * 4).rounded() / 4)
            if look != model.look { model.look = look }
        }
    }

    private func scheduleBlink() {
        DispatchQueue.main.asyncAfter(deadline: .now() + .random(in: 2.4...5.8)) { [weak self] in
            guard let self else { return }
            withAnimation(.easeInOut(duration: 0.07)) { self.model.blink = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { withAnimation(.easeInOut(duration: 0.09)) { self.model.blink = false } }
            self.scheduleBlink()
        }
    }

    // MARK: visibility

    private func refreshShown() {
        let overBubble = avoid.map { $0.insetBy(dx: -6, dy: -6).contains(NSEvent.mouseLocation) } ?? false
        let want = (Settings.shared.buddyEnabled || engaged) && !fullscreen && !overBubble
        if want != model.shown { withAnimation(Theme.spring) { model.shown = want } }
    }

    /// Get out of the way of fullscreen video and games.
    private func checkFullscreen() {
        var fs = false
        if let app = NSWorkspace.shared.frontmostApplication,
           let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            let sizes = NSScreen.screens.map(\.frame.size)
            for w in list where (w[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier && (w[kCGWindowLayer as String] as? Int) == 0 {
                if let b = w[kCGWindowBounds as String] as? [String: CGFloat], let width = b["Width"], let height = b["Height"],
                   sizes.contains(where: { abs($0.width - width) < 1 && abs($0.height - height) < 1 }) { fs = true; break }
            }
        }
        if fs != fullscreen { fullscreen = fs; refreshShown() }
    }

    // MARK: math

    static func add(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }

    static func bezier(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
    }

    /// Same direction as `a`, picked so the tip turns the short way from `current`.
    static func nearestAngle(_ a: Double, to current: Double) -> Double {
        var x = a
        while x - current > .pi { x -= 2 * .pi }
        while current - x > .pi { x += 2 * .pi }
        return x
    }
}

struct BuddyView: View {
    @ObservedObject var model: BuddyModel
    @ObservedObject var settings = Settings.shared
    var scale: CGFloat = 1

    var body: some View {
        VStack(alignment: model.flipped ? .trailing : .leading, spacing: 0) {
            if model.below { row; speechView; Spacer(minLength: 0) } else { Spacer(minLength: 0); speechView; row }
        }
        .padding(.horizontal, 16)
        .frame(width: BuddyController.windowSize.width, height: BuddyController.windowSize.height)
    }

    private var row: some View {
        HStack(spacing: 6) {
            if model.flipped { labelView; buddy } else { buddy; labelView }
        }
        .frame(maxWidth: .infinity, alignment: model.flipped ? .trailing : .leading)
        .frame(height: BuddyController.rowHeight)
    }

    @ViewBuilder private var speechView: some View {
        if let speech = model.speech, model.shown {
            let anchor: UnitPoint = model.below ? (model.flipped ? .topTrailing : .topLeading) : (model.flipped ? .bottomTrailing : .bottomLeading)
            SpeechBubble(text: speech, flipped: model.flipped, below: model.below)
                .padding(.leading, model.flipped ? 0 : 24)
                .padding(.trailing, model.flipped ? 24 : 0)
                .frame(maxWidth: .infinity, alignment: model.flipped ? .trailing : .leading)
                .offset(y: model.below ? -20 : 20)   // tail right at the chick's head
                .zIndex(1)
                .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: anchor)))
        }
    }

    @ViewBuilder private var labelView: some View {
        if let label = model.label {
            Text(label)
                .font(Theme.ui(12.5, .medium))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Glass(cornerRadius: 13))
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: model.flipped ? .trailing : .leading)))
                .id(label)
        }
    }

    private var buddy: some View {
        BuddyFigure(model: model, color: settings.buddyColor)
            .frame(width: BuddyController.body, height: BuddyController.body)
            .scaleEffect(model.shown ? 1 : 0.4)
            .opacity(model.shown ? 1 : 0)
    }
}

/// The chick, drawn at any size (the setup window shows it big). Designed on a 40pt grid.
/// The beak turns toward whatever the chick points at or looks at.
struct BuddyFigure: View {
    @ObservedObject var model: BuddyModel
    let color: BuddyColor

    var body: some View {
        let busy = model.mood == .talking || model.mood == .happy
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !busy)) { tl in
            GeometryReader { g in
                let s = g.size.width / 40
                let t = tl.date.timeIntervalSinceReferenceDate
                let flap = busy ? 26 + 14 * sin(t * 16) : 14.0
                ZStack {
                    // legs with three toes
                    ForEach([-1.0, 1.0], id: \.self) { side in
                        ChickFoot().stroke(Color(hex: 0xE8892A), style: StrokeStyle(lineWidth: 1.4 * s, lineCap: .round, lineJoin: .round))
                            .frame(width: 5.4 * s, height: 5 * s)
                            .offset(x: side * 4.8 * s, y: 15.2 * s)
                    }
                    // tail feathers peeking out behind, up and to the side
                    ChickTail().fill(color.color)
                        .overlay(ChickTail().fill(Color.black.opacity(0.1)))
                        .overlay(ChickTail().stroke(Color.black.opacity(0.28), lineWidth: 1 * s))
                        .frame(width: 9 * s, height: 9 * s)
                        .offset(x: 13.2 * s, y: -3.5 * s)
                    // the comb: three rounded lobes, the middle one tallest
                    ChickComb().fill(Color(hex: 0xEE4B36))
                        .overlay(ChickComb().stroke(Color(hex: 0xB8301F), lineWidth: 0.9 * s))
                        .frame(width: 12 * s, height: 7.5 * s)
                        .offset(y: -14.4 * s)
                    // wings, tucked behind the body edge
                    ForEach([-1.0, 1.0], id: \.self) { side in
                        Ellipse().fill(color.color)
                            .overlay(Ellipse().fill(Color.black.opacity(0.1)))
                            .overlay(Ellipse().stroke(Color.black.opacity(0.28), lineWidth: 1 * s))
                            .frame(width: 7 * s, height: 11 * s)
                            .rotationEffect(.degrees(side * flap), anchor: .top)
                            .offset(x: side * 12.6 * s, y: 3.4 * s)
                    }
                    // body with soft light from the top and shade at the bottom, all in the one colour
                    Ellipse().fill(color.color).frame(width: 28 * s, height: 27 * s).offset(y: 1 * s)
                    Ellipse().fill(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0), .black.opacity(0.12)],
                                                  startPoint: .top, endPoint: .bottom))
                        .frame(width: 28 * s, height: 27 * s).offset(y: 1 * s)
                    Ellipse().stroke(Color.black.opacity(0.3), lineWidth: 1.1 * s)
                        .frame(width: 28 * s, height: 27 * s).offset(y: 1 * s)
                    Ellipse().fill(.white.opacity(0.65))
                        .frame(width: 6.5 * s, height: 3.4 * s)
                        .rotationEffect(.degrees(-28))
                        .offset(x: -6.8 * s, y: -7.6 * s)
                        .blur(radius: 0.6 * s)
                    Face(model: model, cheek: color == .peach ? .white : Color(hex: 0xFF8C94), s: s)
                }
                .frame(width: g.size.width, height: g.size.height)
                .shadow(color: .black.opacity(0.28), radius: 3 * s, y: 2 * s)
                .scaleEffect(x: 1 / model.squash, y: model.squash, anchor: .bottom)
            }
        }
    }
}

private struct Face: View {
    @ObservedObject var model: BuddyModel
    let cheek: Color
    let s: CGFloat

    var body: some View {
        let happy = model.mood == .happy
        let open = happy || model.mood == .talking
        let dir = CGPoint(x: cos(model.tipAngle), y: sin(model.tipAngle))
        let lx = model.look.width * s, ly = model.look.height * s
        ZStack {
            ForEach([-1.0, 1.0], id: \.self) { side in
                Group {
                    if happy {
                        HappyEye().stroke(Theme.ink, style: StrokeStyle(lineWidth: 1.7 * s, lineCap: .round))
                            .frame(width: 5 * s, height: 3 * s)
                    } else {
                        ZStack(alignment: .topTrailing) {
                            Ellipse().fill(Theme.ink)
                            Circle().fill(.white).frame(width: 1.7 * s, height: 1.7 * s).offset(x: -0.6 * s, y: 0.8 * s)
                        }
                        .frame(width: 4.4 * s, height: (model.blink ? 0.7 : 5.6) * s)
                    }
                }
                .offset(x: side * 5 * s + lx, y: -2.6 * s + ly)
                Ellipse().fill(cheek.opacity(0.5))
                    .frame(width: 4.6 * s, height: 2.8 * s)
                    .offset(x: side * 8.6 * s + lx * 0.5, y: 2.8 * s + ly * 0.5)
            }
            // a little red wattle tucked under the beak (drawn first so the beak overlaps it)
            Ellipse().fill(Color(hex: 0xEE4B36))
                .frame(width: 2.2 * s, height: 2.9 * s)
                .offset(x: dir.x * 2.2 * s + lx * 0.6, y: 3.6 * s + dir.y * 2.2 * s + ly * 0.6)
            // the beak sits a little toward where the chick is looking and points that way
            Beak(open: open)
                .frame(width: 13 * s, height: 6 * s)
                .rotationEffect(.radians(model.tipAngle))
                .offset(x: dir.x * 2.6 * s + lx * 0.6, y: 1.4 * s + dir.y * 2.6 * s + ly * 0.6)
        }
    }
}

/// Two halves of a rounded beak, drawn in the right half of the frame so it rotates around its base.
private struct Beak: View {
    var open: Bool
    var body: some View {
        GeometryReader { g in
            let w = g.size.width / 2, h = g.size.height
            ZStack {
                BeakHalf(upper: true).fill(Color(hex: 0xF7A23A))
                    .rotationEffect(.degrees(open ? -14 : 0), anchor: UnitPoint(x: 0.5, y: 0.5))
                BeakHalf(upper: false).fill(Color(hex: 0xE58A24))
                    .rotationEffect(.degrees(open ? 16 : 0), anchor: UnitPoint(x: 0.5, y: 0.5))
            }
            .frame(width: w * 2, height: h)
            .animation(.spring(response: 0.2, dampingFraction: 0.6), value: open)
        }
    }
}

private struct BeakHalf: Shape {
    var upper: Bool
    func path(in r: CGRect) -> Path {
        let x0 = r.midX - r.width * 0.06, len = r.width * 0.42, half = r.height / 2
        var p = Path()
        p.move(to: CGPoint(x: x0, y: r.midY + (upper ? -half : half)))
        p.addQuadCurve(to: CGPoint(x: x0 + len, y: r.midY), control: CGPoint(x: x0 + len * 0.55, y: r.midY + (upper ? -half * 0.7 : half * 0.7)))
        p.addLine(to: CGPoint(x: x0, y: r.midY))
        p.closeSubpath()
        return p
    }
}

private struct ChickComb: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height
        var p = Path()
        p.move(to: CGPoint(x: r.minX + w * 0.08, y: r.maxY))
        p.addCurve(to: CGPoint(x: r.minX + w * 0.34, y: r.minY + h * 0.38), control1: CGPoint(x: r.minX - w * 0.06, y: r.minY + h * 0.45), control2: CGPoint(x: r.minX + w * 0.16, y: r.minY + h * 0.18))
        p.addCurve(to: CGPoint(x: r.minX + w * 0.66, y: r.minY + h * 0.36), control1: CGPoint(x: r.minX + w * 0.36, y: r.minY - h * 0.12), control2: CGPoint(x: r.minX + w * 0.64, y: r.minY - h * 0.12))
        p.addCurve(to: CGPoint(x: r.minX + w * 0.92, y: r.maxY), control1: CGPoint(x: r.minX + w * 0.86, y: r.minY + h * 0.16), control2: CGPoint(x: r.minX + w * 1.06, y: r.minY + h * 0.48))
        p.closeSubpath()
        return p
    }
}

private struct ChickTail: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let base = CGPoint(x: r.minX + r.width * 0.15, y: r.maxY)
        for (dx, dy) in [(0.55, 0.05), (0.85, 0.3), (0.95, 0.65)] {
            let tip = CGPoint(x: r.minX + r.width * dx, y: r.minY + r.height * dy)
            p.move(to: base)
            p.addQuadCurve(to: tip, control: CGPoint(x: base.x - r.width * 0.05, y: tip.y + r.height * 0.1))
            p.addQuadCurve(to: base, control: CGPoint(x: tip.x - r.width * 0.05, y: base.y - r.height * 0.05))
        }
        return p
    }
}

private struct ChickFoot: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let ankle = CGPoint(x: r.midX, y: r.minY), heel = CGPoint(x: r.midX, y: r.maxY - r.height * 0.2)
        p.move(to: ankle)
        p.addLine(to: heel)
        for dx in [-0.45, 0.0, 0.45] {
            p.move(to: heel)
            p.addLine(to: CGPoint(x: r.midX + r.width * dx, y: r.maxY))
        }
        return p
    }
}

private struct HappyEye: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.midX, y: r.minY - r.height * 0.9))
        return p
    }
}

/// A comic-style speech bubble with a little tail toward the chick.
struct SpeechBubble: View {
    let text: String
    let flipped: Bool
    var below = false

    var body: some View {
        Text(AnswerText.markdown(text))
            .font(.system(size: 13.5, weight: .medium, design: .rounded))
            .foregroundStyle(Theme.text)
            .lineSpacing(2)
            .lineLimit(8)
            .truncationMode(.head)        // a long live transcript keeps its newest words
            .multilineTextAlignment(.leading)
            .frame(maxWidth: 280, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .background(Glass(cornerRadius: 16))
            .overlay(alignment: below ? (flipped ? .topTrailing : .topLeading) : (flipped ? .bottomTrailing : .bottomLeading)) {
                Tail().fill(Color(hex: 0x2A2A2C).opacity(0.92))
                    .frame(width: 14, height: 9)
                    .scaleEffect(x: flipped ? -1 : 1, y: below ? -1 : 1)
                    .offset(x: flipped ? -14 : 14, y: below ? -8 : 8)
            }
            .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
            .padding(.vertical, 4)
    }

    private struct Tail: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.minX + 2, y: r.maxY), control: CGPoint(x: r.minX + r.width * 0.45, y: r.minY + r.height * 0.4))
            p.closeSubpath()
            return p
        }
    }
}
