import AppKit
import SwiftUI

/// Subtitles at the bottom of the screen while Chicken talks out loud, each word lighting up as it's spoken.
final class Captions {
    static let shared = Captions()
    private let model = CaptionModel()
    private let panel: NSPanel

    private init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 760, height: 120), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = Levels.bubble
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        let host = NSHostingView(rootView: CaptionView(model: model))
        host.sizingOptions = []
        panel.contentView = host
    }

    /// Shows one sentence for as long as its audio plays.
    func show(_ text: String, duration: TimeInterval) {
        let s = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens[0]
        panel.setFrame(NSRect(x: s.visibleFrame.midX - 380, y: s.visibleFrame.minY + 14, width: 760, height: 120), display: false)
        panel.orderFrontRegardless()
        withAnimation(.easeOut(duration: 0.18)) {
            model.words = text.split(separator: " ").map(String.init)
            model.start = Date()
            model.duration = max(duration, 0.4)
        }
    }

    func hide() {
        withAnimation(.easeOut(duration: 0.25)) { model.words = [] }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            if self?.model.words.isEmpty == true { self?.panel.orderOut(nil) }
        }
    }
}

final class CaptionModel: ObservableObject {
    @Published var words: [String] = []
    var start = Date()
    var duration: TimeInterval = 1
}

private struct CaptionView: View {
    @ObservedObject var model: CaptionModel

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            if !model.words.isEmpty {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { tl in
                    let progress = tl.date.timeIntervalSince(model.start) / model.duration
                    let spoken = Int((progress * Double(model.words.count) * 1.05).rounded(.up))
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        BuddyFigure(model: Self.chick, color: Settings.shared.buddyColor)
                            .frame(width: 20, height: 20)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                        Text(Self.line(model.words, spoken: spoken))
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                            .multilineTextAlignment(.leading)
                            .lineLimit(3)
                    }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 11)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.82)))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
                        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
                }
                .transition(.opacity.combined(with: .offset(y: 8)))
            }
        }
        .frame(width: 760, height: 120)
    }

    private static let chick = BuddyModel()

    /// Words already said are white, the rest still grey, and the one being said gets an orange underline.
    static func line(_ words: [String], spoken: Int) -> AttributedString {
        var out = AttributedString()
        for (i, w) in words.enumerated() {
            if i > 0 { var gap = AttributedString(" "); gap.foregroundColor = .white; out += gap }
            var word = AttributedString(w)
            word.foregroundColor = i < spoken ? .white : Color.white.opacity(0.38)
            if i == spoken - 1 { word.underlineStyle = Text.LineStyle(pattern: .solid, color: Theme.marker) }
            out += word
        }
        return out
    }
}
