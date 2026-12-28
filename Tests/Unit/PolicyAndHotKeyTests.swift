import Carbon
import Cocoa

private final class FakeHotKeyRegistrar: HotKeyRegistrar {
    final class Token {
        let keyCode: UInt32
        let modifiers: UInt32
        init(keyCode: UInt32, modifiers: UInt32) {
            self.keyCode = keyCode
            self.modifiers = modifiers
        }
    }

    var failingCombos: Set<String> = []
    var failAllRegistrations = false
    private(set) var activeTokens: [Token] = []
    private(set) var registerCalls: [(UInt32, UInt32)] = []
    private(set) var unregisterCount: Int = 0

    func registerHotKey(keyCode: UInt32, modifiers: UInt32) -> AnyObject? {
        registerCalls.append((keyCode, modifiers))
        if failAllRegistrations || failingCombos.contains("\(keyCode):\(modifiers)") {
            return nil
        }
        let token = Token(keyCode: keyCode, modifiers: modifiers)
        activeTokens.append(token)
        return token
    }

    func unregisterHotKey(_ token: AnyObject) {
        unregisterCount += 1
        activeTokens.removeAll { $0 === token }
    }
}

enum PolicyAndHotKeyTests {
    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.unit, "HotKeyCombo: defaults, displayString, modifier conversion, validation & reserved blocklist") {
            expect(HotKeyManager.shared.currentCombo == nil, "Shortcut must be unset (nil) by default")

            let weChat = HotKeyCombo.weChatDefault
            expectEqual(weChat.displayString, "⌃⌘A")
            expect(weChat.isWeChatDefault)

            expect(HotKeyCombo.isValidShortcut(keyCode: weChat.keyCode, modifiers: weChat.modifiers))
            expect(!HotKeyCombo.isValidShortcut(keyCode: weChat.keyCode, modifiers: 0), "Unmodified letter must be rejected")
            expect(!HotKeyCombo.isValidShortcut(keyCode: UInt32(kVK_Command), modifiers: UInt32(cmdKey)), "Modifier-only key must be rejected")
            expect(HotKeyCombo.isValidShortcut(keyCode: UInt32(kVK_F1), modifiers: 0), "Bare F1 must be accepted")

            expect(HotKeyCombo.isReservedSystemShortcut(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey)), "Bare Cmd+C must be blocked")
            expect(HotKeyCombo.isReservedSystemShortcut(keyCode: UInt32(kVK_ANSI_Q), modifiers: UInt32(cmdKey)), "Bare Cmd+Q must be blocked")
            expect(!HotKeyCombo.isReservedSystemShortcut(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey | shiftKey)), "Shift+Cmd+C must be allowed")
            expect(!HotKeyCombo.isReservedSystemShortcut(keyCode: weChat.keyCode, modifiers: weChat.modifiers), "Ctrl+Cmd+A must not be blocked")

            let mods = HotKeyCombo.carbonModifiers(from: [.control, .command, .shift])
            expectEqual(mods, UInt32(controlKey | cmdKey | shiftKey))

            let encoded = try JSONEncoder().encode(weChat)
            let decoded = try JSONDecoder().decode(HotKeyCombo.self, from: encoded)
            expectEqual(decoded, weChat)
        }

        r.register(.unit, "HotKeyManager: register, persist, atomic conflict rollback, suspend/resume & corrupt storage") {
            let suiteName = "com.wesnap.hotkey.unit.\(UUID().uuidString)"
            let defaults = try require(UserDefaults(suiteName: suiteName))
            defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

            let fake = FakeHotKeyRegistrar()
            HotKeyManager.shared.configureStorageForTesting(defaults, registrar: fake)

            var observedChanges: [HotKeyCombo?] = []
            HotKeyManager.shared.onComboChanged = { observedChanges.append($0) }

            let comboA = HotKeyCombo.weChatDefault
            let comboB = HotKeyCombo(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(optionKey | cmdKey))
            let conflictCombo = HotKeyCombo(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(shiftKey | cmdKey))

            expect(HotKeyManager.shared.register(combo: comboA, persist: true), "Initial registration must succeed")
            expectEqual(HotKeyManager.shared.currentCombo, comboA)
            expectEqual(fake.activeTokens.count, 1)

            // Conflict on new combo MUST atomically roll back to comboA instead of leaving shortcut dead.
            fake.failingCombos.insert("\(conflictCombo.keyCode):\(conflictCombo.modifiers)")
            expect(!HotKeyManager.shared.register(combo: conflictCombo, persist: true), "Conflicting combo must fail")
            expectEqual(HotKeyManager.shared.currentCombo, comboA, "Failed registration must roll back currentCombo to previous working shortcut")
            expectEqual(fake.activeTokens.count, 1, "Rollback must re-register previous hotkey token")
            expectEqual(fake.activeTokens.first?.keyCode, comboA.keyCode)
            expect(observedChanges.last == .some(comboA), "Rollback must notify UI with the restored shortcut")

            // Suspend during recording unregisters active token; resume restores it without mutating combo.
            HotKeyManager.shared.suspendForRecording()
            expect(HotKeyManager.shared.isSuspendedForRecording)
            expectEqual(fake.activeTokens.count, 0, "Suspend must unregister active hotkey")
            HotKeyManager.shared.resumeAfterRecording()
            expect(!HotKeyManager.shared.isSuspendedForRecording)
            expectEqual(fake.activeTokens.count, 1, "Resume must re-register previous hotkey")

            // Double failure (new fails AND rollback fails) must clear currentCombo and notify nil.
            let countBeforeDoubleFail = observedChanges.count
            fake.failAllRegistrations = true
            expect(!HotKeyManager.shared.register(combo: comboB, persist: true))
            expect(HotKeyManager.shared.currentCombo == nil, "Double failure must reset currentCombo to nil")
            expectEqual(observedChanges.count, countBeforeDoubleFail + 1, "Double failure must emit change notification")
            expect(observedChanges.last == .some(nil), "Double failure must publish nil change notification")

            // Persistence reload from UserDefaults
            fake.failAllRegistrations = false
            fake.failingCombos.removeAll()
            expect(HotKeyManager.shared.register(combo: comboB, persist: true))
            HotKeyManager.shared.configureStorageForTesting(defaults, registrar: fake)
            HotKeyManager.shared.registerSavedIfPresent()
            expectEqual(HotKeyManager.shared.currentCombo, comboB, "Saved combo must reload cleanly")

            // Clear removes persisted combo
            HotKeyManager.shared.clearShortcut()
            expect(HotKeyManager.shared.currentCombo == nil)
            HotKeyManager.shared.registerSavedIfPresent()
            expect(HotKeyManager.shared.currentCombo == nil, "Cleared shortcut must stay nil after reload")

            // Corrupt JSON in UserDefaults must gracefully leave currentCombo == nil.
            defaults.set(Data("{corrupt-json".utf8), forKey: "WeSnap.HotKeyCombo.v2")
            HotKeyManager.shared.registerSavedIfPresent()
            expect(HotKeyManager.shared.currentCombo == nil, "Corrupt saved hotkey JSON must degrade to nil safely")
        }

        r.register(.unit, "WatermarkTogglePolicy: remembers granular per-format mask across menu bar OFF/ON cycles") {
            var policy = WatermarkTogglePolicy()
            var cfg = WatermarkConfig.default

            // When all formats start OFF and user toggles ON with no prior history -> enable all 3.
            policy.applyToggle(enabled: true, to: &cfg)
            expect(cfg.enabledForScreenshot && cfg.enabledForGIF && cfg.enabledForVideo, "First-time ON must enable all 3 formats")

            // User customizes to Screenshot + Video only, then toggles menu bar OFF -> must remember subset.
            cfg.enabledForScreenshot = true
            cfg.enabledForGIF = false
            cfg.enabledForVideo = true
            policy.applyToggle(enabled: false, to: &cfg)
            expect(!cfg.isAnyEnabled, "Toggle OFF must disable all 3 formats")

            // Repeated OFF while already off must NOT clobber remembered mask.
            policy.applyToggle(enabled: false, to: &cfg)

            // Toggling back ON must restore exact (true, false, true) mask.
            policy.applyToggle(enabled: true, to: &cfg)
            expect(cfg.enabledForScreenshot && !cfg.enabledForGIF && cfg.enabledForVideo, "Toggle ON must restore remembered (screenshot=true, gif=false, video=true) subset")
        }
    }
}
