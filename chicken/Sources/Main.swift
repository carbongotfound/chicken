import AppKit

@main
struct ChickenMain {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--selftest") { SelfTest.run() }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count { Snapshot.run(args[i + 1]) }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular) // a real app: Dock icon, Cmd-Tab, Quit from the Dock
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var buddy: BuddyController!
    private var overlay: OverlayController!
    private var brain: Brain!
    private var bubble: BubbleController!
    private var menu: MenuController!
    private var agents: Agents!
    private var conversation: Conversation!
    private let hotkey = Hotkey()
    private var held = false
    private var pressedAt = 0.0
    private var handsFree = false    // a quick tap keeps listening until the next tap
    private var clickMonitor: Any?
    private var keyMonitor: Any?
    private var setup: SetupController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
            NSApp.terminate(nil) // already running
            return
        }
        DispatchQueue.global(qos: .utility).async { _ = ClaudeCLI.path } // find claude early, off the main thread

        retireNib()
        conversation = Conversation()
        agents = Agents()
        overlay = OverlayController()
        buddy = BuddyController()
        brain = Brain(buddy: buddy, overlay: overlay, conversation: conversation, agents: agents)
        bubble = BubbleController(brain: brain)
        brain.bubble = bubble
        menu = MenuController(brain: brain, agents: agents, conversation: conversation)
        menu.onClick = { [weak self] in self?.bubble.toggleMenu() }
        _ = Kokoro.shared   // checks the voice, and fetches it if it needs updating

        let settings = Settings.shared
        // The shortcut is for talking: hold it and talk, let go to send. A quick tap listens hands-free
        // until the next tap. The bubble itself opens from the notch. While Chicken drives the Mac it stops it.
        Hotkey.onPress = { [weak self] in
            guard let self, !self.held else { return } // key repeat
            self.held = true
            if self.setup?.consumeHotkey() == true { return }
            if self.brain.acting { self.brain.dismiss(); return }
            if self.brain.listening {
                self.handsFree = false
                self.brain.endDictation()
                return
            }
            self.pressedAt = CACurrentMediaTime()
            self.brain.beginDictation()
        }
        Hotkey.onRelease = { [weak self] in
            guard let self, self.held else { return }
            self.held = false
            guard self.brain.listening, self.pressedAt > 0 else { return }
            if CACurrentMediaTime() - self.pressedAt > 0.35 { self.brain.endDictation() } else { self.handsFree = true }
            self.pressedAt = 0
        }
        hotkey.register(settings.hotkey)
        settings.onHotkeyChange = { [weak self] in self?.hotkey.register(Settings.shared.hotkey) }

        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let brain = self?.brain, !brain.executing else { return }
            brain.userClicked()
        }
        // Esc anywhere stops Chicken while it drives the Mac (global key monitoring works once Accessibility is allowed)
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard e.keyCode == 53, let brain = self?.brain, !brain.executing else { return }
            if brain.listening { brain.cancelDictation() } else if brain.acting { brain.dismiss() }
        }
        brain.gestures.start()
        NSApp.mainMenu = Self.makeMenu()

        NotificationCenter.default.addObserver(forName: .chickenRunSetup, object: nil, queue: .main) { [weak self] _ in
            UserDefaults.standard.set(false, forKey: "setupDone")
            self?.runSetup()
        }
        if SetupController.needed { runSetup() }
        #if CHICKEN_TEST
        TestHooks.install(menu: menu, bubble: bubble, brain: brain)
        #endif
        #if CHICKEN_TEST
        DistributedNotificationCenter.default().addObserver(forName: .chickenOpenMenu, object: nil, queue: .main) { _ in
            NotificationCenter.default.post(name: .chickenOpenMenu, object: nil)
        }
        #endif
    }

    /// Clicking the Dock icon opens the bubble.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if setup == nil { brain.open() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        Kokoro.shared.stop()
        if brain?.listening == true { brain.cancelDictation() }
    }

    /// The menu bar while Chicken is the active app: About, Settings, Quit, and an Edit menu so copy and paste work in the bubble.
    private static func makeMenu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle: "About Chicken", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(AppDelegate.openSettings), keyEquivalent: ",")
        app.addItem(settings)
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Chicken", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Chicken", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem()
        appItem.submenu = app
        main.addItem(appItem)

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }

    @objc func openSettings() {
        NotificationCenter.default.post(name: .chickenOpenMenu, object: nil)
    }

    /// Chicken replaces Nib: stop it so they don't fight over the shortcut, and move it to the Trash (recoverable).
    private func retireNib() {
        NSRunningApplication.runningApplications(withBundleIdentifier: "app.nib.Nib").forEach { $0.terminate() }
        for dir in ["/Applications", NSHomeDirectory() + "/Applications"] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("Nib.app")
            if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.recycle([url]) { _, _ in } }
        }
    }

    private func runSetup() {
        let s = SetupController()
        s.onFinish = { [weak self] in
            self?.setup = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self?.buddy.setMood(.happy)
                self?.buddy.speak("Hover the notch to open me, or hold \(Settings.shared.hotkey.label) and just talk")
            }
        }
        setup = s
        s.show()
    }
}

