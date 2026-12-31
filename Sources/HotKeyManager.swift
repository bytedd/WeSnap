import Carbon
import Cocoa

/// Represents any user-recorded global keyboard shortcut (modifier flags + virtual keyCode).
struct HotKeyCombo: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32 // Carbon modifier mask (cmdKey, controlKey, optionKey, shiftKey)

    /// WeChat macOS screenshot shortcut: Ctrl + Command + A (⌃⌘A)
    static let weChatDefault = HotKeyCombo(
        keyCode: UInt32(kVK_ANSI_A),
        modifiers: UInt32(controlKey | cmdKey)
    )

    /// Human-readable macOS shortcut string such as "⌃⌘A", "⌥⌘S", "⇧⌘4".
    var displayString: String {
        var result = ""
        if (modifiers & UInt32(controlKey)) != 0 { result += "⌃" }
        if (modifiers & UInt32(optionKey)) != 0 { result += "⌥" }
        if (modifiers & UInt32(shiftKey)) != 0 { result += "⇧" }
        if (modifiers & UInt32(cmdKey)) != 0 { result += "⌘" }
        result += Self.keyLabel(for: keyCode)
        return result
    }

    var isWeChatDefault: Bool {
        self == Self.weChatDefault
    }

    /// Converts AppKit `NSEvent.ModifierFlags` into a Carbon modifier mask.
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        let clean = flags.intersection(.deviceIndependentFlagsMask)
        var mask: UInt32 = 0
        if clean.contains(.control) { mask |= UInt32(controlKey) }
        if clean.contains(.option)  { mask |= UInt32(optionKey) }
        if clean.contains(.shift)   { mask |= UInt32(shiftKey) }
        if clean.contains(.command) { mask |= UInt32(cmdKey) }
        return mask
    }

    /// Validates whether a recorded keyCode + Carbon modifier mask is a sensible global shortcut.
    static func isValidShortcut(keyCode: UInt32, modifiers: UInt32) -> Bool {
        let modifierOnlyKeyCodes: Set<UInt32> = [
            UInt32(kVK_Command), UInt32(kVK_RightCommand),
            UInt32(kVK_Shift), UInt32(kVK_RightShift),
            UInt32(kVK_Option), UInt32(kVK_RightOption),
            UInt32(kVK_Control), UInt32(kVK_RightControl),
            UInt32(kVK_CapsLock), UInt32(kVK_Function)
        ]
        if modifierOnlyKeyCodes.contains(keyCode) { return false }

        let functionKeys: Set<UInt32> = [
            UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4),
            UInt32(kVK_F5), UInt32(kVK_F6), UInt32(kVK_F7), UInt32(kVK_F8),
            UInt32(kVK_F9), UInt32(kVK_F10), UInt32(kVK_F11), UInt32(kVK_F12),
            UInt32(kVK_F13), UInt32(kVK_F14), UInt32(kVK_F15), UInt32(kVK_F16),
            UInt32(kVK_F17), UInt32(kVK_F18), UInt32(kVK_F19), UInt32(kVK_F20)
        ]
        if functionKeys.contains(keyCode) { return true }

        let hasPrimaryModifier = (modifiers & UInt32(cmdKey | controlKey | optionKey)) != 0
        return hasPrimaryModifier
    }

    /// Rejects bare `⌘ + core editing/app key` shortcuts and `⌥⌘⎋` (Force Quit) so users cannot hijack system shortcuts globally.
    static func isReservedSystemShortcut(keyCode: UInt32, modifiers: UInt32) -> Bool {
        if keyCode == UInt32(kVK_Escape), modifiers == UInt32(cmdKey | optionKey) {
            return true
        }
        guard modifiers == UInt32(cmdKey) else { return false }
        let reserved: Set<UInt32> = [
            UInt32(kVK_ANSI_Q), UInt32(kVK_ANSI_W), UInt32(kVK_ANSI_C),
            UInt32(kVK_ANSI_V), UInt32(kVK_ANSI_X), UInt32(kVK_ANSI_A),
            UInt32(kVK_ANSI_S), UInt32(kVK_ANSI_Z), UInt32(kVK_Tab), UInt32(kVK_Space)
        ]
        return reserved.contains(keyCode)
    }

    static func keyLabel(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Escape: return "⎋"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_ANSI_Keypad0: return "Num0"
        case kVK_ANSI_Keypad1: return "Num1"
        case kVK_ANSI_Keypad2: return "Num2"
        case kVK_ANSI_Keypad3: return "Num3"
        case kVK_ANSI_Keypad4: return "Num4"
        case kVK_ANSI_Keypad5: return "Num5"
        case kVK_ANSI_Keypad6: return "Num6"
        case kVK_ANSI_Keypad7: return "Num7"
        case kVK_ANSI_Keypad8: return "Num8"
        case kVK_ANSI_Keypad9: return "Num9"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        default: return "Key(\(keyCode))"
        }
    }
}

protocol HotKeyRegistrar: AnyObject {
    func registerHotKey(keyCode: UInt32, modifiers: UInt32) -> AnyObject?
    func unregisterHotKey(_ token: AnyObject)
}

private final class CarbonHotKeyRegistrar: HotKeyRegistrar {
    private final class Token {
        let ref: EventHotKeyRef
        init(_ ref: EventHotKeyRef) { self.ref = ref }
    }

