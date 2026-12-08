import AppKit
import Combine
import SwiftUI

/// Menu bar icon with History, Agents and Settings.
final class MenuController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var bag = Set<AnyCancellable>()
    var onClick: (() -> Void)?   // set: the icon opens the menu inside the notch bubble instead of a popover

    init(brain: Brain, agents: Agents, conversation: Conversation) {
        super.init()
        if let button = item.button {
            button.image = ChickenIcon.template(size: 17)
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(toggle)
        }
        popover.behavior = .transient
        popover.animates = true
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.contentSize = NSSize(width: 360, height: 480)
        popover.contentViewController = NSHostingController(rootView: MenuView(agents: agents, conversation: conversation))
        NotificationCenter.default.addObserver(forName: .chickenOpenMenu, object: nil, queue: .main) { [weak self] _ in self?.toggle() }
        agents.$tasks.receive(on: RunLoop.main).sink { [weak self] tasks in
            let n = tasks.filter { $0.status == .running }.count
            self?.item.button?.title = n > 0 ? " \(n)" : ""
        }.store(in: &bag)
    }

    var popoverShownForTest: Bool { popover.isShown }
    var statusCenterForTest: CGPoint? {
        guard let b = item.button, let w = b.window else { return nil }
        let r = w.convertToScreen(b.convert(b.bounds, to: nil))
        return CGPoint(x: r.midX, y: r.midY)
    }

    @objc private func toggle() {
        if let onClick { onClick(); return }
        guard let button = item.button else { return }
        NSLog("Chicken: menu toggle (shown: \(popover.isShown))")
        if popover.isShown {
            popover.performClose(nil)
        } else {
            NSApp.activate(ignoringOtherApps: true) // a transient popover in an inactive app closes as soon as it opens
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}

enum ChickenIcon {
    /// Menu bar glyph: a chick silhouette (comb, round body, beak) with its eye cut out, as a template image.
    static func template(size: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            let u = r.width / 18 // drawn on an 18pt grid, y up
            NSColor.black.setFill()
            NSBezierPath(ovalIn: CGRect(x: 2.5 * u, y: 1.5 * u, width: 12 * u, height: 11.5 * u)).fill()     // body
            for (x, d) in [(5.6, 3.2), (7.6, 3.8), (9.8, 3.2)] {                                            // comb
                NSBezierPath(ovalIn: CGRect(x: x * u, y: (12.2 - (d - 3.2) / 2) * u, width: d * u, height: d * u)).fill()
            }
            let beak = NSBezierPath()                                                                       // beak, pointing left
            beak.move(to: CGPoint(x: 3.2 * u, y: 8.6 * u))
            beak.line(to: CGPoint(x: 0.4 * u, y: 7.4 * u))
            beak.line(to: CGPoint(x: 3.2 * u, y: 6.2 * u))
            beak.close()
            beak.fill()
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: CGRect(x: 5.4 * u, y: 8.2 * u, width: 2 * u, height: 2.4 * u)).fill()      // eye
            return true
        }
        image.isTemplate = true
        return image
    }
}

private enum Tab: String, CaseIterable { case history = "History", agents = "Agents", settings = "Settings" }

struct MenuView: View {
    @ObservedObject var agents: Agents
    @ObservedObject var conversation: Conversation
    @State private var tab: Tab
    var embedded = false   // inside the notch bubble: no title (the bubble shows it), sized to the bubble

    init(agents: Agents, conversation: Conversation, startTab: String = "History", embedded: Bool = false) {
        self.agents = agents
        self.conversation = conversation
        self.embedded = embedded
        _tab = State(initialValue: Tab(rawValue: startTab) ?? .history)
    }

    var body: some View {
        if embedded { settingsOnly } else { tabbed }
    }

