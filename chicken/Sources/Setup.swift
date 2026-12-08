import AppKit
import SwiftUI

/// First-run setup: Claude Code, Screen Recording, Accessibility, then a try of the shortcut.
final class SetupModel: ObservableObject {
    enum Step: Int, CaseIterable { case welcome, claude, screen, access, voice, tryIt }
    enum ClaudeState: Equatable { case checking, ready(String), missing, loggedOut(String) }

    @Published var step: Step { didSet { UserDefaults.standard.set(step.rawValue, forKey: "setupStep") } }
    @Published var claude = ClaudeState.checking
    @Published var screenOK = Capture.hasPermission
    @Published var accessOK = Executor.trusted
    @Published var askedScreen = false
    @Published var triedHotkey = false
    @Published var micOK = Dictation.authorized
    let buddy = BuddyModel()
    private var timer: Timer?
    private var checkRun: ClaudeRun?

    init() {
        step = Step(rawValue: UserDefaults.standard.integer(forKey: "setupStep")) ?? .welcome
        buddy.tipAngle = -2.4
        timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in self?.poll() }
    }

    deinit { timer?.invalidate() }

    private func poll() {
        let s = Capture.hasPermission, a = Executor.trusted
        if s != screenOK { screenOK = s; if s { cheer() } }
        if a != accessOK { accessOK = a; if a { cheer() } }
        let m = Dictation.authorized
        if m != micOK { micOK = m; if m { cheer() } }
    }

    func cheer() {
        Sound.done.play()
        buddy.mood = .happy
        withAnimation(.easeOut(duration: 0.1)) { buddy.squash = 0.82 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { self.buddy.squash = 1 } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { self.buddy.mood = .idle }
    }

    func go(_ s: Step) {
        withAnimation(Theme.spring) { step = s }
        Sound.click.play()
        if s == .claude { checkClaude() }
    }

    func checkClaude() {
        claude = .checking
        DispatchQueue.global().async {
            let found = ClaudeCLI.path != nil
            let version = ClaudeCLI.version() ?? ""
            DispatchQueue.main.async {
                guard found else { self.claude = .missing; return }
                // a tiny real request proves the login works, not just that the binary exists
                let run = ClaudeRun(args: ["--model", "haiku", "--max-turns", "1", "--strict-mcp-config"],
                                    cwd: Store.chatDir, message: "Reply with the single word OK")
                run.onFinish = { [weak self] result in
                    switch result {
                    case .success: self?.claude = .ready(version); self?.cheer()
                    case .failure(let e): self?.claude = .loggedOut(e.localizedDescription)
                    }
                    self?.checkRun = nil
                }
                self.checkRun = run
                run.start()
            }
        }
    }
}

final class SetupController {
    let model = SetupModel()
    private let window: NSWindow
    var onFinish: (() -> Void)?

    static var needed: Bool { !UserDefaults.standard.bool(forKey: "setupDone") }

