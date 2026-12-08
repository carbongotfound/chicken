import AppKit

#if CHICKEN_TEST
/// Dev builds only (`-D CHICKEN_TEST`): lets a script drive Chicken (ask, draw, board, voice, real clicks)
/// so features can be checked end to end without typing. Never compiled into release builds.
enum TestHooks {
    private final class Receiver: NSObject {
        var handle: ((String) -> Void)?
        @objc func got(_ n: Notification) {
            let cmd = n.object as? String ?? ""
            DispatchQueue.main.async { self.handle?(cmd) }
        }
    }
    private static let receiver = Receiver()

    static func install(menu: MenuController, bubble: BubbleController, brain: Brain) {
        // deliver immediately: a regular app's distributed notifications are held while it isn't frontmost
        receiver.handle = { cmd in
            NSLog("Chicken test: \(cmd)")
            let arg = cmd.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
            switch cmd.split(separator: ":").first.map(String.init) ?? "" {
            case "open": brain.summon()
            case "close": brain.dismiss()
            case "ask":
                if !bubble.isVisible { brain.summon() }
                brain.input = arg
                brain.submit()
            case "draw":
                if !bubble.isVisible { brain.summon() }
                brain.toggleDrawing()
                if let s = NSScreen.main { // scribble a circle in the middle of the screen
                    let c = CGPoint(x: s.frame.midX, y: s.frame.midY)
                    brain.overlay.model.strokes = [stride(from: 0.0, through: 6.6, by: 0.2).map { CGPoint(x: c.x + cos($0) * 90, y: c.y + sin($0) * 60) }]
                }
            case "board":
                BoardController.shared.show(Board.parse("""
                [BOARD:How a request travels]
                text 40 60 26 Your Mac
                box 40 100 200 90 Browser
                arrow 250 145 400 145
                box 410 100 200 90 Server
                circle 700 145 50
                text 660 240 18 Database
                line 40 300 760 300
                text 40 350 18 Each hop adds a little time
                [/BOARD]
                """)!)
            case "boardfile": // an SVG drawing from a file, like the model would send
                if let svg = try? String(contentsOfFile: (arg as NSString).expandingTildeInPath, encoding: .utf8),
                   let b = Board.parse("[BOARD:Cartoon]" + svg + "[/BOARD]") { BoardController.shared.show(b) }
            case "helper": PermissionHelper.shared.show(arg == "screen" ? .screenRecording : .accessibility)
            case "speak": Kokoro.shared.speak(arg.isEmpty ? "Hi, I'm Chicken. It's the blue folder in the second row." : arg, buddy: brain.buddy)
            case "download": Kokoro.shared.download()
            case "listen": brain.beginDictation()
            case "stoplisten": brain.endDictation()
            case "clickstatus":
                guard let c = menu.statusCenterForTest else { return }
                Executor.click(at: c, count: 1, right: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { NSLog("Chicken test: popover shown: \(menu.popoverShownForTest)") }
            default: break
            }
        }
        DistributedNotificationCenter.default().addObserver(receiver, selector: #selector(Receiver.got(_:)), name: .init("app.chicken.test"),
                                                            object: nil, suspensionBehavior: .deliverImmediately)
    }
}
#endif