    func registerHotKey(keyCode: UInt32, modifiers: UInt32) -> AnyObject? {
        let hotKeyID = EventHotKeyID(signature: OSType(0x57534E50), id: 1) // 'WSNP'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref = ref else { return nil }
        return Token(ref)
    }

    func unregisterHotKey(_ token: AnyObject) {
        if let carbonToken = token as? Token {
            UnregisterEventHotKey(carbonToken.ref)
        }
    }
}

@MainActor
final class HotKeyManager {
    static let shared = HotKeyManager()

    private static let savedComboKey = "WeSnap.HotKeyCombo.v2"

    private var defaults: UserDefaults = .standard
    private var registrar: HotKeyRegistrar = CarbonHotKeyRegistrar()
    private var hotKeyToken: AnyObject?
    private var eventHandlerRef: EventHandlerRef?
    private(set) var isSuspendedForRecording = false

    var onTrigger: (@MainActor () -> Void)?
    var onComboChanged: (@MainActor (HotKeyCombo?) -> Void)?

    /// `nil` by default until the user records a shortcut or clicks "设为 ⌃⌘A".
    private(set) var currentCombo: HotKeyCombo? = nil

    func configureStorageForTesting(_ testDefaults: UserDefaults, registrar: HotKeyRegistrar? = nil) {
        unregister()
        defaults = testDefaults
        self.registrar = registrar ?? CarbonHotKeyRegistrar()
        currentCombo = nil
        isSuspendedForRecording = false
    }

    private static let hotKeySignature: OSType = 0x57534E50 // 'WSNP'
    private static let hotKeyIDValue: UInt32 = 1

    private init() {
        _ = installHandlerIfNeeded()
    }

    // This process-lifetime singleton owns Carbon resources. AppDelegate calls
    // shutdown on MainActor at termination, avoiding a nonisolated deinit.
    func shutdown() {
        unregister()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
        onTrigger = nil
        onComboChanged = nil
    }

    @discardableResult
    private func installHandlerIfNeeded() -> Bool {
        if eventHandlerRef != nil { return true }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event = event, let userData = userData else {
                    return OSStatus(eventNotHandledErr)
                }
                var hotKeyID = EventHotKeyID()
                let paramStatus = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard paramStatus == noErr,
                      hotKeyID.signature == HotKeyManager.hotKeySignature,
                      hotKeyID.id == HotKeyManager.hotKeyIDValue else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    guard !manager.isSuspendedForRecording else { return }
                    manager.onTrigger?()
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &eventHandlerRef
        )
        if status != noErr {
            eventHandlerRef = nil
            return false
        }
        return true
    }

    /// Temporarily unregisters the active hotkey while the user is recording a new shortcut in Preferences.
    func suspendForRecording() {
        isSuspendedForRecording = true
        unregister()
    }

    /// Re-registers `currentCombo` if recording was canceled.
    func resumeAfterRecording() {
        isSuspendedForRecording = false
        if let combo = currentCombo {
            _ = register(combo: combo, persist: false)
        }
    }

    @discardableResult
    func register(combo: HotKeyCombo, persist: Bool = true) -> Bool {
        let previousCombo = currentCombo
        isSuspendedForRecording = false
        unregister()
        if registrar is CarbonHotKeyRegistrar, !installHandlerIfNeeded() {
            // Handler could not be installed; keep previous state clean.
            currentCombo = nil
            onComboChanged?(nil)
            return false
        }
        if let token = registrar.registerHotKey(keyCode: combo.keyCode, modifiers: combo.modifiers) {
            self.hotKeyToken = token
            self.currentCombo = combo
            if persist, let data = try? JSONEncoder().encode(combo) {
                defaults.set(data, forKey: Self.savedComboKey)
            }
            onComboChanged?(combo)
            return true
        }
        // Atomic rollback: restore previous working hotkey so a conflict never silently kills the active shortcut.
        if let prev = previousCombo {
            if let prevToken = registrar.registerHotKey(keyCode: prev.keyCode, modifiers: prev.modifiers) {
                self.hotKeyToken = prevToken
                self.currentCombo = prev
                onComboChanged?(prev)
            } else {
                self.currentCombo = nil
                onComboChanged?(nil)
            }
        } else {
            onComboChanged?(nil)
        }
        return false
    }

    /// Clears the active shortcut so no global hotkey is bound.
    func clearShortcut() {
        isSuspendedForRecording = false
        unregister()
        currentCombo = nil
        defaults.removeObject(forKey: Self.savedComboKey)
        onComboChanged?(nil)
    }

    @discardableResult
    func setWeChatShortcut() -> Bool {
        return register(combo: .weChatDefault, persist: true)
    }

    /// Loads only a user-saved shortcut; stays `nil` (unset) by default if the user hasn't configured one.
    func registerSavedIfPresent() {
        guard let data = defaults.data(forKey: Self.savedComboKey),
              let saved = try? JSONDecoder().decode(HotKeyCombo.self, from: data) else {
            currentCombo = nil
            onComboChanged?(nil)
            return
        }
        if !register(combo: saved, persist: false) {
            currentCombo = nil
            onComboChanged?(nil)
        }
    }

    func unregister() {
        if let token = hotKeyToken {
            registrar.unregisterHotKey(token)
            hotKeyToken = nil
        }
    }
}
