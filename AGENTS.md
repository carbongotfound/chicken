# Chicken: source for AI agents

Read this first if you are an AI coding agent picking up this code. It is two native macOS apps written in plain Swift (AppKit + SwiftUI), built with `swiftc` from shell scripts. There is no Xcode project, no Swift package and no third-party Swift dependency.

- `chicken/`: **Chicken**, a HeyClicky-style assistant. A bubble drops out of the MacBook notch on hover, a small chick follows the cursor, and it answers questions about the screen, points at and circles things, draws cartoon diagrams on a whiteboard, speaks and listens, and can drive the mouse and keyboard. All model calls go through the user's own `claude` CLI (Claude Code), so it runs on their Claude plan with no API keys.
- `chicken-remote/`: **Chicken Remote**, a tiny LAN remote control. `ChickenRemote.app` runs on one Mac (the "MacBook"), `mbctl` runs on another (the "Mac mini") and finds it over Bonjour with no IP entry, then sends signed commands: screenshot, move, click, drag, scroll, type, key, open, info.

`chicken/README.md` is the end-user readme (install and use).

## Requirements

- macOS 14+ (Liquid Glass styling on macOS 26+). Apple silicon or Intel.
- Xcode or Command Line Tools that include the SwiftUI macro plugin. Some CLT installs fail on `@State` with a missing `SwiftUIMacros` plugin: install full Xcode on that machine or build on a Mac that has it.
- For Chicken at runtime: Claude Code installed and logged in (`claude` in Terminal once), plus Screen Recording, Accessibility and Microphone permissions (first-run setup walks through them).
- Optional: `python3 -m pip install dmgbuild` for the styled DMG (build.sh falls back to a plain `hdiutil` image).

## Build

```bash
cd chicken
bash build.sh                                   # universal app, runs --selftest, writes dist/Chicken.dmg
ARCHS=arm64 NO_DMG=1 bash build.sh              # quick Apple-silicon-only build
APP=/Applications/Chicken.app ARCHS=arm64 NO_DMG=1 bash build.sh   # build straight into the installed app
bash release.command                            # universal build + DMG, then installs to /Applications and relaunches
bash dev.command                                # dev build with -D CHICKEN_TEST hooks, installed in place, logs to run.log

cd ../chicken-remote
bash build.command                              # makes Key.swift once, builds both apps, writes dist/ChickenRemote.zip, starts the relay
```

Signing: the scripts sign with the first "Apple Development" or "Developer ID Application" identity in the keychain, or ad-hoc if there is none. A real identity matters: macOS keeps Screen Recording and Accessibility grants across rebuilds only when the signature stays the same. Ad-hoc builds lose them every time.

Install builds over the same app path (for example `/Applications/Chicken.app`) instead of running copies from different folders, or System Settings lists several Chickens and grants get confusing.

`Chicken --selftest` runs the pure-logic checks (tag parsing, loop detection, dictation stitching, SVG sanitizing and so on). `Chicken --snapshot <dir>` renders the main views to PNGs so you can check the design without a screen. Add a selftest line in `Main.swift` when you add parsing or geometry logic.

## How Chicken works

The flow for one question:

