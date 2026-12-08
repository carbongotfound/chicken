import AppKit
import SwiftUI

/// A mark in AppKit global coordinates (points, y up).
struct DrawnMark: Identifiable {
    enum Kind {
        case circle(center: CGPoint, r: CGFloat, label: String)
        case box(rect: CGRect, label: String)
        case arrow(from: CGPoint, to: CGPoint)
        case dot(at: CGPoint, label: String)
        case note(at: CGPoint, text: String)
    }
    let id = UUID()
    let kind: Kind
}

final class OverlayModel: ObservableObject {
    @Published var marks: [DrawnMark] = []
    @Published var strokes: [[CGPoint]] = []   // what the user drew, global coordinates
    @Published var trail: [CGPoint] = []       // live ink while the user talks
    @Published var drawing = false
}

/// One window per display for marker ink: Chicken's marks, the user's cursor circles, and the trail while they talk.
final class OverlayController {
    let model = OverlayModel()
    private var panels: [NSPanel] = []
    private var strokeExpiry: DispatchWorkItem?

    init() {
        rebuild()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.rebuild() }
    }

    var hasMarks: Bool { !model.marks.isEmpty || !model.trail.isEmpty }   // only what's visible; user strokes never are

    func add(_ kind: DrawnMark.Kind) {
        panels.forEach { $0.orderFrontRegardless() }
        withAnimation(Theme.quick) { model.marks.append(DrawnMark(kind: kind)) }
    }

    /// A circle the user drew with the cursor while talking. Invisible: it only goes into the screenshot.
    /// It's dropped on its own if they don't ask anything.
    func addStroke(_ points: [CGPoint], keepFor seconds: Double = 12) {
        model.strokes.append(Ink.smooth(points))
        strokeExpiry?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(.easeOut(duration: 0.4)) { self.model.strokes.removeAll() }
            self.hideIfEmpty()
        }
        strokeExpiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func setTrail(_ points: [CGPoint]) {
        if model.trail.isEmpty && !points.isEmpty { panels.forEach { $0.orderFrontRegardless() } }
        model.trail = points
        if points.isEmpty { hideIfEmpty() }
    }

    /// Draw mode: the windows take the mouse so the user can circle things. Their strokes stay until cleared.
    func setDrawing(_ on: Bool) {
        model.drawing = on
        panels.forEach {
            $0.ignoresMouseEvents = !on
            if on { $0.orderFrontRegardless() }
        }
        if on { NSCursor.crosshair.push() } else { NSCursor.pop() }
        if !on { hideIfEmpty() }
    }

    func clearMarks() {
        guard !model.marks.isEmpty else { return }
        withAnimation(.easeOut(duration: 0.2)) { model.marks.removeAll() }
        hideIfEmpty()
    }

    func clear() {
        guard hasMarks || !model.strokes.isEmpty else { return }
        strokeExpiry?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            model.marks.removeAll()
            model.strokes.removeAll()
            model.trail.removeAll()
        }
        hideIfEmpty()
    }

    // off screen while empty, so nothing (screen readers, automation, hit tests) ever sees an invisible window
    private func hideIfEmpty() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, !self.hasMarks, !self.model.drawing else { return }
            self.panels.forEach { $0.orderOut(nil) }
        }
    }

    private func rebuild() {
        panels.forEach { $0.orderOut(nil) }
        panels = NSScreen.screens.map { screen in
            let p = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = !model.drawing
            p.level = Levels.overlay
            p.appearance = NSAppearance(named: .darkAqua)
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            let host = NSHostingView(rootView: OverlayView(model: model, frame: screen.frame))
            host.sizingOptions = []
            p.contentView = host
            p.setFrame(screen.frame, display: false)
            if hasMarks || model.drawing { p.orderFrontRegardless() }
            return p
        }
    }
}

struct OverlayView: View {
    @ObservedObject var model: OverlayModel
    let frame: CGRect
    @State private var current: [CGPoint] = []

