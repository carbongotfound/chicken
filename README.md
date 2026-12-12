# Chicken

A macOS assistant chick that lives in your notch and follows your cursor. Hover the notch to open it, then ask about what is on your screen. Chicken can listen and talk, point or circle things, draw explanations on a whiteboard, and (when you allow it) control the mouse and keyboard.

It runs through your own Claude Code login, so it uses your Claude plan. No API keys.

This repository also includes **Chicken Remote**, a small LAN companion: `ChickenRemote.app` on one Mac and `mbctl` on another, discovered over Bonjour. Commands are HMAC-signed. The shared secret lives in `chicken-remote/Key.swift`, which is gitignored and generated locally the first time you build (`openssl rand -hex 32` via `build.command`). Never commit that file or share a built zip that embeds it.

## Requirements

- macOS 14 or later (Liquid Glass styling on macOS 26+)
- Apple silicon or Intel
- Xcode (or Command Line Tools that include the SwiftUI macro plugin; some CLT-only installs fail on `@State`)
- For Chicken at runtime: Claude Code installed and logged in (`claude` in Terminal once), plus Screen Recording, Accessibility, and Microphone permissions
- Optional: `python3 -m pip install dmgbuild` for a styled DMG (otherwise `build.sh` falls back to a plain `hdiutil` image)

## Build from source

There is no Xcode project and no Swift package. Builds use `swiftc` from the shell scripts.

### Chicken

```bash
cd chicken
bash build.sh                                   # universal app, runs --selftest, writes dist/Chicken.dmg
ARCHS=arm64 NO_DMG=1 bash build.sh              # quick Apple-silicon-only build
APP=/Applications/Chicken.app ARCHS=arm64 NO_DMG=1 bash build.sh   # build into the installed app
```

Open `dist/Chicken.dmg` (or the app under `build/`) and drag Chicken into Applications if you built a DMG. On first launch, macOS may ask you to allow the app under System Settings > Privacy & Security. Setup walks through Claude Code and the required permissions.

The Kokoro voice downloads on first use from the sherpa-onnx releases (engine v1.13.7 and `kokoro-multi-lang-v1_0`, about 380 MB).

Signing uses the first Apple Development or Developer ID Application identity in the keychain, or ad-hoc if none is found. A stable identity keeps Screen Recording and Accessibility grants across rebuilds; ad-hoc builds lose them each time. Prefer installing over the same path (for example `/Applications/Chicken.app`) so System Settings does not list multiple Chickens.

### Chicken Remote

```bash
cd chicken-remote
bash build.command
```

That generates `Key.swift` once if missing, builds `ChickenRemote.app` and `mbctl`, writes `dist/ChickenRemote.zip`, and starts the relay watching `link/`.

## Use (Chicken)

- **Hover the notch**: the bubble opens. Type and press Return. Move away and it folds back.
- **Hold Option-Space**: talk, release to send. **Tap Option-Space**: hands-free; tap again to send. When you talk, it can reply with on-device Kokoro TTS and captions.
- **Circle while you talk**: your cursor leaves a faint trail; loops are included with the screenshot.
- Chicken chooses whether to answer, point, draw on the whiteboard, or drive the Mac. While it controls the screen, **Esc** or Option-Space stops it. It asks before sending, buying, posting, or deleting.
- `agent: …` starts a background agent under `~/Chicken Agents`.
- The gear in the bubble opens settings (shortcut, models, voice, sounds, chick colour, open at login).

## Credits

- [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) voice (Apache 2.0), run through [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)
- Design direction follows [unslop](https://github.com/heydamir/unslop) (CC BY 4.0)

## License

This project is licensed under the [GNU Affero General Public License v3.0](LICENSE).
