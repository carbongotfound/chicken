import AppKit
import Carbon
import ServiceManagement

enum HotkeyPreset: String, CaseIterable, Identifiable {
    case optionSpace, optionShiftSpace, commandShiftSpace, controlShiftSpace
    var id: String { rawValue }
    var label: String {
        switch self {
        case .optionSpace: return "⌥ Space"
        case .optionShiftSpace: return "⌥ ⇧ Space"
        case .commandShiftSpace: return "⌘ ⇧ Space"
        case .controlShiftSpace: return "⌃ ⇧ Space"
        }
    }
    var modifiers: UInt32 {
        switch self {
        case .optionSpace: return UInt32(optionKey)
        case .optionShiftSpace: return UInt32(optionKey | shiftKey)
        case .commandShiftSpace: return UInt32(cmdKey | shiftKey)
        case .controlShiftSpace: return UInt32(controlKey | shiftKey)
        }
    }
    var keyCode: UInt32 { UInt32(kVK_Space) }
}

enum ModelChoice: String, CaseIterable, Identifiable {
    case haiku, sonnet, opus
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    @Published var hotkey: HotkeyPreset { didSet { d.set(hotkey.rawValue, forKey: "hotkey"); onHotkeyChange?() } }
    @Published var chatModel: ModelChoice { didSet { d.set(chatModel.rawValue, forKey: "chatModel") } }
    @Published var agentModel: ModelChoice { didSet { d.set(agentModel.rawValue, forKey: "agentModel") } }
    @Published var agentFullAccess: Bool { didSet { d.set(agentFullAccess, forKey: "agentFullAccess") } }
    @Published var buddyEnabled: Bool { didSet { d.set(buddyEnabled, forKey: "buddyEnabled") } }
    @Published var buddyColor: BuddyColor { didSet { d.set(buddyColor.rawValue, forKey: "buddyColor") } }
    @Published var sounds: Bool { didSet { d.set(sounds, forKey: "sounds") } }
    @Published var talkBack: Bool { didSet { d.set(talkBack, forKey: "talkBack") } }
    @Published var voiceID: Int { didSet { d.set(voiceID, forKey: "kokoroVoice") } }
    @Published var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("Chicken login item: \(error)")
            }
        }
    }

    var onHotkeyChange: (() -> Void)?

    private init() {
        hotkey = HotkeyPreset(rawValue: d.string(forKey: "hotkey") ?? "") ?? .optionSpace
        chatModel = ModelChoice(rawValue: d.string(forKey: "chatModel") ?? "") ?? .sonnet
        agentModel = ModelChoice(rawValue: d.string(forKey: "agentModel") ?? "") ?? .opus
        agentFullAccess = d.bool(forKey: "agentFullAccess")
        buddyEnabled = d.object(forKey: "buddyEnabled") as? Bool ?? true
        buddyColor = BuddyColor(rawValue: d.string(forKey: "buddyColor") ?? "") ?? .chick
        sounds = d.object(forKey: "sounds") as? Bool ?? true
        talkBack = d.object(forKey: "talkBack") as? Bool ?? true
        voiceID = d.object(forKey: "kokoroVoice") as? Int ?? 3 // Heart
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

/// Global shortcut through Carbon, which needs no Accessibility permission. Reports press and release,
/// so a tap toggles the bubble and a hold means talk.
final class Hotkey {
    static var onPress: (() -> Void)?
    static var onRelease: (() -> Void)?
    private var ref: EventHotKeyRef?
    private var installed = false

    func register(_ preset: HotkeyPreset) {
        if let ref { UnregisterEventHotKey(ref); self.ref = nil }
        if !installed {
            var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                         EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                DispatchQueue.main.async { pressed ? Hotkey.onPress?() : Hotkey.onRelease?() }
                return noErr
            }, 2, &specs, nil, nil)
            installed = true
        }
        let id = EventHotKeyID(signature: OSType(0x4348_4B4E), id: 1)
        let status = RegisterEventHotKey(preset.keyCode, preset.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        if status != noErr { NSLog("Chicken: shortcut \(preset.label) is taken by another app (\(status))") }
    }
}
