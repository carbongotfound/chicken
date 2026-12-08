import AppKit
import AVFoundation
import Speech

/// Hold-to-talk dictation with Apple's speech recognizer, on-device when the Mac supports it.
final class Dictation {
    var onText: ((String) -> Void)?
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var committed = ""   // words from before a pause
    private var partial = ""     // the segment being heard now

    static var authorized: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    static func requestAccess(_ done: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { speech in
            AVCaptureDevice.requestAccess(for: .audio) { mic in
                DispatchQueue.main.async { done(speech == .authorized && mic) }
            }
        }
    }

    func start() throws {
        guard let recognizer, recognizer.isAvailable else {
            throw NSError(domain: "Chicken", code: 1, userInfo: [NSLocalizedDescriptionKey: "Speech recognition isn't available right now"])
        }
        task?.cancel()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        req.taskHint = .dictation
        committed = ""
        partial = ""
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in req.append(buffer) }
        engine.prepare()
        try engine.start()
        request = req
        task = recognizer.recognitionTask(with: req) { [weak self] result, _ in
            guard let result else { return }
            let text = result.bestTranscription.formattedString
            DispatchQueue.main.async { self?.heard(text, final: result.isFinal) }
        }
    }

    /// On-device recognition starts its text over after a pause; stitch the pieces back together.
    private func heard(_ text: String, final: Bool) {
        if final {
            committed = Self.join(committed, text)
            partial = ""
        } else {
            if !partial.isEmpty && Self.restarted(from: partial, to: text) { committed = Self.join(committed, partial) }
            partial = text
        }
        onText?(Self.join(committed, partial))
    }

    static func join(_ a: String, _ b: String) -> String {
        a.isEmpty ? b : b.isEmpty ? a : a + " " + b
    }

    /// True when the new partial result is a fresh segment rather than a revision of the old one.
    static func restarted(from old: String, to new: String) -> Bool {
        let o = old.lowercased().split(separator: " "), n = new.lowercased().split(separator: " ")
        guard let of = o.first, let nf = n.first else { return false }
        return (nf != of && n.count <= o.count) || n.count + 2 < o.count
    }

    /// Stops the mic; the recognizer still delivers its final words a moment later.
    func stop() {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        request = nil
    }

    func cancel() {
        stop()
        task?.cancel()
        task = nil
    }
}

/// Kokoro text-to-speech, running locally through sherpa-onnx. Downloaded once (about 380 MB), free after that.
/// Uses the full-precision Kokoro v1.0 model: the smaller int8 one sounds noticeably flatter.
final class Kokoro: ObservableObject {
    static let shared = Kokoro()
    enum State: Equatable { case missing, downloading(Double), ready, failed(String) }

    @Published private(set) var state = State.missing
    struct Voice: Identifiable { let id: Int; let name: String }
    // speaker ids in kokoro-multi-lang-v1_0; Heart is the most natural of them
    static let voices = [Voice(id: 3, name: "Heart"), Voice(id: 2, name: "Bella"), Voice(id: 6, name: "Nicole"),
                         Voice(id: 21, name: "Emma (British)"), Voice(id: 16, name: "Michael"), Voice(id: 26, name: "George (British)")]

    private static let engineURL = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.13.7/sherpa-onnx-v1.13.7-osx-universal2-shared.tar.bz2")!
    private static let modelURL = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-multi-lang-v1_0.tar.bz2")!
    private let dir = Store.dir.appendingPathComponent("voice", isDirectory: true)
    private var bin: URL { dir.appendingPathComponent("sherpa-onnx-v1.13.7-osx-universal2-shared/bin/sherpa-onnx-offline-tts") }
    private var model: URL { dir.appendingPathComponent("kokoro-multi-lang-v1_0") }
    private var process: Process?
    private var player: AVAudioPlayer?
    private var progressTimer: Timer?
    private weak var buddy: BuddyController?
    private var generation = 0
    private var queue: [(file: URL, text: String)] = []   // sentences synthesized and waiting their turn
    private var synthDone = false

    private init() {
        refresh()
        // the voice changed to a better model: if the old one was installed, fetch the new one without asking again
        if state == .missing, Settings.shared.talkBack, FileManager.default.isExecutableFile(atPath: bin.path) { download() }
    }

    private var log: URL { dir.appendingPathComponent("voice.log") }

    /// Voice problems go to the log (and stdout), since nothing on screen shows a failed sentence.
    private func note(_ message: String) {
        print("Chicken voice: \(message)")
        let line = Data("\(Date()) \(message)\n".utf8)
        if let h = try? FileHandle(forWritingTo: log) { h.seekToEndOfFile(); h.write(line); try? h.close() }
        else { try? line.write(to: log) }
    }

    func refresh() {
        let fm = FileManager.default
        if fm.isExecutableFile(atPath: bin.path), fm.fileExists(atPath: model.appendingPathComponent("model.onnx").path) { state = .ready }
        else if state == .ready { state = .missing }
    }

    // MARK: download

