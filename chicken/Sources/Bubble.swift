import AppKit
import Combine
import SwiftUI

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    // AppKit pushes windows below the menu bar; the bubble has to sit up in the notch, over the menu bar beside it
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown && !isKeyWindow { makeKey() }
        super.sendEvent(event)
    }
}

/// Hosting view that reports SwiftUI's ideal size whenever it changes, so the window can follow it.
final class SizingHost<V: View>: NSHostingView<V> {
    var onResize: ((CGSize) -> Void)?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onResize?(self.fittingSize)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class BubbleUI: ObservableObject {
    @Published var open: CGFloat = 0        // 0 = folded into the notch, 1 = fully out
    @Published var content: Double = 0      // content fades in after the shape unfurls
    @Published var notch = CGSize(width: 190, height: 32)
    @Published var peek = false             // the slim live strip: listening, thinking, driving the Mac
    @Published var menu = false             // history, agents and settings, inside the bubble
    @Published var focusTick = 0
}

/// The bubble lives in the notch. Hovering the notch unfurls it; moving away folds it back in.
/// While Chicken is busy and the bubble is folded, the notch widens into a slim live strip that says what it's doing.
/// Screens without a notch get the same shape hanging from the middle of the menu bar.
final class BubbleController {
    static let width: CGFloat = 520
    static let ear: CGFloat = 10
    enum Mode { case hidden, peek, open }

    let ui = BubbleUI()
    private(set) var mode = Mode.hidden
    private let panel: KeyPanel
    private let cover: NSPanel      // blacks out the menu bar beside the notch while the bubble is open
    private let brain: Brain
    private var height: CGFloat = 200
    private var screen: NSScreen?
    private var closing = false
    private var hoverTimer: Timer?
    private var inNotchSince: CFTimeInterval?
    private var awaySince: CFTimeInterval?
    private var visited = false   // the pointer has been in the open bubble; only then does leaving fold it
    private var watch: AnyCancellable?
    private var transition = 0