    private func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - frame.minX, y: frame.maxY - p.y) }
    private func global(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + frame.minX, y: frame.maxY - p.y) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // a whisper of tint so it's obvious draw mode is on; clear otherwise so clicks pass through
            (model.drawing ? Color.black.opacity(0.06) : Color.clear)
            ForEach(model.marks) { mark in
                MarkView(mark: mark, frame: frame).transition(.opacity)
            }
            // what the user drew stays off screen (Chicken sees it in the screenshot), except in draw mode
            if model.drawing {
                ForEach(Array(model.strokes.enumerated()), id: \.offset) { _, stroke in
                    InkStroke(points: stroke.map(local), animated: true)
                }
            }
            if !current.isEmpty { InkStroke(points: current, animated: false) }
            // the see-through trail while the user talks
            if model.trail.count > 1 { InkStroke(points: model.trail.map(local), animated: false, width: 4).opacity(0.4) }
        }
        .frame(width: frame.width, height: frame.height)
        .contentShape(Rectangle())
        .gesture(model.drawing ? DragGesture(minimumDistance: 0)
            .onChanged { current.append($0.location) }
            .onEnded { _ in
                if current.count > 2 { model.strokes.append(Ink.smooth(current.map(global))) }
                current = []
            } : nil)
    }
}

enum Ink {
    /// Evens out cursor jitter: drops near-duplicate points, then a light moving average.
    static func smooth(_ pts: [CGPoint]) -> [CGPoint] {
        var kept: [CGPoint] = []
        for p in pts where kept.last.map({ hypot($0.x - p.x, $0.y - p.y) >= 1.5 }) ?? true { kept.append(p) }
        guard kept.count > 4 else { return kept }
        return kept.indices.map { i in
            let lo = max(0, i - 2), hi = min(kept.count - 1, i + 2)
            let s = kept[lo...hi]
            return CGPoint(x: s.map(\.x).reduce(0, +) / CGFloat(s.count), y: s.map(\.y).reduce(0, +) / CGFloat(s.count))
        }
    }
}

/// Marker ink: a soft glow under a solid core with a little sheen, drawn in like a pen when it first appears.
struct InkStroke: View {
    let points: [CGPoint]
    var animated = true
    var width: CGFloat = 4.5
    @State private var progress: CGFloat = 0

    var body: some View {
        let path = Scribble(points: points)
        let end = animated ? progress : 1
        ZStack {
            path.trim(from: 0, to: end)
                .stroke(Theme.marker.opacity(0.35), style: StrokeStyle(lineWidth: width + 7, lineCap: .round, lineJoin: .round))
                .blur(radius: 4)
            path.trim(from: 0, to: end)
                .stroke(Theme.marker, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            path.trim(from: 0, to: end)
                .stroke(Color.white.opacity(0.35), style: StrokeStyle(lineWidth: width * 0.3, lineCap: .round, lineJoin: .round))
                .offset(x: -0.6, y: -0.8)
        }
        .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
        .allowsHitTesting(false)
        .onAppear { withAnimation(.easeOut(duration: 0.35)) { progress = 1 } }
    }
}

/// A smooth curve through the points (Catmull-Rom).
struct Scribble: Shape {
    let points: [CGPoint]
    func path(in _: CGRect) -> Path {
        var p = Path()
        guard let first = points.first else { return p }
        p.move(to: first)
        guard points.count > 2 else { points.dropFirst().forEach { p.addLine(to: $0) }; return p }
        for i in 0..<(points.count - 1) {
            let p0 = points[max(0, i - 1)], p1 = points[i], p2 = points[i + 1], p3 = points[min(points.count - 1, i + 2)]
            p.addCurve(to: p2,
                       control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                       control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
        return p
    }
}

private struct MarkView: View {
    let mark: DrawnMark
    let frame: CGRect
    @State private var progress: CGFloat = 0
    @State private var labelShown = false

    private func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - frame.minX, y: frame.maxY - p.y) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            let path = MarkerPath(kind: mark.kind, local: local)
            path.trim(from: 0, to: progress)
                .stroke(Theme.marker.opacity(0.3), style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
                .blur(radius: 4)
            path.trim(from: 0, to: progress)
                .stroke(Theme.marker, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
            if let spot = labelSpot, labelShown {
                Color.clear.frame(width: 1, height: 1)
                    .overlay(alignment: spot.leading ? .leading : .trailing) { Callout(text: spot.text, handwritten: spot.note) }
                    .position(x: spot.at.x, y: spot.at.y)
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: spot.leading ? .leading : .trailing)))
            }
        }
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.easeOut(duration: 0.5)) { progress = 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { withAnimation(Theme.spring) { labelShown = true } }
        }
    }

    /// Where the text goes: beside the mark, flipped to the other side near the right edge of the screen.
    private var labelSpot: (text: String, at: CGPoint, leading: Bool, note: Bool)? {
        func beside(_ p: CGPoint, gap: CGFloat, left: CGFloat? = nil) -> (CGPoint, Bool) {
            let lead = p.x + gap + 220 < frame.width
            return (CGPoint(x: lead ? p.x + gap : (left ?? p.x) - gap, y: p.y), lead)
        }
        switch mark.kind {
        case let .box(rect, label) where !label.isEmpty:
            let tl = local(CGPoint(x: rect.minX, y: rect.maxY))
            return (label, CGPoint(x: tl.x - 4, y: max(16, tl.y - 22)), true, false)
        case let .dot(at, label) where !label.isEmpty:
            let (p, lead) = beside(local(at), gap: 18)
            return (label, p, lead, false)
        case let .circle(center, r, label) where !label.isEmpty:
            let c = local(center), rr = max(r, 14) * 1.15
            let (p, lead) = beside(CGPoint(x: c.x + rr, y: c.y - rr * 0.55), gap: 12, left: c.x - rr)
            return (label, p, lead, false)
        case let .note(at, text):
            let (p, lead) = beside(local(at), gap: 14)
            return (text, p, lead, true)
        default: return nil
        }
    }
}

