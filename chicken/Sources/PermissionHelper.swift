import AppKit
import SwiftUI

/// Opens the right System Settings pane and floats a Chicken tile over it that you drag into the list,
/// the way macOS lets you add an app to Accessibility or Screen Recording by dropping it in.
final class PermissionHelper {
    static let shared = PermissionHelper()
    enum Kind { case accessibility, screenRecording }

    private var panel: NSPanel?
    private var timer: Timer?
    private var kind = Kind.accessibility
    private var lastSettingsFrame: CGRect?

    func show(_ kind: Kind) {
        guard !granted(kind) else { return }
        self.kind = kind
        switch kind {
        case .accessibility: Executor.requestTrust(); Executor.openAccessibilitySettings()
        case .screenRecording: Capture.requestPermission(); Capture.openPrivacySettings()
        }
        let p = panel ?? make()
        p.alphaValue = 0
        place(p)
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.3; p.animator().alphaValue = 1 }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        guard let p = panel else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; p.animator().alphaValue = 0 }, completionHandler: { p.orderOut(nil) })
    }

    private func granted(_ k: Kind) -> Bool { k == .accessibility ? Executor.trusted : Capture.hasPermission }

    private func tick() {
        guard let p = panel else { return }
        if granted(kind) {
            Sound.done.play()
            hide()
            return
        }
        guard settingsFrame() != nil else { return } // settings window closed: keep the tile where it was
        place(p)
    }

    /// System Settings' window, in AppKit coordinates. Window bounds are readable without any permission.
    private func settingsFrame() -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let mainH = NSScreen.screens.first?.frame.maxY ?? 0
        for w in list where (w[kCGWindowOwnerName as String] as? String) == "System Settings" && (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat], let x = b["X"], let y = b["Y"], let width = b["Width"], let height = b["Height"], width > 200 else { continue }
            return CGRect(x: x, y: mainH - y - height, width: width, height: height)
        }
        return nil
    }

    private func place(_ p: NSPanel) {
        let size = p.frame.size
        if let f = settingsFrame() {
            lastSettingsFrame = f
            // hover over the lower right of the settings window, where the app list is
            p.setFrameOrigin(CGPoint(x: f.maxX - size.width - 28, y: f.minY + 36))
        } else if lastSettingsFrame == nil, let vf = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(CGPoint(x: vf.midX - size.width / 2, y: vf.minY + 80))
        }
    }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 92), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .floating
        p.appearance = NSAppearance(named: .darkAqua)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: DragTile(dismiss: { [weak self] in self?.hide() }))
        host.sizingOptions = []
        p.contentView = host
        panel = p
        return p
    }
}

private struct DragTile: View {
    let dismiss: () -> Void

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { tl in
            let bob = sin(tl.date.timeIntervalSinceReferenceDate * 2.6) * 3
            HStack(spacing: 12) {
                DragSource()
                    .frame(width: 52, height: 52)
                    .offset(y: bob)
                    .help("Drag into the list")
                VStack(alignment: .leading, spacing: 3) {
                    Text("Drag Chicken into the list").font(Theme.ui(13, .semibold)).foregroundStyle(Theme.text)
                    Text("Then make sure its switch is on").font(Theme.ui(11.5)).foregroundStyle(Theme.text2)
                }
                Spacer(minLength: 0)
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.muted)
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .frame(width: 300, height: 76)
            .background(Glass(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
            .frame(width: 300, height: 92)
        }
    }
}

/// The app icon you can drag: it hands System Settings a file URL to Chicken.app.
private struct DragSource: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { SourceView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class SourceView: NSView, NSDraggingSource {
        private let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)

        override func draw(_ dirtyRect: NSRect) { icon.draw(in: bounds) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDragged(with event: NSEvent) {
            let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
            item.setDraggingFrame(bounds, contents: icon)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .link, .generic] : []
        }
    }
}
