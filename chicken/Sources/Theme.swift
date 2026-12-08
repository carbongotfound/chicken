import AppKit
import SwiftUI

// Direction (unslop): a small, curious, steady helper that lives on your desk.
// Chrome stays graphite and black (the notch); the colour lives in the chick
// and in the marker strokes it draws on your screen (the signature).
enum Theme {
    static let bg = Color(hex: 0x161617)
    static let surface = Color(hex: 0x1E1E1F)
    static let raised = Color(hex: 0x29292A)
    static let hairline = Color.white.opacity(0.08)
    static let text = Color(hex: 0xEDEDEB)
    static let text2 = Color(hex: 0xA6A6A2)
    static let muted = Color(hex: 0x737370)
    static let marker = Color(hex: 0xF0693E)   // the one accent
    static let ink = Color(hex: 0x1B1B1C)

    static let spring = Animation.spring(response: 0.34, dampingFraction: 0.86)
    static let quick = Animation.easeOut(duration: 0.16)

    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
    static func mono(_ size: CGFloat) -> Font { .system(size: size, weight: .regular, design: .monospaced) }
}

enum BuddyColor: String, CaseIterable, Identifiable {
    case chick, hen, cocoa, peach
    var id: String { rawValue }
    var color: Color {
        switch self {
        case .chick: return Color(hex: 0xFFD447)
        case .hen: return Color(hex: 0xF6F1E7)
        case .cocoa: return Color(hex: 0xC99560)
        case .peach: return Color(hex: 0xFFB497)
        }
    }
    var name: String { rawValue.capitalized }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// Small keycap, used for shortcuts in the bubble footer and settings.
struct Keycap: View {
    let label: String
    var body: some View {
        Text(label)
            .font(Theme.mono(10.5))
            .foregroundStyle(Theme.text2)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.hairline))
    }
}

/// Liquid Glass on macOS 26 and later, frosted vibrancy before that.
struct Glass: View {
    var cornerRadius: CGFloat
    var tint: NSColor? = NSColor(white: 0.06, alpha: 0.42)
    static var flat = false // snapshots can't render AppKit views, so they get a flat stand-in

    var body: some View {
        if Self.flat {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(Color(white: 0.16, opacity: 0.92))
        } else {
            GlassView(cornerRadius: cornerRadius, tint: tint)
        }
    }
}

private struct GlassView: NSViewRepresentable {
    var cornerRadius: CGFloat
    var tint: NSColor? = NSColor(white: 0.06, alpha: 0.42)

    func makeNSView(context: Context) -> NSView {
        if #available(macOS 26.0, *) {
            let v = NSGlassEffectView()
            v.cornerRadius = cornerRadius
            v.tintColor = tint
            return v
        }
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = cornerRadius
        v.layer?.masksToBounds = true
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        if #available(macOS 26.0, *), let g = v as? NSGlassEffectView {
            g.cornerRadius = cornerRadius
            g.tintColor = tint
        } else {
            v.layer?.cornerRadius = cornerRadius
        }
    }
}

enum Sound: String {
    case open, close, send, answer, point, click, error, done, listen, listenEnd

    private static var cache: [Sound: NSSound] = [:]

    func play() {
        guard Settings.shared.sounds else { return }
        let s = Self.cache[self] ?? Bundle.main.url(forResource: rawValue, withExtension: "wav").flatMap { NSSound(contentsOf: $0, byReference: true) }
        guard let s else { return }
        Self.cache[self] = s
        s.stop()
        s.volume = 0.6
        s.play()
    }
}