    init(brain: Brain) {
        self.brain = brain
        panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = Levels.bubble
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.appearance = NSAppearance(named: .darkAqua)
        cover = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        cover.isOpaque = false
        cover.backgroundColor = .black
        cover.hasShadow = false
        cover.ignoresMouseEvents = true
        cover.alphaValue = 0
        cover.level = Levels.cover
        cover.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        let host = SizingHost(rootView: BubbleView(brain: brain, ui: ui, conversation: brain.conversation))
        host.onResize = { [weak self] in self?.resize($0) }
        panel.contentView = host

        hoverTimer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.hoverTick() }
        RunLoop.main.add(hoverTimer!, forMode: .common)
        watch = brain.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.refresh() } }
        // pop-up menus (the settings pickers) open at the menu level, below the bubble: step down while one is open
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            self?.panel.level = Levels.bubbleLow
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            self?.panel.level = Levels.bubble
        }
    }

    private func showCover(_ on: Bool) {
        if on, let s = screen ?? NSScreen.main {
            let h = Self.notchTarget().1.height
            cover.setFrame(NSRect(x: s.frame.minX, y: s.frame.maxY - h, width: s.frame.width, height: h), display: false)
            cover.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = on ? 0.22 : 0.18
            cover.animator().alphaValue = on ? 1 : 0
        }, completionHandler: { [weak self] in if !on, self?.cover.alphaValue == 0 { self?.cover.orderOut(nil) } })
    }

    var isVisible: Bool { mode == .open && !closing }
    var isKey: Bool { panel.isKeyWindow }

    /// The screen with a notch if there is one, and the notch's size (or a stand-in on screens without one).
    static func notchTarget() -> (NSScreen, CGSize) {
        let s = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens[0]
        if s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            return (s, CGSize(width: s.frame.width - l.width - r.width, height: s.safeAreaInsets.top))
        }
        return (s, CGSize(width: 190, height: NSStatusBar.system.thickness))
    }

    // MARK: hover

    private func hoverTick() {
        let m = NSEvent.mouseLocation, now = CACurrentMediaTime()
        switch mode {
        case .hidden, .peek:
            if brain.buddy.avoid != nil { brain.buddy.avoid = nil }
            let (s, notch) = Self.notchTarget()
            let hot = CGRect(x: s.frame.midX - notch.width / 2 - 16, y: s.frame.maxY - notch.height - 2, width: notch.width + 32, height: notch.height + 6)
            guard hot.contains(m), NSEvent.pressedMouseButtons == 0 else { inNotchSince = nil; return }
            if let since = inNotchSince, now - since > 0.12 { inNotchSince = nil; brain.open(focus: false) }
            else if inNotchSince == nil { inNotchSince = now }
        case .open:
            guard !closing else { return }
            let inside = panel.frame.insetBy(dx: -18, dy: -18).contains(m)
            if inside { visited = true }
            brain.buddy.avoid = panel.frame
            let typing = panel.isKeyWindow && !brain.input.isEmpty
            if inside || !visited || typing || brain.listening { awaySince = nil; return }
            if let since = awaySince, now - since > 0.45 { awaySince = nil; fold() }
            else if awaySince == nil { awaySince = now }
        }
    }

    /// What the live strip is for: something is happening the user should be able to see.
    private var busy: Bool { brain.listening || brain.acting || brain.phase == .looking || brain.phase == .answering }

    private func refresh() {
        guard mode != .open, !closing else { return }
        if busy && mode == .hidden { peek() } else if !busy && mode == .peek { hide() }
    }

    /// Fold back into the notch, or into the live strip if Chicken is still working.
    func fold() { busy ? peek() : hide() }

    // MARK: showing

    /// History, agents and settings, inside the bubble. From the menu bar icon or the ⋯ button.
    func toggleMenu() {
        if mode == .open && !closing {
            withAnimation(Theme.spring) { ui.menu.toggle() }
        } else {
            show(focus: false, menu: true)
        }
    }

    func show(focus: Bool = true, menu: Bool = false) {
        let (s, notch) = Self.notchTarget()
        screen = s
        transition += 1
        closing = false
        mode = .open
        awaySince = nil
        visited = false
        ui.notch = notch
        ui.peek = false
        ui.menu = menu
        panel.level = Levels.bubble // in case a menu's end-tracking never came
        ui.open = 0
        ui.content = 0
        DispatchQueue.main.async { [weak self] in   // let the content lay out before measuring
            guard let self, self.mode == .open else { return }
            if let h = self.panel.contentView?.fittingSize.height, h > 0 { self.height = h }
            self.layout()
            self.panel.ignoresMouseEvents = false
            self.showCover(true)
            self.panel.orderFrontRegardless()
            if focus { self.panel.makeKey(); self.ui.focusTick += 1 }
            withAnimation(.spring(response: 0.42, dampingFraction: 0.72)) { self.ui.open = 1 }
            withAnimation(.easeOut(duration: 0.22).delay(0.12)) { self.ui.content = 1 }
        }
        Sound.open.play()
    }

    func focus() {
        if mode != .open { show(); return }
        panel.orderFrontRegardless()
        panel.makeKey()
        ui.focusTick += 1
    }

    /// The slim strip around the notch. It never takes clicks.
    private func peek() {
        let wasOpen = mode == .open
        mode = .peek
        closing = false
        transition += 1
        let t = transition
        panel.ignoresMouseEvents = true
        showCover(false)
        if panel.isKeyWindow { panel.orderOut(nil) }   // hand keyboard focus back to the app underneath
        let grow = { [weak self] in
            guard let self, self.transition == t else { return }
            let (s, notch) = Self.notchTarget()
            self.screen = s
            self.ui.notch = notch
            self.ui.open = 0
            self.ui.content = 0
            self.ui.peek = true
            DispatchQueue.main.async {
                guard self.transition == t else { return }
                if let h = self.panel.contentView?.fittingSize.height, h > 0 { self.height = h }
                self.layout()
                self.panel.orderFrontRegardless()
                withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { self.ui.open = 1 }
                withAnimation(.easeOut(duration: 0.2).delay(0.1)) { self.ui.content = 1 }
            }
        }
        if wasOpen {
            withAnimation(.easeIn(duration: 0.1)) { ui.content = 0 }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.9).delay(0.05)) { ui.open = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: grow)
        } else {
            grow()
        }
    }

    func hide() {
        guard !closing else { return }
        guard panel.isVisible, mode != .hidden else { mode = .hidden; return }
        let wasOpen = mode == .open
        closing = true
        transition += 1
        let t = transition
        if wasOpen { Sound.close.play() }
        showCover(false)
        withAnimation(.easeIn(duration: 0.1)) { ui.content = 0 }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.9).delay(0.05)) { ui.open = 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.transition == t else { return }
            self.panel.orderOut(nil)
            self.closing = false
            self.mode = .hidden
            self.brain.buddy.engaged = false
            self.refresh()
        }
    }

    /// While Chicken drives the Mac the bubble lets clicks and keys through to the apps underneath.
    func setPassive(_ passive: Bool) {
        if passive && mode == .open { peek() }
    }

    private func resize(_ size: CGSize) {
        guard size.height > 0, abs(size.height - height) > 0.5 else { return }
        height = size.height
        layout()
    }

    private func layout() {
        guard let s = screen ?? NSScreen.main else { return }
        panel.setFrame(NSRect(x: (s.frame.midX - Self.width / 2).rounded(), y: s.frame.maxY - height, width: Self.width, height: height), display: true)
    }
}

