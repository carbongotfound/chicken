# Chicken

A little chick that lives in your Mac's notch and next to your cursor. Hover the notch and it unfurls; ask about anything on your screen, talk to it, or tell it what to do. It answers, points with its beak, circles things, draws diagrams on its whiteboard, or takes over the mouse and keyboard to do the task itself. One ongoing conversation that it always remembers.

Runs on your own Claude Code login, so it uses your Claude plan. No API keys.

## Install

Open **Chicken.dmg** and drag Chicken onto Applications. The first time you open it, macOS may say it can't check the app: open System Settings > Privacy & Security and click **Open Anyway** (Chicken isn't notarized by Apple).

Setup walks you through Claude Code, Screen Recording and Accessibility (drag the floating Chicken into the list), the microphone, and the Kokoro voice. Needs macOS 14 or later (Liquid Glass on macOS 26 and later) and Claude Code installed and logged in (`claude` in Terminal once).

## Use

- **Hover the notch**: the bubble drops out. Type and press Return. Move away and it folds back.
- **Hold ⌥ Space**: talk, let go and it sends. **Tap ⌥ Space**: hands-free, tap again to send. When you talk, it talks back with Kokoro, a voice that runs on your Mac for free, with captions.
- **Circle things while you talk**: your cursor leaves a faint trail and any loop you draw is sent along with the screenshot.
- It decides by itself whether to answer, point, draw on its whiteboard, or use your Mac. While it uses your Mac you see the chick fly to every spot first; **Esc** or ⌥ Space stops it. It asks before sending, buying, posting or deleting anything.
- `agent: find the cheapest flights to Dubai next week` starts a background agent in `~/Chicken Agents`.
- The gear in the bubble opens settings (shortcut, models, voice, sounds, chick colour, open at login).

## Build

On a Mac with Xcode (the Command Line Tools alone may lack the SwiftUI macro plugin): `bash build.sh`. It builds a universal app, runs the self test and writes `dist/Chicken.dmg`.

The Kokoro voice is downloaded on first use from the sherpa-onnx releases (engine v1.13.7 and kokoro-multi-lang-v1_0). Kokoro-82M is Apache 2.0.

Design direction follows [unslop](https://github.com/heydamir/unslop) by Damir Sokolovsky (@heydamir), CC BY 4.0.