    init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 460),
                          styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.center()
        let host = SizingHost(rootView: SetupView(model: model, finish: { [weak self] in self?.finish() }))
        host.sizingOptions = []
        window.contentView = host
    }

    func show() {
        if model.step == .claude { model.checkClaude() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// The shortcut, pressed while the "try it" step is up, counts as the try.
    func consumeHotkey() -> Bool {
        guard window.isVisible, model.step == .tryIt else { return false }
        if !model.triedHotkey { model.triedHotkey = true; model.cheer() }
        return true
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: "setupDone")
        UserDefaults.standard.removeObject(forKey: "setupStep")
        window.close()
        onFinish?()
    }

    static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.8; /usr/bin/open \"\(Bundle.main.bundlePath)\""]
        try? p.run()
        NSApp.terminate(nil)
    }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel
    @ObservedObject var settings = Settings.shared
    let finish: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                switch model.step {
                case .welcome: welcome
                case .claude: claudeStep
                case .screen: screenStep
                case .access: accessStep
                case .voice: voiceStep
                case .tryIt: tryStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 16)), removal: .opacity.combined(with: .offset(x: -16))))
            .id(model.step)

            HStack(spacing: 6) {
                ForEach(SetupModel.Step.allCases, id: \.self) { s in
                    Capsule().fill(s == model.step ? Theme.text : Color.white.opacity(0.18))
                        .frame(width: s == model.step ? 18 : 6, height: 6)
                }
                Spacer()
                footerButtons
            }
            .animation(Theme.spring, value: model.step)
        }
        .padding(.horizontal, 36)
        .padding(.top, 44)
        .padding(.bottom, 28)
        .frame(width: 560, height: 460)
        .background(Glass(cornerRadius: 0, tint: NSColor(white: 0.05, alpha: 0.62)).ignoresSafeArea())
    }

    // MARK: steps

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            BuddyFigure(model: model.buddy, color: settings.buddyColor).frame(width: 96, height: 96)
                .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { model.cheer() } }
            Text("Meet Chicken").font(Theme.ui(28, .semibold)).foregroundStyle(Theme.text)
            Text("A little chick that lives next to your cursor. Ask it anything about your screen, talk to it, or tell it what to do, and it points, draws, answers, or does the clicking for you.")
                .font(Theme.ui(14)).foregroundStyle(Theme.text2).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var claudeStep: some View {
        step("Connect Claude Code", "Chicken runs on your own Claude Code login, so it uses your Claude plan. No API keys.") {
            switch model.claude {
            case .checking:
                StatusRow(state: .working, title: "Checking Claude Code", detail: "Sending it a one word test")
            case .ready(let v):
                StatusRow(state: .ok, title: "Ready", detail: v.isEmpty ? "Logged in" : "Logged in, \(v)")
            case .missing:
                StatusRow(state: .bad, title: "Claude Code isn't installed", detail: "Install it, run claude once in Terminal to log in, then check again") {
                    Button("Check again") { model.checkClaude() }.buttonStyle(QuietButton())
                }
            case .loggedOut(let msg):
                StatusRow(state: .bad, title: "Claude Code didn't answer", detail: msg) {
                    Button("Check again") { model.checkClaude() }.buttonStyle(QuietButton())
                }
            }
        }
    }

    private var screenStep: some View {
        step("Let Chicken see your screen", "Chicken takes a screenshot only when you ask it something, and sends it to Claude with your question.") {
            if model.screenOK {
                StatusRow(state: .ok, title: "Screen Recording is on", detail: "Chicken can see what you see")
            } else {
                StatusRow(state: .todo, title: "Screen Recording", detail: model.askedScreen
                          ? "Drag the floating Chicken into the list. If it's already on and this hasn't turned green, restart Chicken"
                          : "macOS opens the settings list, then you drag Chicken in") {
                    if model.askedScreen {
                        Button("Restart Chicken") { SetupController.relaunch() }.buttonStyle(QuietButton())
                    } else {
                        Button("Allow") {
                            model.askedScreen = true
                            PermissionHelper.shared.show(.screenRecording)
                        }.buttonStyle(PrimaryButton())
                    }
                }
            }
        }
    }

    private var accessStep: some View {
        step("Let Chicken use your Mac", "So it can click and type for you when you ask it to do something. You see the chick fly to every spot first, and Esc stops it.") {
            if model.accessOK {
                StatusRow(state: .ok, title: "Accessibility is on", detail: "Chicken can use your Mac when you ask")
            } else {
                StatusRow(state: .todo, title: "Accessibility", detail: "Drag the floating Chicken into the list that opens") {
                    Button("Allow") { PermissionHelper.shared.show(.accessibility) }.buttonStyle(PrimaryButton())
                }
            }
        }
    }

    private var voiceStep: some View {
        step("Talk to Chicken", "Hold the shortcut and talk. When you talk, Chicken answers out loud with Kokoro, a voice that runs on your Mac for free.") {
            VStack(spacing: 10) {
                if model.micOK {
                    StatusRow(state: .ok, title: "Microphone is on", detail: "Speech is turned into text on your Mac")
                } else {
                    StatusRow(state: .todo, title: "Microphone and speech", detail: "macOS asks twice, say OK to both") {
                        Button("Allow") { Dictation.requestAccess { _ in } }.buttonStyle(PrimaryButton())
                    }
                }
                KokoroRow(kokoro: Kokoro.shared)
            }
        }
    }

    private var tryStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            BuddyFigure(model: model.buddy, color: settings.buddyColor).frame(width: 72, height: 72)
            Text(model.triedHotkey ? "That's it" : "Try the shortcut").font(Theme.ui(24, .semibold)).foregroundStyle(Theme.text)
            Text(model.triedHotkey
                 ? "Hold it and talk, let go to send. Tap it to talk hands-free. To type instead, move the pointer onto the notch."
                 : "Press it now.")
                .font(Theme.ui(14)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ForEach(settings.hotkey.label.split(separator: " ").map(String.init), id: \.self) { k in
                    Text(k)
                        .font(.system(size: 20, weight: .medium, design: .rounded))
                        .foregroundStyle(model.triedHotkey ? Theme.ink : Theme.text)
                        .padding(.horizontal, 16)
                        .frame(minWidth: 52, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(model.triedHotkey ? Theme.text : Color.white.opacity(0.1)))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.14)))
                }
            }
            .animation(Theme.spring, value: model.triedHotkey)
            .padding(.top, 4)
        }
    }

    private func step<C: View>(_ title: String, _ text: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            BuddyFigure(model: model.buddy, color: settings.buddyColor).frame(width: 56, height: 56)
            Text(title).font(Theme.ui(24, .semibold)).foregroundStyle(Theme.text)
            Text(text).font(Theme.ui(14)).foregroundStyle(Theme.text2).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            content().padding(.top, 10)
        }
    }

    // MARK: footer

    @ViewBuilder private var footerButtons: some View {
        switch model.step {
        case .welcome:
            Button("Get started") { model.go(.claude) }.buttonStyle(PrimaryButton())
        case .claude:
            if case .ready = model.claude {
                Button("Continue") { model.go(.screen) }.buttonStyle(PrimaryButton())
            } else {
                Button("Skip for now") { model.go(.screen) }.buttonStyle(QuietButton())
            }
        case .screen:
            Button(model.screenOK ? "Continue" : "Skip for now") { model.go(.access) }
                .buttonStyle(model.screenOK ? AnyButtonStyle(PrimaryButton()) : AnyButtonStyle(QuietButton()))
        case .access:
            Button(model.accessOK ? "Continue" : "Skip for now") { model.go(.voice) }
                .buttonStyle(model.accessOK ? AnyButtonStyle(PrimaryButton()) : AnyButtonStyle(QuietButton()))
        case .voice:
            Button(model.micOK ? "Continue" : "Skip for now") { model.go(.tryIt) }
                .buttonStyle(model.micOK ? AnyButtonStyle(PrimaryButton()) : AnyButtonStyle(QuietButton()))
        case .tryIt:
            Button(model.triedHotkey ? "Finish" : "Skip") { Sound.click.play(); PermissionHelper.shared.hide(); finish() }
                .buttonStyle(model.triedHotkey ? AnyButtonStyle(PrimaryButton()) : AnyButtonStyle(QuietButton()))
        }
    }
}