/// Notch silhouette: the top corners flare outward like the real notch, the bottom corners are round.
struct NotchShape: Shape {
    var ear: CGFloat = BubbleController.ear

    func path(in r: CGRect) -> Path {
        let e = min(ear, r.width / 4), br = min(26, r.height / 2, (r.width - 2 * e) / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + e, y: r.minY + e), control: CGPoint(x: r.minX + e, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + e, y: r.maxY - br))
        p.addQuadCurve(to: CGPoint(x: r.minX + e + br, y: r.maxY), control: CGPoint(x: r.minX + e, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - e - br, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - e, y: r.maxY - br), control: CGPoint(x: r.maxX - e, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - e, y: r.minY + e))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - e, y: r.minY))
        p.closeSubpath()
        return p
    }
}

struct BubbleView: View {
    @ObservedObject var brain: Brain
    @ObservedObject var ui: BubbleUI
    @ObservedObject var conversation: Conversation
    @ObservedObject var settings = Settings.shared
    @FocusState private var focused: Bool
    @State private var threadHeight: CGFloat = 0
    @State private var menuHover = false

    private func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * ui.open }
    private var peekWidth: CGFloat { max(ui.notch.width + 2 * BubbleController.ear + 200, brain.acting ? 400 : 0) }

    var body: some View {
        Group {
            if ui.peek { strip } else { full }
        }
        .frame(width: BubbleController.width)
        .background(NotchShape().fill(Color.black))
        .mask(alignment: .top) {
            GeometryReader { g in
                NotchShape()
                    .frame(width: lerp(ui.notch.width + 2 * BubbleController.ear, ui.peek ? peekWidth : g.size.width),
                           height: lerp(ui.notch.height, g.size.height))
                    .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .onChange(of: ui.focusTick) { DispatchQueue.main.async { focused = true } }
    }

    // MARK: the open bubble

    private var full: some View {
        VStack(spacing: 0) {
            header
            Group {
                if ui.menu {
                    MenuView(agents: brain.agents, conversation: conversation, embedded: true)
                        .padding(.bottom, 8)
                        .transition(.opacity)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        if showsThread { thread } else { greeting }
                        inputRow
                    }
                    .transition(.opacity)
                }
            }
            .opacity(ui.content)
        }
        .padding(.horizontal, BubbleController.ear)
    }

    /// The strip beside the notch: the chick on one side, the menu on the other.
    private var header: some View {
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                BuddyFigure(model: brain.buddy.model, color: settings.buddyColor).frame(width: 18, height: 18)
                Text("Chicken").font(.system(size: 12.5, weight: .semibold, design: .rounded)).foregroundStyle(Theme.text)
            }
            .padding(.leading, 18)
            Spacer(minLength: ui.notch.width + 8)
            Image(systemName: ui.menu ? "xmark" : "gearshape.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(menuHover ? Theme.text : Theme.text2)
                .frame(width: 30, height: 22)
                .background(Circle().fill(Color.white.opacity(menuHover ? 0.12 : 0)).frame(width: 26, height: 26))
                .padding(.horizontal, 10)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onHover { menuHover = $0 }
                .onTapGesture { withAnimation(Theme.spring) { ui.menu.toggle() } }
                .accessibilityElement()
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(ui.menu ? "Back" : "Settings")
                .accessibilityAction { withAnimation(Theme.spring) { ui.menu.toggle() } }
                .help(ui.menu ? "Back" : "Settings")
                .padding(.trailing, 4)
        }
        .frame(height: ui.notch.height + 4)
        .opacity(ui.content)
    }

    private var greeting: some View {
        let hour = Calendar.current.component(.hour, from: Date())
        let part = hour < 12 ? "Morning" : hour < 18 ? "Afternoon" : "Evening"
        let name = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return VStack(spacing: 5) {
            Text(name.isEmpty ? "\(part)." : "\(part), \(name).")
                .font(.system(size: 18, weight: .semibold, design: .rounded)).foregroundStyle(Theme.text)
            Text("Hold \(settings.hotkey.label) and tell me what to take off your plate.")
                .font(Theme.ui(12.5)).foregroundStyle(Theme.text2)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    private var recent: [Turn] { Array(conversation.turns.suffix(brain.live == nil ? 6 : 5)) }
    private var showsThread: Bool { !recent.isEmpty || brain.live != nil || brain.notice != nil || isError }
    private var isError: Bool { if case .error = brain.phase { return true } else { return false } }

    private var threadContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(recent) { TurnView(q: $0.q, a: $0.a, notes: $0.notes ?? [], color: settings.buddyColor) }
            if let live = brain.live {
                TurnView(q: live.q, a: live.a, notes: brain.activity,
                         status: live.a.isEmpty && brain.busy ? (brain.status ?? "Thinking") : nil,
                         step: brain.step, hasNext: brain.hasNext, busy: brain.busy, color: settings.buddyColor)
            }
            if let notice = brain.notice { Text(notice).font(Theme.ui(13.5)).foregroundStyle(Theme.text) }
            if brain.needsPermission && !isError {
                HStack(spacing: 8) {
                    Image(systemName: "eye.slash").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
                    Text("Chicken can't see your screen yet").font(Theme.ui(12.5)).foregroundStyle(Theme.text2)
                    Spacer()
                    Button("Allow Screen Recording") { PermissionHelper.shared.show(.screenRecording) }.buttonStyle(QuietButton())
                }
            }
            if case .error(let message) = brain.phase { errorView(message) }
            Color.clear.frame(height: 1).id("end")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    @ViewBuilder private var thread: some View {
        if Glass.flat { // snapshots can't render scroll views
            threadContent
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    threadContent
                        .background(GeometryReader { g in Color.clear.onAppear { threadHeight = g.size.height }.onChange(of: g.size.height) { _, h in threadHeight = h } })
                }
                .frame(height: min(max(threadHeight, 1), 320))
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: threadHeight > 320 ? 0.06 : 0),
                                             .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom))
                .onChange(of: brain.live?.a) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: conversation.turns.count) { proxy.scrollTo("end", anchor: .bottom) }
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    private func errorView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: 13)).foregroundStyle(Theme.marker)
                Text(message).font(Theme.ui(13.5)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if brain.needsPermission { Button("Allow Screen Recording") { PermissionHelper.shared.show(.screenRecording) }.buttonStyle(QuietButton()) }
                if brain.needsAccessibility { Button("Allow Accessibility") { PermissionHelper.shared.show(.accessibility) }.buttonStyle(QuietButton()) }
            }
        }
    }

    private var placeholder: String {
        if brain.listening { return "Listening…" }
        return conversation.turns.isEmpty ? "Ask anything, or tell Chicken what to do" : "Reply to Chicken"
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
        Button { brain.listening ? brain.endDictation() : brain.beginDictation() } label: {
            ZStack {
                Circle().fill(brain.listening ? Theme.marker : Color.white.opacity(0.1))
                if brain.listening { LevelBars(color: .white) } else {
                    Image(systemName: "mic.fill").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                }
            }
            .frame(width: 42, height: 42)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Talk (or hold \(settings.hotkey.label))")
        HStack(alignment: .center, spacing: 8) {
            TextField(placeholder, text: $brain.input, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.ui(14.5))
                .foregroundStyle(Theme.text)
                .lineLimit(1...5)
                .focused($focused)
                .onSubmit { brain.submit() }
                .onExitCommand { brain.dismiss() }
            RoundIcon(symbol: "arrow.up", on: !brain.input.isEmpty, help: "Send") { brain.submit() }
                .opacity(brain.input.isEmpty ? 0.35 : 1)
        }
        .padding(.leading, 14)
        .padding(.trailing, 7)
        .frame(minHeight: 42)
        .background(RoundedRectangle(cornerRadius: 21, style: .continuous).fill(Color.white.opacity(focused ? 0.09 : 0.065)))
        .overlay(RoundedRectangle(cornerRadius: 21, style: .continuous).strokeBorder(Color.white.opacity(focused ? 0.14 : 0.08)))
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .padding(.top, showsThread ? 0 : 4)
        .animation(Theme.spring, value: brain.listening)
        .animation(Theme.quick, value: brain.input.isEmpty)
        .animation(Theme.quick, value: focused)
    }

    // MARK: the live strip

    private var stripStatus: String {
        if brain.listening { return "Listening" }
        if brain.acting { return brain.status ?? "Working" }
        if brain.phase == .looking, let st = brain.status, st.count <= 12 { return st }
        if brain.phase == .looking { return "Looking" }
        return "Thinking"
    }

    private var strip: some View {
        let wing = (peekWidth - ui.notch.width) / 2
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 7) {
                    BuddyFigure(model: brain.buddy.model, color: settings.buddyColor).frame(width: 18, height: 18)
                    if brain.listening { LevelBars() } else { LookingDots() }
                }
                .frame(width: wing - 6, alignment: .leading)
                .padding(.leading, 6 + BubbleController.ear)
                Color.clear.frame(width: ui.notch.width - 2 * BubbleController.ear)
                Text(stripStatus)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(brain.acting || brain.listening ? Theme.marker : Theme.text)
                    .lineLimit(1)
                    .frame(width: wing - 6, alignment: .trailing)
                    .padding(.trailing, 6 + BubbleController.ear)
                    .id(stripStatus)
                    .transition(.opacity)
            }
            .frame(height: ui.notch.height)
            if brain.acting {
                HStack(spacing: 8) {
                    Pulse()
                    Text("Chicken is controlling your screen").font(.system(size: 12.5, weight: .semibold, design: .rounded)).foregroundStyle(Theme.text)
                    Spacer(minLength: 6)
                    Keycap(label: "esc")
                    Text("stop").font(Theme.ui(11.5)).foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 22)
                .frame(height: 34)
                .padding(.bottom, 4)
            }
        }
        .frame(width: peekWidth)
        .opacity(ui.content)
        .animation(Theme.quick, value: stripStatus)
    }
}

