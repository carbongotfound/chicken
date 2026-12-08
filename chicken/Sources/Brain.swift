import AppKit
import SwiftUI

enum Store {
    static let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Chicken", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// Empty folder Claude Code runs in for chat, so no project CLAUDE.md gets pulled in.
    static let chatDir: URL = {
        let d = dir.appendingPathComponent("chat", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static func load<T: Decodable>(_ name: String, as: T.Type) -> T? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T, _ name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: dir.appendingPathComponent(name), options: .atomic)
    }
}

enum Prompts {
    static let main = """
    You are Chicken, a small helper that lives next to the user's cursor on their Mac. This is one long, ongoing \
    conversation. Every message comes with fresh screenshots of their screens and says where the cursor is.

    Decide what they need:
    - A question (about the screen or anything else): answer in one to three short sentences, plain words, no preamble.
    - Something done on the Mac (open, click, type, find, change, set up): do it yourself with actions, below. \
    Don't ask before ordinary steps.

    Showing things:
    - [POINT:x,y:label:screenN] points at something. x,y are pixel coordinates in that screenshot, at the centre of \
    the element; label is one to three words. Point whenever a specific spot matters.
    - Marks, at most two per reply: [CIRCLE:x,y,r:label:screenN], [BOX:x,y,w,h:label:screenN] (x,y top-left), \
    [ARROW:x1,y1,x2,y2:screenN]. The label is optional, a few words shown next to the mark.
    - [NOTE:x,y:text:screenN] writes a short handwritten note on the screen next to a spot, up to six words. Use it \
    to name or explain something in place instead of describing where it is.
    - If the user drew an orange circle, line or scribble on a screenshot, that is what they mean by "this" or "that".
    - Teaching steps the user wants to do themselves: give only the current step, point at it, end with [NEXT].
    - When a picture explains better than words (a diagram, a flow, a comparison, a sketch, a cartoon, some maths), \
    or the user asks you to draw, draw it on your whiteboard as an SVG (always SVG: the old one-shape-per-line board \
    format is retired, even if earlier replies in this conversation used it):
    [BOARD:Short title]
    <svg viewBox="0 0 800 500"> ... </svg>
    [/BOARD]
    Draw like a friendly cartoon illustrator, never like clip-art or stick figures:
      every object is its own top-level <g>, in the order it should appear (they pop in one by one);
      flat warm colours, each shape outlined in a darker shade of its own fill, stroke-width 3 to 4, round joins and caps;
      smooth organic curves (C and Q path commands), real proportions and recognisable silhouettes, layered parts \
    (a body, then a wing over it, then details);
      a soft ground shadow under things that stand (ellipse, black, opacity 0.12) and a small light highlight on round \
    shiny things;
      faces: white eyes with dark pupils and a tiny white catchlight, a simple smile;
      diagrams: rounded boxes with pastel fills and dark outlines, curved arrows with arrowheads, short labels;
      to explain a thing, draw it and label its parts like a textbook: a thin leader line from the part to a short label;
      text: <text class="h"> for a heading at the top left, plain <text> 16 to 24 px for labels (the font is handwritten);
      the dotted paper background is already there: no backdrop rect, no scripts, no images, about 60 elements at most.
    Keep the bubble text to one line when you draw.

    Doing things on the Mac:
    Each turn write one short sentence saying what you're doing, then one to four actions, then stop. You get a new \
    screenshot to check the result, then continue.
    [CLICK:x,y:screenN]  [DOUBLECLICK:x,y:screenN]  [RIGHTCLICK:x,y:screenN]
    [TYPE:text] types into whatever has focus, so click the field first
    [KEY:combo] like return, tab, escape, cmd+l, cmd+shift+t, down
    [SCROLL:x,y,amount:screenN] positive scrolls down
    [OPEN:App Name]  [OPENURL:https://...]  [WAIT:seconds] up to 5
    Prefer the keyboard and [OPEN] over clicking around. When the task is finished write [DONE] and one line on what \
    you did. Stop and write [ASK] with a short question instead of acting when the next step would send a message, \
    buy, pay, post, delete or change an account setting, or needs a password, code or card number. Never type those.
    You can use WebSearch and WebFetch when the answer needs current or outside information (news, prices, scores, \
    weather, docs, anything you aren't sure of). Search without announcing it first. You have no other tools.
    """