/// Text that sits next to something on screen.
struct Callout: View {
    let text: String
    var handwritten = false

    var body: some View {
        Text(text)
            .font(handwritten ? .system(size: 15, weight: .semibold, design: .rounded) : Theme.ui(12.5, .medium))
            .foregroundStyle(handwritten ? Theme.marker : Theme.text)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: 220, alignment: .leading)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Glass(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.marker.opacity(handwritten ? 0.5 : 0), lineWidth: 1))
            .fixedSize()
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
    }
}

/// Strokes that look drawn by hand with a marker: the circle overshoots its start, the arrow bends.
private struct MarkerPath: Shape {
    let kind: DrawnMark.Kind
    let local: (CGPoint) -> CGPoint

    func path(in _: CGRect) -> Path {
        var p = Path()
        switch kind {
        case let .circle(center, r, _):
            let c = local(center), r = max(r, 14)
            let start = -2.0, sweep = 2 * Double.pi + 0.45
            for i in 0...90 {
                let a = start + sweep * Double(i) / 90
                let wobble = 1 + 0.035 * sin(a * 3 + 0.7) + 0.05 * Double(i) / 90
                let pt = CGPoint(x: c.x + cos(a) * r * 1.12 * wobble, y: c.y + sin(a) * r * 0.94 * wobble)
                i == 0 ? p.move(to: pt) : p.addLine(to: pt)
            }
        case let .box(rect, _):
            let a = local(CGPoint(x: rect.minX, y: rect.maxY)), b = local(CGPoint(x: rect.maxX, y: rect.minY))
            p.addRoundedRect(in: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).insetBy(dx: -5, dy: -5), cornerSize: CGSize(width: 9, height: 9))
        case let .arrow(from, to):
            let a = local(from), b = local(to)
            let dx = b.x - a.x, dy = b.y - a.y, len = max(hypot(dx, dy), 1)
            let ctrl = CGPoint(x: (a.x + b.x) / 2 - dy / len * len * 0.15, y: (a.y + b.y) / 2 + dx / len * len * 0.15)
            p.move(to: a)
            p.addQuadCurve(to: b, control: ctrl)
            let ang = atan2(b.y - ctrl.y, b.x - ctrl.x)
            for side in [-1.0, 1.0] {
                p.move(to: b)
                p.addLine(to: CGPoint(x: b.x - cos(ang + side * 0.5) * 13, y: b.y - sin(ang + side * 0.5) * 13))
            }
        case let .dot(at, _), let .note(at, _):
            let c = local(at)
            p.addEllipse(in: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14))
        }
        return p
    }
}
