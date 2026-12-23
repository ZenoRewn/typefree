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
        var chords = 0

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
                    return self.map { modifier.isHeld(in: $0.held) } ?? false
                }
            )
            manager.onChord = { [weak self] in self?.chords += 1; self?.recording = false }
        }

        func press(_ keyCode: UInt16) {
            manager.handleKeyEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: held,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, characters: "a",
                charactersIgnoringModifiers: "a", isARepeat: false, keyCode: keyCode)!)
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

        // Right-only shortcuts: the left key stays free for ordinary shortcuts. Real events carry
        // a device-dependent bit per side (IOLLEvent.h); synthetic ones may not.
        for (preset, flag, leftKey, rightKey, leftBit, rightBit) in [
            (RecordingHotkeyModifier.rightOption, NSEvent.ModifierFlags.option, UInt16(58), UInt16(61), UInt(0x20), UInt(0x40)),
            (.rightCommand, .command, 55, 54, 0x08, 0x10),
        ] {
            let left = NSEvent.ModifierFlags(rawValue: flag.rawValue | leftBit)
            let right = NSEvent.ModifierFlags(rawValue: flag.rawValue | rightBit)
            let both = NSEvent.ModifierFlags(rawValue: flag.rawValue | leftBit | rightBit)
            expect(preset.displayName.hasPrefix("右"), "\(preset) says which side it uses")
            expect(preset.cgFlag.rawValue == UInt64(preset.eventFlag.rawValue), "Masks agree for \(preset)")

            let session = Session(preset: preset)
            session.send(left, keyCode: leftKey)
            session.send([], keyCode: leftKey)
            wait()
            expect(session.starts == 0, "The left key never starts \(preset)")
            session.send(right, keyCode: rightKey)
            expect(session.starts == 1, "The right key starts \(preset)")
            session.send([], keyCode: rightKey)
            wait()
            expect(session.recording && session.stops == 0, "A \(preset) tap latches")
            session.send(left, keyCode: leftKey)
            session.send([], keyCode: leftKey)
            wait()
            expect(session.recording && session.stops == 0, "The left key does not stop \(preset)")
            session.send(flag, keyCode: rightKey)
            expect(session.stops == 1, "\(preset) also works without side information")
            session.send([], keyCode: rightKey)
            wait()

            let hold = Session(preset: preset)
            hold.send(right, keyCode: rightKey)
            wait(0.55)
            hold.send(both, keyCode: leftKey)
            wait()
            expect(hold.recording && hold.stops == 0, "Pressing the left key does not end a \(preset) hold")
            hold.send(left, keyCode: rightKey)
            wait()
            expect(hold.stops == 1, "Releasing the right key ends \(preset) even while the left is held")
            hold.send([], keyCode: leftKey)
            wait()
            expect(hold.starts == 1 && hold.stops == 1, "Releasing the left key afterwards does nothing for \(preset)")
        }

        // Shift+Option+← selects a word: the shortcut's modifiers are only passing through.
        for tapToggle in [true, false] {
            let chord = Session(preset: .shiftOption, tapToggle: tapToggle)
            chord.send([.shift, .option])
            wait(0.1)
            chord.press(123)
            expect(chord.chords == 1 && !chord.recording, "A key pressed right after the modifiers discards the recording at once")
            chord.press(123)
            chord.send([])
            wait()
            expect(chord.stops == 0 && chord.chords == 1, "A discarded chord is never submitted for recognition")
            chord.send([.shift, .option])
            expect(chord.starts == 2 && chord.recording, "The shortcut works again after a chord")
            wait(0.55)
            chord.press(0)
            expect(chord.chords == 1 && chord.recording, "Typing during an established hold keeps the recording")
            chord.send([])
            wait()
            expect(chord.stops == 1, "An established hold still ends normally")
        }

        // Esc abandons an utterance that is still being recognized, and nothing else.
        let processing = Session(preset: .shiftOption)
        var busy = true, cancels = 0
        processing.manager.onCancelProcessing = { if busy { cancels += 1 }; return busy }
        processing.press(0)
        expect(cancels == 0, "Ordinary typing never cancels processing")
        processing.press(53)
        expect(cancels == 1, "Esc cancels while processing")
        busy = false
        processing.press(53)
        expect(cancels == 1, "Esc is ignored when nothing is being processed")
        busy = true
        processing.send([.shift, .option])
        processing.press(53)
        expect(cancels == 1, "Esc during a new recording belongs to that recording")
        print("PASS: \(checks) recording hotkey checks")
    }
}
