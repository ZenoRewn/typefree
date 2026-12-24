// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class MouseHoldInteractionTests: XCTestCase {
    func testDefaultAndInvalidDelaysDoNotStartImmediately() {
        XCTAssertEqual(MouseHoldPreferences.delay(from: nil), 1)
        for value in ["", "0", "-1", "NaN", "inf", "bad", "10"] {
            XCTAssertEqual(MouseHoldPreferences.delay(from: value), 1)
        }
    }

    func testHalfSecondAndOneSecondHoldRespectBoundaryAndRelease() {
        for delay in [0.5, 1.0] {
            let hold = MouseHoldActivation(delay: delay)
            XCTAssertFalse(hold.canBegin(elapsed: delay - 0.001, buttonDown: true, distance: 0))
            XCTAssertTrue(hold.canBegin(elapsed: delay, buttonDown: true, distance: 0))
            XCTAssertFalse(hold.canBegin(elapsed: delay + 0.1, buttonDown: false, distance: 0))
        }
    }

    func testTextSelectionMovementPreventsDelayedStart() {
        let hold = MouseHoldActivation(delay: 1)
        XCTAssertFalse(hold.canBegin(elapsed: 1.5, buttonDown: true, distance: 7))
        XCTAssertTrue(hold.canBegin(elapsed: 1.5, buttonDown: true, distance: 6))
    }

    func testSettingsAreReadForNextPressWithoutShorteningCurrentPress() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = VoicePolishConfig(configDir: folder, secrets: InMemorySecretStore())
        config.save(value: "1.5", forKey: MouseHoldPreferences.delayKey)
        let current = MouseHoldActivation(delay: MouseHoldPreferences.holdDelay(config: config))
        config.save(value: "0.5", forKey: MouseHoldPreferences.delayKey)
        XCTAssertFalse(current.canBegin(elapsed: 0.8, buttonDown: true, distance: 0))
        XCTAssertEqual(MouseHoldPreferences.holdDelay(config: config), 0.5)
    }

    func testUpRightSelectsTranslationAndReservesCancelCorridor() {
        var gesture = MouseTranslationGesture()
        XCTAssertFalse(gesture.update(dx: 10, dy: 10, eligible: true))
        XCTAssertFalse(gesture.isSelected)
        XCTAssertTrue(gesture.update(dx: 40, dy: 40, eligible: true))
        XCTAssertTrue(gesture.isSelected)
        XCTAssertTrue(gesture.update(dx: 180, dy: 180, eligible: true))
        XCTAssertTrue(gesture.isSelected)
    }

    func testOtherDirectionsRemainAvailableForLockAndCancel() {
        for point in [(80.0, 0.0), (0.0, 80.0), (-70.0, 70.0), (40.0, -60.0)] {
            var gesture = MouseTranslationGesture()
            XCTAssertFalse(gesture.update(dx: point.0, dy: point.1, eligible: true))
            XCTAssertFalse(gesture.isSelected)
        }
    }

    func testHysteresisAvoidsFlickeringAndReturnToOriginRestoresDictation() {
        var gesture = MouseTranslationGesture()
        XCTAssertTrue(gesture.update(dx: 40, dy: 40, eligible: true))
        XCTAssertTrue(gesture.update(dx: 25, dy: 25, eligible: true))
        XCTAssertTrue(gesture.isSelected)
        XCTAssertFalse(gesture.update(dx: 8, dy: 8, eligible: true))
        XCTAssertFalse(gesture.isSelected)
    }

    func testTranslationDoesNotActivateBeforeRecordingOrForAskMode() {
        var gesture = MouseTranslationGesture()
        XCTAssertFalse(gesture.update(dx: 100, dy: 100, eligible: false))
        XCTAssertFalse(gesture.isSelected)
    }

    func testLeavingTranslationCorridorAllowsCancellationWithoutLosingLanguage() {
        var gesture = MouseTranslationGesture()
        _ = gesture.update(dx: 40, dy: 40, eligible: true)
        XCTAssertFalse(gesture.update(dx: -100, dy: 40, eligible: true))
        XCTAssertTrue(gesture.isSelected)
    }

    func testGestureLanguageIsIndependentOfGlobalOutputAndVoiceCommandToggles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = VoicePolishConfig(configDir: folder, secrets: InMemorySecretStore())
        config.save(value: "ja", forKey: OutputLanguage.defaultConfigKey)
        config.save(value: "fr", forKey: MouseHoldPreferences.translationLanguageKey)
        XCTAssertEqual(MouseHoldPreferences.translationLanguage(config: config).id, "fr")
        XCTAssertEqual(OutputLanguage.defaultLanguage(config: config)?.id, "ja")
        config.save(value: "deleted-custom-language", forKey: MouseHoldPreferences.translationLanguageKey)
        XCTAssertEqual(MouseHoldPreferences.translationLanguage(config: config).id, "en")
    }

    // MARK: 同一个长按分给「口述」还是「问 AI」

    private func intent(_ place: MouseHoldIntent.Place, key: Bool, dictate: Bool = true, ask: Bool = true,
                        trigger: MouseHoldAskTrigger = .modifier) -> MouseHoldIntent? {
        MouseHoldIntent.resolve(place: place, modifierHeld: key, dictateEnabled: dictate, askEnabled: ask, trigger: trigger)
    }

    func testPlainHoldNeverAsksWhenAskNeedsAModifier() {
        XCTAssertEqual(intent(.input, key: false), .dictate)
        XCTAssertNil(intent(.blank, key: false), "认不出的输入框会被判成空白处，这时不能把要输入的话拿去提问")
        XCTAssertNil(intent(.other, key: false))
    }

    func testModifierHoldAlwaysAsksEvenInsideInputs() {
        XCTAssertEqual(intent(.blank, key: true), .ask)
        XCTAssertEqual(intent(.input, key: true), .ask, "整页都是编辑区的 App 里也要能提问")
        XCTAssertNil(intent(.other, key: true), "按钮、链接、视频上松手会触发点击")
        XCTAssertNil(intent(.blank, key: true, ask: false))
        XCTAssertNil(intent(.input, key: true, ask: false), "关掉问 AI 后，带修饰键的长按不能变成口述")
    }

    func testBlankTriggerKeepsTheOldPlaceBasedRule() {
        XCTAssertEqual(intent(.blank, key: false, trigger: .blank), .ask)
        XCTAssertEqual(intent(.input, key: false, trigger: .blank), .dictate)
        XCTAssertNil(intent(.blank, key: true, trigger: .blank))
        XCTAssertNil(intent(.input, key: true, trigger: .blank))
        XCTAssertNil(intent(.input, key: false, dictate: false, trigger: .blank))
    }

    func testAskTriggerDefaultsToModifierAndIgnoresUnknownValues() {
        XCTAssertEqual(MouseHoldPreferences.askTrigger(from: nil), .modifier)
        XCTAssertEqual(MouseHoldPreferences.askTrigger(from: "???"), .modifier)
        XCTAssertEqual(MouseHoldPreferences.askTrigger(from: "blank"), .blank)
    }
}
