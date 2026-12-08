import AppKit
import ScreenCaptureKit

/// One screenshot of one display. `frame` is the display in AppKit global coordinates (points, y up).
struct Shot {
    let index: Int          // 1-based, what the model calls screenN
    let jpeg: Data
    let pixelSize: CGSize   // size of the image the model sees
    let frame: CGRect
    let hasCursor: Bool
    let cursorInImage: CGPoint?
}

enum CaptureError: LocalizedError {
    case noPermission
    var errorDescription: String? { "Chicken needs Screen Recording permission to see your screen" }
}

enum Capture {
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    static func requestPermission() { _ = CGRequestScreenCaptureAccess() }

    static func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    /// Screenshots of every display, with Chicken's own windows left out so the model never sees the buddy or bubble.
    @MainActor
    static func all(strokes: [[CGPoint]] = []) async throws -> [Shot] {
        guard hasPermission else { throw CaptureError.noPermission }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let pid = ProcessInfo.processInfo.processIdentifier
        let mine = content.applications.filter { $0.processID == pid }
        let mouse = NSEvent.mouseLocation
        var shots: [Shot] = []

        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            let frame = screen.frame
            // 1568 on the long side is what Claude's vision works best with; bigger only costs time
            let scale = min(1, 1568 / max(frame.width, frame.height))
            let size = CGSize(width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded())

            let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.width = Int(size.width)
            config.height = Int(size.height)
            config.showsCursor = true
            var image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let mine = strokes.filter { $0.contains { frame.contains($0) } }
            if !mine.isEmpty { image = draw(mine, on: image, pixelSize: size, frame: frame) ?? image }
            guard let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.78]) else { continue }

            let hasCursor = frame.contains(mouse)
            let cursor = hasCursor ? Tags.toImage(mouse, pixelSize: size, frame: frame) : nil
            shots.append(Shot(index: shots.count + 1, jpeg: jpeg, pixelSize: size, frame: frame, hasCursor: hasCursor, cursorInImage: cursor))
        }
        return shots
    }

    /// Burns the user's circles into the screenshot (our overlay windows are left out of the capture).
    static func draw(_ strokes: [[CGPoint]], on image: CGImage, pixelSize: CGSize, frame: CGRect) -> CGImage? {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setStrokeColor(CGColor(red: 0.94, green: 0.41, blue: 0.24, alpha: 0.5)) // see-through, so what's under it still shows
        ctx.setLineWidth(max(3, CGFloat(w) / 400))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for stroke in strokes {
            let pts = stroke.map { p -> CGPoint in
                let q = Tags.toImage(p, pixelSize: pixelSize, frame: frame)
                return CGPoint(x: q.x, y: CGFloat(h) - q.y) // image coordinates are y-down, the context is y-up
            }
            guard let first = pts.first else { continue }
            ctx.move(to: first)
            pts.dropFirst().forEach { ctx.addLine(to: $0) }
            ctx.strokePath()
        }
        return ctx.makeImage()
    }

    /// The text the model reads next to the images.
    static func describe(_ shots: [Shot]) -> String {
        shots.map { s in
            var line = "screen\(s.index): \(Int(s.pixelSize.width))x\(Int(s.pixelSize.height)) image"
            if let c = s.cursorInImage { line += ", the user's cursor is here at \(Int(c.x)),\(Int(c.y))" }
            return line
        }.joined(separator: "\n")
    }
}
