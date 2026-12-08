import AppKit

/// Spots a quick loop drawn with the cursor (a circle, a square, a scribble around something) with no button held.
struct LoopDetector {
    private var pts: [(p: CGPoint, t: Double)] = []
    private var cooldownUntil = 0.0

    /// Feed cursor positions; returns the loop's points when the last ~1.6 s of movement closed a loop.
    mutating func add(_ p: CGPoint, at t: Double) -> [CGPoint]? {
        if let last = pts.last {
            if t - last.t > 0.25 { pts.removeAll() }                   // paused: start over
            else if hypot(p.x - last.p.x, p.y - last.p.y) < 2 { return nil }
        }
        pts.append((p, t))
        pts.removeAll { t - $0.t > 1.6 }
        guard t >= cooldownUntil, pts.count >= 12 else { return nil }

        var length: CGFloat = 0, turn = 0.0
        var minX = CGFloat.infinity, maxX = -CGFloat.infinity, minY = CGFloat.infinity, maxY = -CGFloat.infinity
        for i in pts.indices {
            let q = pts[i].p
            minX = min(minX, q.x); maxX = max(maxX, q.x); minY = min(minY, q.y); maxY = max(maxY, q.y)
            guard i > 0 else { continue }
            let a = pts[i - 1].p
            length += hypot(q.x - a.x, q.y - a.y)
            guard i > 1 else { continue }
            let o = pts[i - 2].p
            var d = atan2(q.y - a.y, q.x - a.x) - atan2(a.y - o.y, a.x - o.x)
            while d > .pi { d -= 2 * .pi }
            while d < -.pi { d += 2 * .pi }
            if abs(d) < 2.4 { turn += d }                                // a sharp reversal is a swipe, not a loop
        }
        let w = maxX - minX, h = maxY - minY
        guard length > 220, (40...600).contains(w), (40...600).contains(h), abs(turn) > 5.06 else { return nil }
        // closed: the end comes back near the first part of the path
        let end = pts[pts.count - 1].p, reach = max(30, 0.35 * min(w, h))
        guard pts.prefix(pts.count / 2).contains(where: { hypot($0.p.x - end.x, $0.p.y - end.y) < reach }) else { return nil }
        let loop = pts.map(\.p)
        pts.removeAll()
        cooldownUntil = t + 1
        return loop
    }
}

/// Watches the cursor while the user talks: it leaves a see-through trail (on screen and in Chicken's screenshot),
/// and a loop drawn around something also becomes a neat ring in the screenshot. Without talking, nothing happens.
final class Gestures {
    var onLoop: (([CGPoint]) -> Void)?
    var trailing = false { didSet { if trailing != oldValue { detector = LoopDetector(); if trailing { trail.removeAll() } } } }
    private(set) var trail: [CGPoint] = []
    var onTrail: (([CGPoint]) -> Void)?
    var paused: () -> Bool = { false }
    private var detector = LoopDetector()
    private var timer: Timer?
    private var last = NSEvent.mouseLocation

    func start() {
        timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func tick() {
        let p = NSEvent.mouseLocation, t = CACurrentMediaTime()
        let moved = p != last
        last = p
        guard trailing, moved, NSEvent.pressedMouseButtons == 0, !paused() else { return }
        if trail.count < 4000 { trail.append(p); onTrail?(trail) }  // shortcut: a very long ramble stops extending the trail
        if let loop = detector.add(p, at: t) { onLoop?(loop) }
    }

    /// A neat hand-drawn ring around a loop the user scribbled: a little bigger than it, overshooting its start.
    static func circle(around loop: [CGPoint]) -> [CGPoint] {
        let xs = loop.map(\.x), ys = loop.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return loop }
        let c = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
        let rx = (maxX - minX) / 2 + 10, ry = (maxY - minY) / 2 + 10
        return (0...72).map { i in
            let a = 2.3 + (2 * Double.pi + 0.5) * Double(i) / 72
            let wobble = 1 + 0.03 * sin(a * 3) + 0.05 * Double(i) / 72
            return CGPoint(x: c.x + cos(a) * rx * wobble, y: c.y + sin(a) * ry * wobble)
        }
    }
}