    static let agent = """
    You are a background agent started from Chicken, a Mac helper. The user typed this task into a quick box and went \
    back to work, so don't ask questions: make sensible choices and finish the job. Put any files you create in the \
    current folder. If a screenshot is attached it shows what was on their screen when they asked; use it only if \
    the task refers to it. When you're done, reply with a short summary of what you did and the names of any files.
    """
}

struct Turn: Codable, Equatable, Identifiable {
    var id = UUID()
    var q: String
    var a: String
    var date = Date()
    var notes: [String]? = nil   // what Chicken did along the way ("Searched the web"); optional so old saves still load
}

/// The one ongoing conversation, kept on disk. It's never cleared; Claude Code compacts its own side as it grows.
final class Conversation: ObservableObject {
    @Published private(set) var turns: [Turn]
    var sessionID: String? {
        get { UserDefaults.standard.string(forKey: "sessionID") }
        set { UserDefaults.standard.set(newValue, forKey: "sessionID") }
    }

    init() { turns = Store.load("conversation.json", as: [Turn].self) ?? [] }

    func append(_ t: Turn) {
        turns.append(t)
        Store.save(turns, "conversation.json")
    }
}

/// One brain for everything: it looks at the screen, answers, points, draws, or drives the Mac when the task calls for it.
final class Brain: ObservableObject {
    enum Phase: Equatable { case idle, ready, looking, answering, done, error(String) }

    @Published var phase = Phase.idle
    @Published var input = ""
    @Published var live: Turn?           // the exchange in progress
    @Published var status: String?       // what's happening while there's no answer text yet
    @Published var step = 0
    @Published var hasNext = false
    @Published var notice: String?
    @Published var needsPermission = false
    @Published var needsAccessibility = false
    @Published var acting = false        // Chicken is driving the Mac right now
    @Published var listening = false
    @Published var drawing = false

    let buddy: BuddyController
    let overlay: OverlayController
    let conversation: Conversation
    let agents: Agents
    let dictation = Dictation()
    let gestures = Gestures()
    @Published private(set) var activity: [String] = []
    weak var bubble: BubbleController?

    private var run: ClaudeRun?
    private var shots: [Shot] = []
    private var applied = 0
    private var pointed = false
    private var task = ""            // what the user asked, kept across the look-act rounds
    private var rounds = 0
    private var askedForScreen = false  // the Screen Recording helper shows once per launch, not on every question
    private var spoken = false       // this turn came from dictation, so answer out loud
    private var retriedFresh = false
    private(set) var executing = false
    static let maxRounds = 30

    init(buddy: BuddyController, overlay: OverlayController, conversation: Conversation, agents: Agents) {
        self.buddy = buddy
        self.overlay = overlay
        self.conversation = conversation
        self.agents = agents
        dictation.onText = { [weak self] text in
            guard let self else { return }
            self.input = text
            if self.listening && self.bubble?.isVisible != true { self.buddy.speak(text, hold: true) }
        }
        gestures.paused = { [weak self] in self.map { $0.acting || $0.executing || $0.overlay.model.drawing } ?? true }
        gestures.onLoop = { [weak self] loop in self?.overlay.addStroke(Gestures.circle(around: loop)) }
        gestures.onTrail = { [weak self] trail in self?.overlay.setTrail(trail) }
    }

    /// The bubble is folded, so answers show in the chick's speech bubble instead.
    private var answersAtCursor: Bool { bubble?.isVisible != true }

    var busy: Bool { phase == .looking || phase == .answering || acting }

    // MARK: entry points

    func summon() {
        guard let bubble else { return }
        NSLog("Chicken: shortcut (bubble visible: \(bubble.isVisible), key: \(bubble.isKey))")
        if acting { dismiss(); return } // the shortcut doubles as a stop button while Chicken drives the Mac
        if bubble.isVisible {
            if bubble.isKey && !busy { dismiss() } else { bubble.focus() }
            return
        }
        open()
    }

    func open(focus: Bool = true) {
        guard let bubble else { return }
        notice = nil
        if !busy { phase = .ready; status = nil; needsPermission = false; needsAccessibility = false }
        buddy.engaged = true
        if !listening { buddy.speak(nil) } // the full thread is about to show it
        bubble.show(focus: focus)
    }

