// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class StatusMenuModelTests: XCTestCase {
    private func input() -> StatusMenuModel.Input {
        StatusMenuModel.Input(shortcut: "Shift+Option", microphones: [.init(id: "mic-1", name: "桌面麦克风")],
                              systemMicrophone: "内置麦克风",
                              languages: [.init(id: "en", name: "英文"), .init(id: "ja", name: "日文")])
    }

    private func recent(_ id: String, original: String? = nil) -> RecentTranscriptionResults.Item {
        .init(id: id, time: "2026-12-24 14:32:00", text: "地点不变", original: original, app: "备忘录")
    }

    private let now = HistoryTimeLabel.date("2026-12-24 15:00:00")!

    private func items(_ input: StatusMenuModel.Input) -> [StatusMenuModel.Item] {
        StatusMenuModel.sections(input, now: now).flatMap(\.items)
    }

    private func item(_ command: StatusMenuModel.Command, _ input: StatusMenuModel.Input) -> StatusMenuModel.Item? {
        items(input).first { $0.command == command }
    }

    func testFirstItemFollowsRecordingState() {
        var state = input()
        XCTAssertEqual(items(state)[0].title, "开始录音")
        XCTAssertEqual(items(state)[0].subtitle, "长按 Shift+Option")
        state.tapToggle = true
        XCTAssertEqual(items(state)[0].subtitle, "长按或单击 Shift+Option")
        state.activity = .recording
        XCTAssertEqual(items(state)[0].title, "停止录音")
        XCTAssertTrue(items(state)[0].isEnabled)
        state.activity = .processing
        XCTAssertFalse(items(state)[0].isEnabled)
    }

    func testAccessibilityWarningOnlyAppearsWhileMissing() {
        var state = input()
        XCTAssertNil(item(.grantAccessibility, state))
        state.accessibilityGranted = false
        XCTAssertNotNil(item(.grantAccessibility, state)?.symbol)
    }

    func testRecentResultsHideTheirTextUnlessPreviewIsOn() {
        var state = input()
        state.recents = [recent("one", original: "嗯地点不变")]
        let hidden = item(.copyResult(id: "one"), state)
        XCTAssertEqual(hidden?.title, "14:32 · 备忘录 · 4 字")
        XCTAssertEqual(hidden?.alternate, .init(title: "复制原文 · 14:32 · 备忘录 · 4 字", command: .copyOriginal(id: "one")))
        state.showsPreview = true
        XCTAssertEqual(item(.copyResult(id: "one"), state)?.title, "地点不变")
    }

    func testOriginalIsOfferedOnlyWhenItDiffers() {
        var state = input()
        state.recents = [recent("one")]
        XCTAssertNil(item(.copyResult(id: "one"), state)?.alternate)
    }

    func testRecentSectionExplainsItselfWhenEmptyOrLoading() {
        var state = input()
        XCTAssertTrue(items(state).contains { $0.title == "还没有转写结果" && !$0.isEnabled })
        state.recentsLoading = true
        XCTAssertTrue(items(state).contains { $0.title == "正在读取…" && !$0.isEnabled })
    }

    func testMicrophoneMenuShowsCurrentDeviceAndMarksTheSelection() {
        var state = input()
        var menu = items(state).first { $0.title == "麦克风" }
        XCTAssertEqual(menu?.subtitle, "系统默认（内置麦克风）")
        XCTAssertEqual(menu?.children.flatMap(\.items).filter(\.isOn).map(\.command), [.selectMicrophone(id: "")])
        state.selectedMicrophone = "mic-1"
        menu = items(state).first { $0.title == "麦克风" }
        XCTAssertEqual(menu?.subtitle, "桌面麦克风")
        XCTAssertEqual(menu?.children.flatMap(\.items).filter(\.isOn).map(\.command), [.selectMicrophone(id: "mic-1")])
    }

    func testUnpluggedMicrophoneIsNamedInsteadOfPretendingToBeSelected() {
        var state = input()
        state.selectedMicrophone = "gone"
        XCTAssertEqual(items(state).first { $0.title == "麦克风" }?.subtitle, "所选设备未连接，暂用内置麦克风")
    }

    func testOutputLanguageFallsBackToFollowingSpeech() {
        var state = input()
        state.outputLanguage = "removed"
        XCTAssertEqual(items(state).first { $0.title == "输出语言" }?.subtitle, "跟随说话语言")
        state.outputLanguage = "ja"
        let menu = items(state).first { $0.title == "输出语言" }
        XCTAssertEqual(menu?.subtitle, "日文")
        XCTAssertEqual(menu?.children.flatMap(\.items).filter(\.isOn).map(\.command), [.selectOutputLanguage(id: "ja")])
    }

    func testCorrectionIsDimmedUntilThereIsSomethingToCorrect() {
        var state = input()
        XCTAssertEqual(item(.correctLastResult, state)?.isEnabled, false)
        state.canCorrectLastResult = true
        XCTAssertEqual(item(.correctLastResult, state)?.isEnabled, true)
    }

    func testStandardCommandsAndUpdateItem() {
        var state = input()
        XCTAssertEqual(item(.openSettings, state)?.key, ",")
        XCTAssertEqual(item(.quit, state)?.key, "q")
        XCTAssertNil(item(.checkForUpdates, state))
        state.updatesAvailable = true
        XCTAssertNotNil(item(.checkForUpdates, state))
        XCTAssertEqual(items(state).last?.command, .quit)
    }
}