/// A soft pulsing dot: something is live.
private struct Pulse: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let k = (sin(t * 4) + 1) / 2
            ZStack {
                Circle().fill(Theme.marker.opacity(0.3 * (1 - k))).frame(width: 8 + 8 * k, height: 8 + 8 * k)
                Circle().fill(Theme.marker).frame(width: 8, height: 8)
            }
            .frame(width: 16, height: 16)
        }
    }
}

private struct TurnView: View {
    let q: String
    let a: String
    var notes: [String] = []
    var status: String? = nil
    var step = 0
    var hasNext = false
    var busy = false
    var color: BuddyColor = .chick
    @State private var copied = false
    private static let avatar = BuddyModel()

    static func icon(_ note: String) -> String {
        note.contains("web") ? "magnifyingglass" : note.contains("page") ? "doc.text" :
        note.contains("whiteboard") ? "scribble" : note.contains("Mac") ? "cursorarrow.click" : "sparkle"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer(minLength: 60)
                Text(q).font(Theme.ui(13)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Theme.marker.opacity(0.22)))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 9) {
                BuddyFigure(model: Self.avatar, color: color).frame(width: 20, height: 20).padding(.top, 1)
                reply
            }
        }
    }

    @ViewBuilder private var reply: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !notes.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(notes, id: \.self) { note in
                        Label(note, systemImage: Self.icon(note))
                            .font(Theme.ui(11.5)).foregroundStyle(Theme.muted)
                            .labelStyle(.titleAndIcon)
                    }
                }
            }
            if let status {
                HStack(spacing: 8) {
                    LookingDots()
                    Text(status).font(Theme.ui(13.5)).foregroundStyle(Theme.text2)
                    Spacer()
                    if step > 0 { Text("Step \(step)").font(Theme.mono(11)).foregroundStyle(Theme.muted) }
                }
            } else {
                AnswerText(text: a)
                HStack(spacing: 10) {
                    if step > 0 { Text(hasNext || busy ? "Step \(step)" : "Step \(step) · done").font(Theme.mono(11)).foregroundStyle(Theme.muted) }
                    Spacer()
                    if !busy && !a.isEmpty {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(a, forType: .string)
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                        } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(copied ? Theme.text : Theme.muted).frame(width: 18, height: 18).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help("Copy")
                    }
                }
            }
        }
    }
}