    func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        NSLog("Chicken: submit (\(text.count) chars)")
        if text.isEmpty {
            if hasNext && !busy { input = ""; begin("Done. Next step?", shown: "Next step") }
            return
        }
        input = ""
        if let job = Self.agentTask(text) {
            agents.start(job)
            notice = "Agent started. Follow it from the menu bar"
            buddy.setMood(.happy)
            Sound.done.play()
            return
        }
        Sound.send.play()
        task = text
        rounds = 0
        step = 0
        retriedFresh = false
        begin(text, shown: text)
    }

    func dismiss() {
        run?.cancel()
        run = nil
        stopActing()
        if listening { dictation.cancel(); listening = false; gestures.trailing = false; overlay.setTrail([]) }
        buddy.speak(nil)
        if drawing { drawing = false; overlay.setDrawing(false) }
        Kokoro.shared.stop()
        bubble?.hide()
        overlay.clear()
        buddy.home()
        buddy.setMood(.idle)
        buddy.say(nil)
        buddy.engaged = false
        live = nil
        phase = .idle
    }

    /// The user clicked somewhere else: they're following the pointer, so tidy up the marks.
    func userClicked() {
        guard !drawing, overlay.hasMarks || buddy.isParked else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.overlay.clear()
            self?.buddy.home()
        }
    }

    func toggleDrawing() {
        drawing.toggle()
        overlay.setDrawing(drawing)
        Sound.click.play()
        bubble?.focus()
    }

    // MARK: dictation

    func beginDictation() {
        guard !listening else { return }
        guard Dictation.authorized else {
            open()
            Dictation.requestAccess { [weak self] ok in
                if !ok { self?.fail("Chicken needs Microphone and Speech Recognition to hear you. Turn them on in System Settings > Privacy & Security") }
            }
            return
        }
        if acting { dismiss() }
        Kokoro.shared.stop()
        input = ""
        do {
            try dictation.start()
            listening = true
            gestures.trailing = true
            Sound.listen.play()
            buddy.setMood(.looking)
            if answersAtCursor { buddy.speak("…", hold: true) }
        } catch {
            fail("Couldn't start listening: \(error.localizedDescription)")
        }
    }

    func endDictation() {
        guard listening else { return }
        listening = false
        dictation.stop()
        gestures.trailing = false   // the trail stays up until the screenshot takes it
        Sound.listenEnd.play()
        buddy.setMood(.idle)
        // the last words land a moment after the mic stops
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            guard !self.input.trimmingCharacters(in: .whitespaces).isEmpty else {
                self.buddy.speak(nil)
                self.overlay.setTrail([])
                self.overlay.model.strokes.removeAll()
                return
            }
            self.spoken = true
            self.submit()
        }
    }

    /// Esc while listening: throw it away.
    func cancelDictation() {
        guard listening else { return }
        listening = false
        dictation.cancel()
        gestures.trailing = false
        overlay.setTrail([])
        overlay.model.strokes.removeAll()
        input = ""
        buddy.speak(nil)
        buddy.setMood(.idle)
        Sound.close.play()
    }

    static func agentTask(_ text: String) -> String? {
        let lower = text.lowercased()
        for prefix in ["agent:", "agent "] where lower.hasPrefix(prefix) {
            let job = text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            return job.isEmpty ? nil : job
        }
        return nil
    }

    // MARK: a round: look, ask, then answer or act

    private func begin(_ message: String, shown: String) {
        run?.cancel()
        rounds += 1
        if live == nil || rounds == 1 { live = Turn(q: shown, a: ""); activity = [] }
        notice = nil
        needsPermission = false
        needsAccessibility = false
        hasNext = false
        applied = 0
        pointed = false
        status = "Looking at your screen"
        phase = .looking
        if answersAtCursor && rounds == 1 { buddy.speak(nil) }
        let strokes = overlay.model.strokes + (overlay.model.trail.count > 1 ? [overlay.model.trail] : [])
        overlay.model.strokes.removeAll()   // used once, for this question's screenshot
        overlay.setTrail([])
        if drawing { drawing = false; overlay.setDrawing(false) }
        overlay.clearMarks()
        buddy.home()
        buddy.setMood(.looking)

        Task { @MainActor in
            var blind = false
            do {
                shots = try await Capture.all(strokes: strokes)
            } catch {
                needsPermission = true
                if !askedForScreen { askedForScreen = true; PermissionHelper.shared.show(.screenRecording) }
                // driving the Mac needs to see it; a plain question (or a drawing, or a search) doesn't
                guard rounds == 1 else { fail(CaptureError.noPermission.localizedDescription); return }
                shots = []
                blind = true
            }
            guard phase == .looking else { return } // dismissed while capturing
            var text = blind ? "No screenshots this time: Screen Recording is turned off for Chicken, so you can't see the screen. "
                + "Answer without it. If the request really needs the screen, say in one line that Chicken needs Screen Recording."
                : Capture.describe(shots)
            if !strokes.isEmpty { text += "\nWhile talking, the user circled something on the screenshot in orange to show what they mean." }
            text += "\n\n" + message
            var args = ["--model", Settings.shared.chatModel.rawValue, "--append-system-prompt", Prompts.main,
                        "--max-turns", "6", "--strict-mcp-config",
                        "--tools", "WebSearch,WebFetch", "--allowedTools", "WebSearch,WebFetch"]
            if let sid = conversation.sessionID { args += ["--resume", sid] }
            let run = ClaudeRun(args: args, cwd: Store.chatDir, message: text, images: shots.map(\.jpeg))
            run.onText = { [weak self] raw in self?.stream(raw) }
            run.onTool = { [weak self] name in
                guard let self else { return }
                self.status = name.contains("Fetch") ? "Reading" : "Searching"
                self.note(name.contains("Fetch") ? "Read a page" : "Searched the web")
                self.buddy.say(name.contains("Fetch") ? "Reading the page" : "Searching the web", for: 2.5)
            }
            run.onFinish = { [weak self, weak run] result in self?.finished(result, run: run, message: message, shown: shown) }
            self.run = run
            run.start()
        }
    }

    private func stream(_ raw: String) {
        let marks = Tags.parse(raw).marks
        live?.a = ActTags.parse(raw).text
        if phase == .looking { phase = .answering; status = nil; buddy.setMood(.talking) }
        if answersAtCursor, !acting, let a = live?.a, !a.isEmpty { buddy.speak(a, hold: true) }
        if marks.count > applied {
            marks[applied...].forEach(apply)
            applied = marks.count
        }
    }

    private func finished(_ result: Result<String, Error>, run: ClaudeRun?, message: String, shown: String) {
        self.run = nil
        if let sid = run?.sessionID { conversation.sessionID = sid }
        switch result {
        case .failure(let error):
            if error is CancellationError { return }
            // the saved session can go missing (Claude Code data cleared): start a fresh one once
            if !retriedFresh, conversation.sessionID != nil, error.localizedDescription.lowercased().contains("conversation") {
                retriedFresh = true
                conversation.sessionID = nil
                rounds -= 1
                begin(message, shown: shown)
                return
            }
            fail(error.localizedDescription)
        case .success(let raw):
            stream(raw)
            let tags = Tags.parse(raw)
            let act = ActTags.parse(raw)
            live?.a = act.text
            if let board = Board.parse(raw) {
                BoardController.shared.show(board); note("Drew on the whiteboard")
                // an old-format board means the resumed session keeps copying old replies: start the next one fresh
                if board.svg == nil { conversation.sessionID = nil }
            }
            NSLog("Chicken: answered (\(act.text.count) chars, \(tags.marks.count) marks, \(act.actions.count) actions)")
            let wantsToAct = !act.actions.isEmpty && !act.done && !act.ask && rounds < Self.maxRounds
            if wantsToAct {
                guard Executor.trusted else {
                    needsAccessibility = true
                    PermissionHelper.shared.show(.accessibility)
                    fail("Chicken wants to click and type for you, which needs Accessibility. Drag Chicken into the list that just opened, then ask again")
                    return
                }
                startActing()
                perform(act.actions)
                return
            }
            hasNext = tags.hasNext
            if hasNext || step > 0 { step += 1 }
            let wasActing = acting
            stopActing()
            // said out loud: the words show as captions at the bottom instead of a bubble by the chick
            let voiced = spoken && Settings.shared.talkBack && Kokoro.shared.state == .ready
            if answersAtCursor { buddy.speak(act.text.isEmpty || voiced ? nil : act.text) }
            if !act.text.isEmpty {
                conversation.append(Turn(q: task.isEmpty ? shown : task, a: act.text, notes: activity.isEmpty ? nil : activity))
                live = nil // now part of the saved thread
            }
            phase = .done
            buddy.setMood(pointed ? .idle : .happy)
            if wasActing && !act.ask { Sound.done.play() } else if !pointed { Sound.answer.play() }
            if spoken && Settings.shared.talkBack { Kokoro.shared.speak(act.text, buddy: buddy) }
            spoken = false
        }
    }

    private func fail(_ message: String) {
        NSLog("Chicken: failed: \(message)")
        stopActing()
        spoken = false
        phase = .error(message)
        buddy.setMood(.idle)
        buddy.speak(nil)
        if bubble?.isVisible != true { bubble?.show(focus: false) } // errors need the full bubble
        Sound.error.play()
    }

    // MARK: computer use

    private func startActing() {
        guard !acting else { return }
        acting = true
        bubble?.setPassive(true)
    }

    private func stopActing() {
        guard acting else { return }
        acting = false
        executing = false
        status = nil
        buddy.home()
    }

    /// One line of what Chicken did during this answer, shown above the reply.
    private func note(_ line: String) { if !activity.contains(line) { activity.append(line) } }

    private func perform(_ actions: [Action]) {
        note("Used your Mac")
        phase = .answering
        step = rounds
        Task { @MainActor in
            for action in actions {
                guard acting else { return }
                executing = true
                switch action {
                case let .click(x, y, screen, count, right):
                    guard let p = globalPoint(x, y, screen) else { continue }
                    status = right ? "Right-clicking" : count > 1 ? "Double-clicking" : "Clicking"
                    let flight = buddy.point(at: p, label: "")
                    try? await Task.sleep(nanoseconds: UInt64((flight + 0.08) * 1e9))
                    guard acting else { return }
                    Sound.click.play()
                    Executor.click(at: p, count: count, right: right)
                case let .type(text):
                    status = "Typing"
                    Executor.type(text)
                case let .key(combo):
                    status = "Pressing \(combo)"
                    Executor.key(combo)
                case let .scroll(x, y, amount, screen):
                    guard let p = globalPoint(x, y, screen) else { continue }
                    status = "Scrolling"
                    Executor.scroll(at: p, amount: amount)
                case let .open(app):
                    status = "Opening \(app)"
                    Executor.open(app: app)
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                case let .openURL(url):
                    status = "Opening the page"
                    Executor.open(url: url)
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                case let .wait(seconds):
                    status = "Waiting"
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                }
                executing = false
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            executing = false
            guard acting else { return }
            try? await Task.sleep(nanoseconds: 500_000_000) // let the UI settle before the next look
            begin("Done. Here is the screen now. Keep going with: \(task)", shown: task)
        }
    }

    private func globalPoint(_ x: Double, _ y: Double, _ screen: Int) -> CGPoint? {
        guard let shot = shots.first(where: { $0.index == screen }) ?? shots.first else { return nil }
        return Tags.toGlobal(x, y, pixelSize: shot.pixelSize, frame: shot.frame)
    }

    private func apply(_ mark: Mark) {
        guard let shot = shots.first(where: { $0.index == mark.screen }) ?? shots.first else { return }
        let g = { (x: Double, y: Double) in Tags.toGlobal(x, y, pixelSize: shot.pixelSize, frame: shot.frame) }
        let scale = shot.frame.width / shot.pixelSize.width
        switch mark {
        case let .point(x, y, label, _):
            if !pointed { pointed = true; buddy.point(at: g(x, y), label: label) }
            else { overlay.add(.dot(at: g(x, y), label: label)) }
        case let .circle(x, y, r, label, _):
            overlay.add(.circle(center: g(x, y), r: r * scale, label: label))
        case let .note(x, y, text, _):
            overlay.add(.note(at: g(x, y), text: text))
        case let .box(x, y, w, h, label, _):
            let a = g(x, y), b = g(x + w, y + h)
            overlay.add(.box(rect: CGRect(x: a.x, y: b.y, width: b.x - a.x, height: a.y - b.y), label: label))
        case let .arrow(x1, y1, x2, y2, _):
            overlay.add(.arrow(from: g(x1, y1), to: g(x2, y2)))
        }
    }
}