private struct StatusRow<Trailing: View>: View {
    enum State { case working, ok, bad, todo }
    let state: State
    let title: String
    let detail: String
    let trailing: Trailing

    init(state: State, title: String, detail: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.state = state
        self.title = title
        self.detail = detail
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Group {
                switch state {
                case .working: LookingDots()
                case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(hex: 0x7BC59A))
                case .bad: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color(hex: 0xE5675F))
                case .todo: Image(systemName: "circle.dashed").foregroundStyle(Theme.text2)
                }
            }
            .font(.system(size: 18))
            .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.ui(13.5, .medium)).foregroundStyle(Theme.text)
                Text(detail).font(Theme.ui(12)).foregroundStyle(Theme.text2).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
        .animation(Theme.spring, value: title)
    }
}

struct PrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.ui(13, .semibold))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 16)
            .frame(height: 32)
            .background(Capsule().fill(Theme.text.opacity(configuration.isPressed ? 0.8 : 1)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Theme.quick, value: configuration.isPressed)
    }
}

struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ s: S) { make = { AnyView(s.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

private struct KokoroRow: View {
    @ObservedObject var kokoro: Kokoro
    var body: some View {
        switch kokoro.state {
        case .ready:
            StatusRow(state: .ok, title: "Kokoro voice is ready", detail: "Chicken talks back when you talk to it")
        case .downloading(let f):
            StatusRow(state: .working, title: "Downloading Kokoro, \(Int(f * 100))%", detail: "About 380 MB, one time") {
                ProgressView(value: f).progressViewStyle(.linear).frame(width: 90).tint(Theme.marker)
            }
        case .missing:
            StatusRow(state: .todo, title: "Kokoro voice", detail: "About 380 MB, downloaded once, then it works offline") {
                Button("Download") { kokoro.download() }.buttonStyle(QuietButton())
            }
        case .failed(let why):
            StatusRow(state: .bad, title: "Kokoro didn't download", detail: why) {
                Button("Retry") { kokoro.download() }.buttonStyle(QuietButton())
            }
        }
    }
}