1. `Main.swift` sets up the app (a regular Dock app with a main menu), the global hotkey (⌥ Space by default, through Carbon `RegisterEventHotKey`, which needs no Accessibility), the notch bubble, the buddy and the menu bar item.
2. `Bubble.swift` is the notch UI. A 30 Hz hover watcher opens it when the pointer reaches the notch and folds it when the pointer leaves. A black full-width `cover` panel hides the menu bar on both sides while it is open. The header gear opens settings inside the bubble.
3. `Voice.swift`: hold-to-talk or tap-for-hands-free dictation with `SFSpeechRecognizer`, stitching partial and final segments so pauses don't drop words. Kokoro TTS runs through the sherpa-onnx command line binary, downloaded on first use to Application Support (engine v1.13.7, `kokoro-multi-lang-v1_0`, about 380 MB). It synthesizes sentence by sentence and plays with AVAudioPlayer. `Captions.swift` shows word-by-word subtitles while it speaks.
4. `Gesture.swift`: while the user talks the cursor leaves a faint trail, and `LoopDetector` spots circles drawn without a button held. These are burned into the screenshot at 50% opacity (`Capture.swift`) so the model sees what was pointed at.
5. `Brain.swift` owns the single ongoing conversation (kept on disk, never cleared; Claude Code compacts its side). It captures every display, then runs `claude -p` in stream-json mode through `ClaudeCLI.swift` with `--resume <session>`, an appended system prompt, `--max-turns 6` and only the WebSearch and WebFetch tools allowed. Chat uses Sonnet by default, background agents use Opus (`Settings.swift`).
6. The model answers in text with inline tags that `Tags.swift` parses: `[POINT:x,y:label:screenN]`, `[CIRCLE:x,y,r:label:screenN]`, `[NOTE:x,y:text:screenN]`, boxes and arrows, plus `[BOARD:Title]<svg viewBox="0 0 800 500">…</svg>[/BOARD]` for the whiteboard. Coordinates are pixels in that screen's screenshot. `Overlay.swift` draws marks as hand-drawn ink. `Buddy.swift` flies the chick to the target and shows a speech bubble.
7. `Board.swift` sanitizes the SVG (strips scripts, foreignObject, event handlers, external hrefs) and shows it in a WKWebView with JavaScript off and a strict CSP: cream dotted paper, a rough-pencil filter, and a draw-then-fill animation. Old line-based boards are converted to SVG, and if the model emits one the session is reset so it stops copying the old format.
8. `ComputerUse.swift` performs mouse and keyboard actions with CGEvent when the model asks to use the Mac. The notch says "Chicken is controlling your screen" and Esc or the hotkey stops it. `Agents.swift` runs `agent: <task>` jobs as background Claude Code runs in `~/Chicken Agents`.

Other files: `Theme.swift` (colours, type, LevelBars and so on), `Setup.swift` and `PermissionHelper.swift` (first-run setup, drag-the-tile-into-the-list permission helper), `MenuPanel.swift` (settings view, also embedded in the bubble), `Snapshot.swift`, `TestHooks.swift` (compiled only with `-D CHICKEN_TEST`: lets scripts drive the app through distributed notifications; never ship it).

### Gotchas already solved (don't undo them)

- Window levels: the bubble and buddy sit above `screenSaver` so other notch apps' full-screen windows (HeyClicky uses level 1000) can't swallow clicks. The menu bar cover sits just above `statusBar`, below the bubble. While a picker menu is tracking, the bubble drops to `statusBar + 2` so the menu shows, and it is reset to its normal level whenever it opens.
- `KeyPanel.constrainFrameRect` is overridden so macOS doesn't push the panel below the menu bar, and `sendEvent` makes it key on the first click.
- A regular (non-LSUIElement) app's distributed notifications are suspended while it isn't frontmost. Test hooks observe with `.deliverImmediately`.
- Raw strings containing `"#` need `##"…"##` delimiters.

## How Chicken Remote works

- `Shared.swift`: Bonjour type `_chickenremote._tcp`, newline-framed JSON, an HMAC-SHA256 envelope over `ts\nnonce\nbody` with a 30 second window and nonce replay protection, and a check that only accepts private-LAN peers.
- `Agent.swift` (ChickenRemote.app, menu bar only, bundle id `app.chicken.Remote`): an NWListener advertised over Bonjour, ScreenCaptureKit screenshots (longest side 1568 px), CGEvent input that types one character per event (Terminal drops multi-character events), and an SMAppService login item. While driven it holds a no-display-sleep activity for 30 minutes after the last command so the Mac doesn't lock mid-session. Needs Accessibility and Screen Recording.
- `Client.swift` (`mbctl`): `mbctl watch <folder>` relays `inbox/*.json` to the agent and writes `outbox/<name>.json` (plus `.png` for screenshots). Write each command to a temp name and rename it into `inbox/`, or the relay can read a half-written file. `mbctl selftest` checks the signing code.
- **The shared key**: `build.command` generates `Key.swift` (`openssl rand -hex 32`, chmod 600) the first time and compiles it into both apps. It is not in this archive on purpose. Never commit it or share a built `ChickenRemote.zip`, since anyone with that key on the same network can control the Mac.

Commands look like `{"cmd":"click","x":960,"y":18}`, `{"cmd":"type","text":"hello"}`, `{"cmd":"key","text":"cmd+shift+g"}`, `{"cmd":"screenshot"}`. Screenshot coordinates are what `move` and `click` take.

## Credits

Kokoro-82M voice (Apache 2.0) through sherpa-onnx. Design direction follows unslop by Damir Sokolovsky (@heydamir), CC BY 4.0.