enum SelfTest {
    static func run() {
        // tags
        var p = Tags.parse("Click Export [POINT:120,48:Export button:screen2] at the top. [NEXT]")
        precondition(p.text == "Click Export at the top.", p.text)
        precondition(p.marks == [.point(x: 120, y: 48, label: "Export button", screen: 2)])
        precondition(p.hasNext)

        p = Tags.parse("Here [CIRCLE:10,20,30:screen1] and [BOX:1,2,3,4:Area] then [ARROW:0,0,5,5:screen3]")
        precondition(p.marks == [.circle(x: 10, y: 20, r: 30, label: "", screen: 1), .box(x: 1, y: 2, w: 3, h: 4, label: "Area", screen: 1),
                           .arrow(x1: 0, y1: 0, x2: 5, y2: 5, screen: 3)], "\(p.marks)")
        precondition(!p.hasNext)

        // half-written tags are hidden while streaming, normal brackets are not
        precondition(Tags.parse("Open the menu [POI").text == "Open the menu")
        precondition(Tags.parse("Open the menu [POINT:12,3").text == "Open the menu")
        precondition(Tags.parse("Open the menu [").text == "Open the menu")
        precondition(Tags.parse("See [1] for more").text == "See [1] for more")
        precondition(Tags.parse("Use [brackets").text == "Use [brackets")
        precondition(Tags.parse("[POINT:bad]").marks.isEmpty)

        // coordinates: a 1440x900 screen captured at 1440x900 sitting right of the main one
        let frame = CGRect(x: 1512, y: 0, width: 1440, height: 900)
        let g = Tags.toGlobal(100, 50, pixelSize: CGSize(width: 1440, height: 900), frame: frame)
        precondition(g == CGPoint(x: 1612, y: 850), "\(g)")
        let back = Tags.toImage(g, pixelSize: CGSize(width: 1440, height: 900), frame: frame)
        precondition(back == CGPoint(x: 100, y: 50), "\(back)")
        // a retina screen downscaled to 1568 wide still maps to the right point
        let big = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let g2 = Tags.toGlobal(784, 0, pixelSize: CGSize(width: 1568, height: 1014), frame: big)
        precondition(abs(g2.x - 864) < 0.01 && abs(g2.y - 1117) < 0.01, "\(g2)")

        // agent prefix
        precondition(Brain.agentTask("agent: research mics") == "research mics")
        precondition(Brain.agentTask("Agent make a script") == "make a script")
        precondition(Brain.agentTask("agentic stuff") == nil)
        precondition(Brain.agentTask("agent:") == nil)

        precondition(abs(BuddyController.nearestAngle(3.0, to: -3.0) - (3.0 - 2 * .pi)) < 1e-9)

        // computer use actions
        let a = ActTags.parse("Opening Safari. [OPEN:Safari] [CLICK:10,20:screen2] [TYPE:hello: world] [KEY:Cmd+L] [SCROLL:5,6,3] [DOUBLECLICK:1,2] [DONE]")
        precondition(a.actions == [.open("Safari"), .click(x: 10, y: 20, screen: 2, count: 1, right: false), .type("hello: world"),
                                   .key("cmd+l"), .scroll(x: 5, y: 6, amount: 3, screen: 1), .click(x: 1, y: 2, screen: 1, count: 2, right: false)], "\(a.actions)")
        precondition(a.done && !a.ask && a.text == "Opening Safari.", a.text)
        precondition(ActTags.parse("Should I send it? [ASK]").ask)
        precondition(ActTags.parse("Clicking [CLI").text == "Clicking")
        precondition(Executor.keyCodes["return"] == 36 && Executor.keyCodes["f5"] == 96)

        // labelled marks and notes
        p = Tags.parse("See [CIRCLE:5,6,7:Save button:screen2] and [NOTE:40,50:drag here:screen1] ok")
        precondition(p.marks == [.circle(x: 5, y: 6, r: 7, label: "Save button", screen: 2), .note(x: 40, y: 50, text: "drag here", screen: 1)], "\(p.marks)")
        precondition(p.text == "See and ok", p.text)

        // dictation keeps what was said before a pause
        precondition(Dictation.restarted(from: "open the settings", to: "and then"))
        precondition(!Dictation.restarted(from: "open the", to: "open the settings"))
        precondition(!Dictation.restarted(from: "open the settings app", to: "open the setting"))

        // cursor loops count as circling, straight swipes don't
        var loop = LoopDetector(), found: [CGPoint]?
        for i in 0...60 where found == nil { let a = Double(i) / 60 * 2.2 * .pi; found = loop.add(CGPoint(x: 500 + cos(a) * 80, y: 400 + sin(a) * 60), at: Double(i) / 60) }
        precondition(found != nil, "circle not detected")
        var line = LoopDetector(), none: [CGPoint]?
        for i in 0...60 where none == nil { none = line.add(CGPoint(x: 100 + Double(i) * 10, y: 300), at: Double(i) / 60) }
        for i in 0...60 where none == nil { none = line.add(CGPoint(x: 700 - Double(i) * 10, y: 302), at: 1 + Double(i) / 60) }
        precondition(none == nil, "a back and forth swipe isn't a circle")

        // old line boards become SVG on the same paper
        let legacy = Board.svg(from: [.circle(x: 10, y: 20, r: 5), .text(x: 1, y: 2, size: 20, "a < b")])
        precondition(legacy.hasPrefix("<svg") && legacy.contains("<circle") && legacy.contains("a &lt; b"), legacy)

        // whiteboard SVG: shown with scripts, handlers and outside links stripped
        let svgBoard = Board.parse(##"x [BOARD:Cat]<svg><g onclick="x()"><script>alert(1)</script><path d="M0 0"/><use href="https://evil.test/x.svg"/><use href="#a"/></g></svg>[/BOARD] y"##)
        let art = svgBoard?.svg ?? ""
        precondition(svgBoard?.title == "Cat" && art.contains("viewBox") && !art.contains("script") && !art.contains("onclick")
                     && !art.contains("evil") && art.contains(##"href="#a""##), art)

        // whiteboard
        let b = Board.parse("Here you go [BOARD:Flow]\ntext 10 20 18 Hello there\nbox 1 2 3 4 A box\narrow 0 0 5 5\nnonsense\n[/BOARD] done")
        precondition(b?.title == "Flow" && b?.items.count == 3, "\(String(describing: b))")
        precondition(b?.items.first == .text(x: 10, y: 20, size: 18, "Hello there"))
        precondition(Tags.parse("Here you go [BOARD:Flow]\ntext 1 2 3 x\n[/BOARD] done").text == "Here you go done")
        precondition(Tags.parse("Drawing it [BOARD:Fl").text == "Drawing it")
        precondition(Board.parse("no board here") == nil)

        // what gets spoken
        precondition(Kokoro.sentences("Hi. Open the File menu and pick Export as PDF. Then press Save.") ==
                     ["Hi. Open the File menu and pick Export as PDF.", "Then press Save."], "\(Kokoro.sentences("Hi. Open the File menu and pick Export as PDF. Then press Save."))")
        precondition(Kokoro.speakable("**Hi** `x` [a](http://b)") == "Hi x a", Kokoro.speakable("**Hi** `x` [a](http://b)"))

        print("selftest ok")
        exit(0)
    }
}
