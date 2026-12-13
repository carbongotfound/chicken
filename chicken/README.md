# Chicken

A little chick that lives in your Mac's notch and next to your cursor. Hover the notch and it unfurls; ask about anything on your screen, talk to it, or tell it what to do. It answers, points with its beak, circles things, draws diagrams on its whiteboard, or takes over the mouse and keyboard to do the task itself. One ongoing conversation that it always remembers.

Runs on your own Claude Code login, so it uses your Claude plan. No API keys.

## Download / Install

Grab the latest `Chicken.dmg` from [GitHub Releases](https://github.com/carbongotfound/chicken/releases/latest). Open the DMG and drag Chicken onto Applications. The first time you open it, macOS may say it can't check the app: open System Settings > Privacy & Security and click **Open Anyway**.

Setup walks you through Claude Code, Screen Recording and Accessibility (drag the floating Chicken into the list), the microphone, and the Kokoro voice.

## Requirements

Needs macOS 14 or later (Liquid Glass on macOS 26 and later), Xcode (or CLT with the SwiftUI macro plugin), and Claude Code installed and logged in (`claude` in Terminal once).

## Build from source

On a Mac with Xcode:

```bash
bash build.sh
```

That builds a universal app, runs the self test, and writes `dist/Chicken.dmg`. Open the DMG and drag Chicken onto Applications.

Quick Apple-silicon-only build without a DMG:

```bash
ARCHS=arm64 NO_DMG=1 bash build.sh
```

## Use

- **Hover the notch**: the bubble drops out. Type and press Return. Move away and it folds back.
- **Hold ⌥ Space**: talk, let go and it sends. **Tap ⌥ Space**: hands-free, tap again to send. When you talk, it talks back with Kokoro, a voice that runs on your Mac for free, with captions.
- **Circle things while you talk**: your cursor leaves a faint trail and any loop you draw is sent along with the screenshot.
- It decides by itself whether to answer, point, draw on its whiteboard, or use your Mac. While it uses your Mac you see the chick fly to every spot first; **Esc** or ⌥ Space stops it. It asks before sending, buying, posting or deleting anything.
- `agent: find the cheapest flights to Dubai next week` starts a background agent in `~/Chicken Agents`.
- The gear in the bubble opens settings (shortcut, models, voice, sounds, chick colour, open at login).

## Credits

The Kokoro voice is downloaded on first use from the sherpa-onnx releases (engine v1.13.7 and kokoro-multi-lang-v1_0). Kokoro-82M is Apache 2.0.

Design direction follows [unslop](https://github.com/heydamir/unslop), CC BY 4.0.

## License

GNU Affero General Public License v3.0. See [LICENSE](../LICENSE) at the repository root.