    /// Inside the notch bubble: just the settings.
    private var settingsOnly: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Settings").font(.system(size: 15, weight: .semibold, design: .rounded)).foregroundStyle(Theme.text)
                .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            SettingsTab()
        }
        .frame(width: BubbleController.width - 2 * BubbleController.ear, height: 430)
    }

    private var tabbed: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if !embedded { Text("Chicken").font(Theme.ui(14, .semibold)).foregroundStyle(Theme.text) }
                Spacer()
                HStack(spacing: 2) {
                    ForEach(Tab.allCases, id: \.self) { t in
                        Button { withAnimation(Theme.quick) { tab = t } } label: {
                            HStack(spacing: 6) {
                                Text(t.rawValue)
                                if t == .agents && agents.runningCount > 0 {
                                    Circle().fill(Theme.marker).frame(width: 6, height: 6)
                                }
                            }
                            .font(Theme.ui(12, .medium))
                            .foregroundStyle(tab == t ? Theme.text : Theme.text2)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(Capsule().fill(tab == t ? Color.white.opacity(0.14) : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .frame(height: embedded ? 40 : 52)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            Group {
                switch tab {
                case .history: HistoryTab(conversation: conversation)
                case .agents: AgentsTab(agents: agents)
                case .settings: SettingsTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: embedded ? BubbleController.width - 2 * BubbleController.ear : 360, height: embedded ? 430 : 480)
        .background(Color.black.opacity(embedded ? 0 : 0.22)) // a touch of tint so busy windows behind the glass don't fight the text
    }
}

private struct EmptyState: View {
    let text: String
    @ObservedObject var settings = Settings.shared
    var body: some View {
        VStack(spacing: 12) {
            Text(text).font(Theme.ui(13)).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
            Keycap(label: settings.hotkey.label)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct HistoryTab: View {
    @ObservedObject var conversation: Conversation

    var body: some View {
        if conversation.turns.isEmpty {
            EmptyState(text: "Your conversation with Chicken shows up here, and it picks up where you left off")
        } else {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(conversation.turns) { t in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(t.q).font(Theme.ui(12.5, .medium)).foregroundStyle(Theme.text2)
                                    Text(AnswerText.markdown(t.a)).font(Theme.ui(12.5)).foregroundStyle(Theme.text).textSelection(.enabled)
                                    Text(t.date.formatted(.relative(presentation: .named))).font(Theme.mono(10.5)).foregroundStyle(Theme.muted)
                                }
                                .id(t.id)
                            }
                        }
                        .padding(16)
                    }
                    .onAppear { if let last = conversation.turns.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
                Rectangle().fill(Theme.hairline).frame(height: 1)
                HStack {
                    Text("\(conversation.turns.count) messages, one conversation").font(Theme.mono(11)).foregroundStyle(Theme.muted)
                    Spacer()
                    Button("Copy all") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(conversation.turns.map { "\($0.q)\n\($0.a)" }.joined(separator: "\n\n"), forType: .string)
                    }.buttonStyle(.plain).font(Theme.ui(12)).foregroundStyle(Theme.text2)
                }
                .padding(.horizontal, 16)
                .frame(height: 36)
            }
        }
    }
}

private struct AgentsTab: View {
    @ObservedObject var agents: Agents
    @State private var open: UUID?

    var body: some View {
        if agents.tasks.isEmpty {
            VStack(spacing: 12) {
                (Text("Type ").font(Theme.ui(13)) + Text("agent:").font(Theme.mono(12.5)) + Text(" and a task in the bubble. It runs in the background while you keep working").font(Theme.ui(13)))
                    .foregroundStyle(Theme.text2).multilineTextAlignment(.center)
                Keycap(label: Settings.shared.hotkey.label)
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(agents.tasks) { t in row(t) }
                }
                .padding(8)
            }
        }
    }

    private func dot(_ s: AgentTask.Status) -> Color {
        switch s {
        case .running: return Theme.marker
        case .done: return Color(hex: 0x7BC59A)
        case .failed: return Color(hex: 0xE5675F)
        case .stopped: return Theme.muted
        }
    }

    private func row(_ t: AgentTask) -> some View {
        let isOpen = open == t.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Circle().fill(dot(t.status)).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                VStack(alignment: .leading, spacing: 4) {
                    Text(t.prompt).font(Theme.ui(13)).foregroundStyle(Theme.text).lineLimit(isOpen ? nil : 2)
                    HStack(spacing: 6) {
                        Text(t.activity).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(elapsed(t))
                    }
                    .font(Theme.mono(11)).foregroundStyle(Theme.muted)
                }
            }
            if isOpen {
                if !t.result.isEmpty {
                    ScrollView {
                        Text(AnswerText.markdown(t.result)).font(Theme.ui(12.5)).foregroundStyle(Theme.text2)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 180)
                    .padding(.leading, 17)
                }
                HStack(spacing: 6) {
                    Button("Open folder") { agents.openFolder(t) }.buttonStyle(QuietButton())
                    if t.status != .running { Button("Continue in Terminal") { agents.continueInTerminal(t) }.buttonStyle(QuietButton()) }
                    Spacer()
                    if t.status == .running {
                        Button("Stop") { agents.stop(t.id) }.buttonStyle(QuietButton())
                    } else {
                        Button { agents.remove(t.id) } label: { Image(systemName: "trash").font(.system(size: 11)) }
                            .buttonStyle(QuietButton()).help("Remove from list")
                    }
                }
                .padding(.leading, 17)
                .padding(.top, 2)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(isOpen ? Color.white.opacity(0.07) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(Theme.quick) { open = isOpen ? nil : t.id } }
    }

    private func elapsed(_ t: AgentTask) -> String {
        let s = Int((t.ended ?? Date()).timeIntervalSince(t.started))
        return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m" : "\(s / 3600)h \(s % 3600 / 60)m"
    }
}

private struct SettingsTab: View {
    @ObservedObject var s = Settings.shared
    @ObservedObject var kokoro = Kokoro.shared
    @State private var claudeVersion: String?
    @State private var checked = false
    @State private var screenOK = Capture.hasPermission

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                section("Shortcut and model") {
                    row("Shortcut") { picker($s.hotkey, HotkeyPreset.allCases) { $0.label } }
                    row("Model") { picker($s.chatModel, ModelChoice.allCases) { $0.label } }
                }
                section("Agents") {
                    row("Model") { picker($s.agentModel, ModelChoice.allCases) { $0.label } }
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Full access", isOn: $s.agentFullAccess).toggleStyle(.switch).controlSize(.small)
                            .font(Theme.ui(13)).foregroundStyle(Theme.text)
                        Text("Lets agents run commands and use your MCP tools without asking. Off keeps them to files in their folder and the web")
                            .font(Theme.ui(11.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                section("Voice") {
                    Toggle("Talk back when I talk to it", isOn: $s.talkBack).toggleStyle(.switch).controlSize(.small)
                        .font(Theme.ui(13)).foregroundStyle(Theme.text)
                    row("Kokoro voice") { VoiceStatus(kokoro: kokoro) }
                    if kokoro.state == .ready {
                        row("Voice") {
                            Picker("", selection: $s.voiceID) {
                                ForEach(Kokoro.voices) { Text($0.name).tag($0.id) }
                            }
                            .labelsHidden().pickerStyle(.menu).fixedSize()
                        }
                    }
                }
                section("Chicken") {
                    Toggle("Sounds", isOn: $s.sounds).toggleStyle(.switch).controlSize(.small)
                        .font(Theme.ui(13)).foregroundStyle(Theme.text)
                    Toggle("Show next to the cursor", isOn: $s.buddyEnabled).toggleStyle(.switch).controlSize(.small)
                        .font(Theme.ui(13)).foregroundStyle(Theme.text)
                    row("Colour") {
                        HStack(spacing: 8) {
                            ForEach(BuddyColor.allCases) { c in
                                Circle().fill(c.color).frame(width: 18, height: 18)
                                    .overlay(Circle().strokeBorder(s.buddyColor == c ? Theme.text : Color.black.opacity(0.2), lineWidth: s.buddyColor == c ? 1.5 : 0.75).padding(-3))
                                    .contentShape(Circle())
                                    .onTapGesture { s.buddyColor = c }
                                    .help(c.name)
                            }
                        }
                    }
                }
                section("General") {
                    Toggle("Open at login", isOn: $s.launchAtLogin).toggleStyle(.switch).controlSize(.small)
                        .font(Theme.ui(13)).foregroundStyle(Theme.text)
                    row("Claude Code") {
                        Text(!checked ? "Checking" : claudeVersion ?? "Not found").font(Theme.mono(11.5))
                            .foregroundStyle(checked && claudeVersion == nil ? Color(hex: 0xE5675F) : Theme.text2)
                    }
                    row("Accessibility") {
                        if Executor.trusted {
                            Text("Allowed").font(Theme.mono(11.5)).foregroundStyle(Theme.text2)
                        } else {
                            Button("Allow") { PermissionHelper.shared.show(.accessibility) }.buttonStyle(QuietButton())
                        }
                    }
                    row("Screen Recording") {
                        if screenOK {
                            Text("Allowed").font(Theme.mono(11.5)).foregroundStyle(Theme.text2)
                        } else {
                            Button("Allow") { PermissionHelper.shared.show(.screenRecording) }.buttonStyle(QuietButton())
                        }
                    }
                }
                HStack {
                    Button("Run setup again") { NotificationCenter.default.post(name: .chickenRunSetup, object: nil) }.buttonStyle(QuietButton())
                    Spacer()
                    Button("Quit Chicken") { NSApp.terminate(nil) }.buttonStyle(QuietButton())
                }
            }
            .padding(16)
        }
        .onAppear {
            screenOK = Capture.hasPermission
            guard !checked else { return }
            DispatchQueue.global().async {
                let v = ClaudeCLI.version()
                DispatchQueue.main.async { claudeVersion = v; checked = true }
            }
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(Theme.ui(11.5, .medium)).foregroundStyle(Theme.muted)
            content()
        }
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ control: () -> C) -> some View {
        HStack {
            Text(label).font(Theme.ui(13)).foregroundStyle(Theme.text)
            Spacer()
            control()
        }
        .frame(minHeight: 28)
    }

    private func picker<T: Hashable>(_ value: Binding<T>, _ options: [T], _ label: @escaping (T) -> String) -> some View {
        Picker("", selection: value) {
            ForEach(options, id: \.self) { Text(label($0)).tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
    }
}

extension Notification.Name {
    static let chickenRunSetup = Notification.Name("chickenRunSetup")
    static let chickenOpenMenu = Notification.Name("app.chicken.openMenu")
}

/// Kokoro download state with a button: download, progress, ready, or retry.
struct VoiceStatus: View {
    @ObservedObject var kokoro: Kokoro
    var body: some View {
        switch kokoro.state {
        case .ready:
            Text("Ready").font(Theme.mono(11.5)).foregroundStyle(Theme.text2)
        case .downloading(let f):
            HStack(spacing: 8) {
                ProgressView(value: f).progressViewStyle(.linear).frame(width: 90).tint(Theme.marker)
                Text("\(Int(f * 100))%").font(Theme.mono(11)).foregroundStyle(Theme.text2)
            }
        case .missing:
            Button("Download, 380 MB") { kokoro.download() }.buttonStyle(QuietButton())
        case .failed(let why):
            Button("Retry") { kokoro.download() }.buttonStyle(QuietButton()).help(why)
        }
    }
}