private struct RoundIcon: View {
    let symbol: String
    let on: Bool
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? Theme.ink : Theme.text2)
                .frame(width: 28, height: 28)
                .background(Circle().fill(on ? Theme.marker : Color.white.opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .animation(Theme.quick, value: on)
    }
}

/// Little live bars while Chicken listens.
private struct LevelBars: View {
    var color: Color = Theme.marker
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<4) { i in
                    Capsule().fill(color)
                        .frame(width: 3, height: 6 + 10 * abs(sin(t * 6 + Double(i) * 0.9)))
                }
            }
            .frame(width: 22, height: 20)
        }
    }
}

/// Answer text: inline markdown, with ``` blocks shown as code.
struct AnswerText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(text.components(separatedBy: "```").enumerated()), id: \.offset) { i, part in
                if i % 2 == 1 {
                    let code = part.drop(while: { $0 != "\n" }).trimmingCharacters(in: .newlines)
                    Text(code.isEmpty ? part : code)
                        .font(Theme.mono(12))
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.07)))
                } else if !part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(Self.markdown(part.trimmingCharacters(in: .whitespacesAndNewlines)))
                        .font(Theme.ui(13.5))
                        .foregroundStyle(Theme.text)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    static func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

/// Live status while Claude works.
struct LookingDots: View {
    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle()
                        .fill(Theme.marker)
                        .frame(width: 5, height: 5)
                        .opacity(0.35 + 0.65 * max(0, sin(t * 5 - Double(i) * 0.8)))
                }
            }
        }
        .frame(width: 23)
    }
}

struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.ui(12.5, .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.06 : 0.12)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.1)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}
