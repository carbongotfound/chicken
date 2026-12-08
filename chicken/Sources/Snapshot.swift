import AppKit
import SwiftUI

/// `Chicken --snapshot <dir>` renders the main views with sample content to PNGs, for checking the design without a screen.
enum Snapshot {
    static func run(_ dir: String) {
        _ = NSApplication.shared
        Glass.flat = true
        MainActor.assumeIsolated {
            let out = URL(fileURLWithPath: dir)
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            @MainActor func save<V: View>(_ view: V, _ name: String) {
                let r = ImageRenderer(content: view.padding(24).background(Color(hex: 0x56657A)).environment(\.colorScheme, .dark))
                r.scale = 2
                guard let tiff = r.nsImage?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else { return }
                try? png.write(to: out.appendingPathComponent(name + ".png"))
            }

            let brain = Brain(buddy: BuddyController(), overlay: OverlayController(), conversation: Conversation(), agents: Agents())
            let ui = BubbleUI()
            ui.open = 1
            ui.content = 1
            let bubble = { BubbleView(brain: brain, ui: ui, conversation: brain.conversation) }

            brain.phase = .ready
            save(bubble(), "1-notch-empty")
            brain.live = Turn(q: "How do I export this as a PDF", a: "")
            brain.status = "Looking at your screen"
            brain.phase = .looking
            save(bubble(), "2-notch-looking")
            brain.live = Turn(q: "How do I export this as a PDF", a: "Open the **File** menu and choose Export as PDF, then press `Save`.")
            brain.phase = .done
            save(bubble(), "3-notch-answer")
            brain.live = nil
            brain.listening = true
            brain.input = "what's this button"
            save(bubble(), "4-notch-listening")
            brain.listening = false
            brain.input = ""
            brain.needsAccessibility = true
            brain.phase = .error("Chicken wants to click and type for you, which needs Accessibility")
            save(bubble(), "5-notch-error")
            ui.open = 0.35
            ui.content = 0
            brain.phase = .ready
            save(bubble(), "6-notch-unfurling")
            ui.open = 1
            ui.content = 1
            ui.peek = true
            brain.phase = .idle
            brain.listening = true
            save(bubble(), "15-strip-listening")
            brain.listening = false
            brain.acting = true
            brain.status = "Opening Safari"
            save(bubble(), "16-strip-controlling")
            brain.acting = false
            ui.peek = false

            let m = BuddyModel()
            func faces() -> some View {
                HStack(spacing: 20) { ForEach(BuddyColor.allCases) { c in BuddyFigure(model: m, color: c).frame(width: 120, height: 120) } }
            }
            save(faces(), "7-chick-idle")
            m.mood = .talking
            m.tipAngle = 0.3
            m.look = CGSize(width: 1.2, height: 0.3)
            save(faces(), "8-chick-talking")
            m.mood = .happy
            m.tipAngle = -1.57
            m.look = .zero
            save(faces(), "9-chick-happy")
            let m2 = BuddyModel()
            m2.label = "Export button"
            save(BuddyView(model: m2), "10-chick-pointing-1x")
            let m3 = BuddyModel()
            m3.speech = "Open the **File** menu and choose Export as PDF. It's near the bottom."
            save(BuddyView(model: m3), "17-chick-speech")
            save(HStack(spacing: 16) { Callout(text: "drag this here", handwritten: true); Callout(text: "Save button") }, "18-callouts")
            save(Image(nsImage: ChickenIcon.template(size: 17)).renderingMode(.template).foregroundStyle(.white).scaleEffect(4).frame(width: 90, height: 90), "11-menu-icon")

            let board = Board.parse("""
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
            """)!
            let bm = BoardModel()
            bm.board = board
            bm.started = Date(timeIntervalSinceNow: -10)
            save(BoardView(model: bm), "12-board")

            save(MenuView(agents: brain.agents, conversation: brain.conversation, startTab: "History"), "13-menu-history")
            let setup = SetupModel()
            for st in SetupModel.Step.allCases {
                setup.step = st
                if st == .claude { setup.claude = .ready("2.1.335 (Claude Code)") }
                save(SetupView(model: setup, finish: {}), "14-setup-\(st.rawValue)")
            }
            UserDefaults.standard.removeObject(forKey: "setupStep")
        }
        print("snapshots written to \(dir)")
        exit(0)
    }
}
