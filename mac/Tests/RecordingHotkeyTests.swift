// Author: Zeno Ren
import AppKit

@main
struct RecordingHotkeyTests {
    static var checks = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            print("FAIL: \(message)")
            exit(1)
        }
        checks += 1
    }

    static func flags(_ modifiers: NSEvent.ModifierFlags, keyCode: UInt16 = 58) -> NSEvent {
        NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: modifiers,
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                        context: nil, characters: "", charactersIgnoringModifiers: "",
                        isARepeat: false, keyCode: keyCode)!
    }

    static func wait(_ seconds: TimeInterval = 0.11) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    final class Session {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config: VoicePolishConfig
        var manager: HotkeyManager!
        var held: NSEvent.ModifierFlags = []
        var recording = false
        var starts = 0
        var stops = 0

        init(preset: RecordingHotkeyModifier, tapToggle: Bool = true) {
            config = VoicePolishConfig(configDir: directory, secrets: InMemorySecretStore())
            RecordingHotkeyShortcut.useModifier(preset, config: config)
            config.save(bool: tapToggle, forKey: RecordingHotkeyBehavior.tapToggleConfigKey)
            manager = HotkeyManager(
                onStart: { [weak self] in
                    guard let self else { return false }
                    self.starts += 1
                    self.recording = true
                    return true
                },
                onStop: { [weak self] in
                    self?.stops += 1
                    self?.recording = false
                },
                isRecording: { [weak self] in self?.recording ?? false },
                config: config, listenToEvents: false,
                shortcutPressed: { [weak self] shortcut in
                    guard case .modifier(let modifier) = shortcut else { return false }
                    return self?.held.contains(modifier.eventFlag) ?? false
                }
            )
        }

        func send(_ modifiers: NSEvent.ModifierFlags, keyCode: UInt16 = 58) {
            held = modifiers
            manager.handleFlagsChanged(flags(modifiers, keyCode: keyCode))
        }

        deinit {
            manager.stop()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    static func main() {
        let presets: [(String, NSEvent.ModifierFlags)] = [
            ("option", .option),
            ("commandOption", [.command, .option]),
            ("shiftOption", [.shift, .option]),
        ]
        for (raw, required) in presets {
            guard let preset = RecordingHotkeyModifier(rawValue: raw) else {
                expect(false, "Missing recording preset: \(raw)")
                return
            }
            expect(preset.matches(flags(required)), "\(raw) recognizes the complete shortcut")
            expect(!preset.matches(flags([])), "\(raw) ignores released keys")
            expect(!preset.matches(flags(required.union(.control), keyCode: 59)), "Extra modifiers must not start \(raw)")
            expect(preset.matches(flags(required.union(.capsLock))), "Caps Lock does not disable \(raw)")
            expect(preset.cgFlag.rawValue == UInt64(preset.eventFlag.rawValue), "AppKit and physical key masks agree for \(raw)")
            if raw != "option" {
                expect(!preset.matches(flags(.option)), "Option alone must not start \(raw)")
                expect(!preset.matches(flags(required.subtracting(.option))), "Second modifier alone must not start \(raw)")
            }
        }

        // Both press orders and both release orders, without monitoring global keys
        // or starting a real recording. The production gesture timers run normally.
        for preset in [RecordingHotkeyModifier.commandOption, .shiftOption] {
            let other: NSEvent.ModifierFlags = preset == .commandOption ? .command : .shift
            let otherKey: UInt16 = preset == .commandOption ? 55 : 56
            for optionFirst in [true, false] {
                for releaseOptionFirst in [true, false] {
                    let session = Session(preset: preset)
                    session.send(optionFirst ? .option : other, keyCode: optionFirst ? 58 : otherKey)
                    expect(session.starts == 0, "Partial \(preset) never starts recording")
                    session.send(preset.eventFlag, keyCode: optionFirst ? otherKey : 58)
                    session.send(preset.eventFlag, keyCode: optionFirst ? otherKey : 58)
                    expect(session.starts == 1, "Full \(preset) starts once, including duplicate events")
                    session.send(releaseOptionFirst ? other : .option, keyCode: releaseOptionFirst ? 58 : otherKey)
                    wait()
                    expect(session.recording && session.stops == 0, "Short \(preset) tap latches recording")
                    session.send([], keyCode: releaseOptionFirst ? otherKey : 58)
                    session.send(preset.eventFlag)
                    expect(session.stops == 1 && !session.recording, "Next \(preset) tap stops recording")
                    session.send([])
                    wait()
                    expect(session.stops == 1, "Releasing stop gesture does not stop twice")

                    let hold = Session(preset: preset)
                    hold.send(preset.eventFlag)
                    wait(0.55)
                    hold.send(releaseOptionFirst ? other : .option, keyCode: releaseOptionFirst ? 58 : otherKey)
                    wait()
                    expect(hold.stops == 1 && !hold.recording, "Releasing either modifier ends a \(preset) hold")
                    hold.send([])
                    wait()
                    expect(hold.stops == 1, "Second modifier release does not stop twice")
                }
            }

            let session = Session(preset: preset, tapToggle: false)
            session.send(preset.eventFlag)
            session.send([])
            wait()
            expect(session.stops == 1, "Hold-only \(preset) stops even after a short press")

            let conflict = Session(preset: preset)
            conflict.send(preset.eventFlag.union(.control), keyCode: 59)
            conflict.send(preset.eventFlag, keyCode: 59)
            expect(conflict.starts == 0, "Releasing an unrelated modifier must not activate \(preset)")
        }

        let session = Session(preset: .option)
        expect(RecordingHotkeyModifier.load(config: session.config) == .option, "Option remains the default preset")
        session.send(.option, keyCode: 61)
        session.send([], keyCode: 61)
        wait()
        expect(session.starts == 1 && session.recording, "Right Option still supports tap-to-record")
        session.send(.option, keyCode: 58)
        expect(session.stops == 1 && !session.recording, "Left Option can stop a latched recording")
        session.send([])
        wait()
        session.starts = 0
        session.stops = 0
        // A fresh config object models relaunch without touching the user's config.
        for preset in RecordingHotkeyModifier.allCases {
            RecordingHotkeyShortcut.useModifier(preset, config: session.config)
            let reopened = VoicePolishConfig(configDir: session.directory, secrets: InMemorySecretStore())
            guard case .modifier(let restored) = RecordingHotkeyShortcut.load(config: reopened) else {
                expect(false, "Expected persisted modifier mode")
                return
            }
            expect(restored == preset, "\(preset) survives relaunch, including legacy choices")
        }
        RecordingHotkeyShortcut.useModifier(.commandOption, config: session.config)
        NotificationCenter.default.post(name: .voicePolishHotkeyDidChange, object: nil)
        session.send(.option)
        expect(session.starts == 0, "Old shortcut stops working immediately after selection")
        session.send([.command, .option], keyCode: 55)
        expect(session.starts == 1, "New shortcut works without restarting")

        session.config.save(value: "unknown", forKey: RecordingHotkeyModifier.configKey)
        expect(RecordingHotkeyModifier.load(config: session.config) == .option, "Unknown saved preset falls back to Option")
        let custom = RecordingHotkeyCustomShortcut(keyCode: 49, modifiers: [.control, .option], keyDisplay: "Space")
        RecordingHotkeyCustomShortcut.save(custom, config: session.config)
        session.config.save(value: "custom", forKey: RecordingHotkeyShortcut.modeConfigKey)
        guard case .custom(let restoredCustom) = RecordingHotkeyShortcut.load(config: session.config) else {
            expect(false, "Existing custom shortcut should be preserved")
            return
        }
        expect(restoredCustom == custom, "Existing custom shortcut is unchanged")
        RecordingHotkeyShortcut.useModifier(.shiftOption, config: session.config)
        expect(RecordingHotkeyCustomShortcut.load(config: session.config) == custom, "Selecting a preset preserves saved custom keys")

        let boundary = Session(preset: .commandOption)
        boundary.send([.command, .option])
        wait(0.45)
        boundary.send(.command)
        wait(0.055)
        boundary.send([], keyCode: 55)
        wait()
        expect(boundary.recording && boundary.stops == 0, "First release determines tap duration across the hold threshold")
        print("PASS: \(checks) recording hotkey checks")
    }
}