    func download() {
        if case .downloading = state { return }
        state = .downloading(0)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // the old int8 voice is replaced by the better one
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("kokoro-int8-multi-lang-v1_1"))
        let getModel = { [weak self] in
            guard let self else { return }
            self.fetch(Self.modelURL, weight: (0.12, 0.88)) { ok in
                guard ok else { return }
                self.refresh()
                if self.state != .ready { self.state = .failed("The voice files didn't unpack. Try again") }
            }
        }
        if FileManager.default.isExecutableFile(atPath: bin.path) { getModel(); return }
        fetch(Self.engineURL, weight: (0, 0.12)) { ok in if ok { getModel() } }
    }

    /// Downloads and unpacks one archive into the voice folder. `weight` maps its progress into the overall bar.
    private func fetch(_ url: URL, weight: (Double, Double), done: @escaping (Bool) -> Void) {
        let task = URLSession.shared.downloadTask(with: url) { [weak self] file, response, error in
            guard let self else { return }
            guard let file, error == nil, (response as? HTTPURLResponse)?.statusCode == 200 else {
                DispatchQueue.main.async { self.progressTimer?.invalidate(); self.state = .failed("Download failed: \(error?.localizedDescription ?? "server error")"); done(false) }
                return
            }
            let tar = Process()
            tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tar.arguments = ["-xjf", file.path, "-C", self.dir.path]
            try? tar.run()
            tar.waitUntilExit()
            DispatchQueue.main.async {
                self.progressTimer?.invalidate()
                guard tar.terminationStatus == 0 else { self.state = .failed("Couldn't unpack \(url.lastPathComponent)"); done(false); return }
                done(true)
            }
        }
        progressTimer?.invalidate()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.state = .downloading(weight.0 + weight.1 * task.progress.fractionCompleted)
        }
        task.resume()
    }

    // MARK: speaking

    /// Speaks sentence by sentence: the first one starts playing while the rest are still being made,
    /// and each sentence gets its own natural intonation instead of one long flat run.
    func speak(_ text: String, buddy: BuddyController?) {
        guard state == .ready else {
            note("not ready (\(state)), skipping speech")
            if state == .missing { download() }
            return
        }
        stop()
        let parts = Self.sentences(Self.speakable(text))
        guard !parts.isEmpty else { return }
        self.buddy = buddy
        generation += 1
        synth(parts, index: 0, generation: generation)
    }

    private func synth(_ parts: [String], index: Int, generation gen: Int) {
        guard gen == generation else { return }
        guard index < parts.count else { synthDone = true; finishIfDone(); return }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("chicken-say-\(UUID().uuidString).wav")
        let p = Process()
        p.executableURL = bin
        p.arguments = ["--kokoro-model=\(model.path)/model.onnx", "--kokoro-voices=\(model.path)/voices.bin",
                       "--kokoro-tokens=\(model.path)/tokens.txt", "--kokoro-data-dir=\(model.path)/espeak-ng-data",
                       "--kokoro-lexicon=\(model.path)/lexicon-us-en.txt", "--debug=0",
                       "--num-threads=4", "--sid=\(Settings.shared.voiceID)", "--output-filename=\(out.path)", parts[index]]
        let errURL = out.appendingPathExtension("err")
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        p.standardOutput = FileHandle.nullDevice
        p.standardError = (try? FileHandle(forWritingTo: errURL)) ?? FileHandle.nullDevice
        p.terminationHandler = { [weak self] proc in
            let err = String(decoding: ((try? Data(contentsOf: errURL)) ?? Data()).suffix(600), as: UTF8.self)
            try? FileManager.default.removeItem(at: errURL)
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.process = nil
                if proc.terminationStatus == 0 && FileManager.default.fileExists(atPath: out.path) { self.queue.append((out, parts[index])) }
                else if proc.terminationReason != .uncaughtSignal { self.note("sherpa exited \(proc.terminationStatus): \(err)") }
                if self.player == nil { self.playNext() }
                self.synth(parts, index: index + 1, generation: gen)
            }
        }
        process = p
        synthDone = false
        do { try p.run() } catch { process = nil; note("couldn't start sherpa: \(error)") }
    }

    private func playNext() {
        guard !queue.isEmpty else { player = nil; finishIfDone(); return }
        let (file, text) = queue.removeFirst()
        guard let player = try? AVAudioPlayer(contentsOf: file) else { note("couldn't play \(file.lastPathComponent)"); playNext(); return }
        self.player = player
        buddy?.setMood(.talking)
        player.play()
        Captions.shared.show(text, duration: player.duration)
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + player.duration + 0.06) { [weak self] in
            try? FileManager.default.removeItem(at: file)
            guard let self, self.generation == gen, self.player === player else { return }
            self.player = nil
            self.playNext()
        }
    }

    private func finishIfDone() {
        if synthDone && queue.isEmpty && player == nil { buddy?.setMood(.idle); Captions.shared.hide() }
    }

    func stop() {
        generation += 1
        process?.terminate()
        process = nil
        player?.stop()
        player = nil
        queue.forEach { try? FileManager.default.removeItem(at: $0.file) }
        queue.removeAll()
        Captions.shared.hide()
    }

    /// Splits into sentences, merging tiny ones so the rhythm doesn't get choppy.
    static func sentences(_ text: String) -> [String] {
        var out: [String] = [], cur = ""
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sub, _, _, _ in
            guard let sub = sub?.trimmingCharacters(in: .whitespaces), !sub.isEmpty else { return }
            cur = cur.isEmpty ? sub : cur + " " + sub
            if cur.count > 40 { out.append(cur); cur = "" }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Plain sentences only: no code, markdown symbols or links, and short enough to stay snappy.
    static func speakable(_ text: String) -> String {
        var s = text.replacingOccurrences(of: #"```[\s\S]*?```"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[*_`#>~|]"#, with: "", options: .regularExpression)
        s = String(s.unicodeScalars.filter { !$0.properties.isEmojiPresentation })
        s = s.replacingOccurrences(of: "&", with: " and ").replacingOccurrences(of: "→", with: ", then ")
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        if s.count > 500, let cut = s.prefix(500).lastIndex(where: { ".!?".contains($0) }) { s = String(s[...cut]) }
        return s
    }
}
