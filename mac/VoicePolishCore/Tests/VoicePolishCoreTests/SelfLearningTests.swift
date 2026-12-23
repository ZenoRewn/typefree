// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class CorrectionExtractorTests: XCTestCase {
    func testFindsMisheardTermsAndIgnoresContentChanges() {
        XCTAssertEqual(CorrectionExtractor.corrections(original: "用 Cloud Code 改一下", edited: "用 Claude Code 改一下"),
                       [LearnedCorrection(target: "Claude", variant: "Cloud")])
        XCTAssertEqual(CorrectionExtractor.corrections(original: "买个玉米吧", edited: "买个域名吧"),
                       [LearnedCorrection(target: "域名", variant: "玉米")])
        XCTAssertTrue(CorrectionExtractor.corrections(original: "周四开会", edited: "周三开会").isEmpty)
        XCTAssertTrue(CorrectionExtractor.corrections(original: "帮我看一下。", edited: "帮我看一下").isEmpty)
    }

    func testTaughtCorrectionsSkipTheSoundCheck() {
        XCTAssertEqual(CorrectionExtractor.corrections(original: "联系小王", edited: "联系老李", requireSoundAlike: false),
                       [LearnedCorrection(target: "老李", variant: "小王")])
    }
}

final class DeliveredEditTrackerTests: XCTestCase {
    private let delivered = "我们用 Cloud Code 重构登录模块，明天上线。"

    func testKeepsTheEditWhenTheFieldIsClearedBySending() {
        var tracker = DeliveredEditTracker(delivered: delivered)
        XCTAssertEqual(tracker.observe("我们用 Claude Code 重构登录模块，明天上线。"), .edited)
        XCTAssertEqual(tracker.observe(""), .gone)
        XCTAssertEqual(tracker.finalText, "我们用 Claude Code 重构登录模块，明天上线。")
    }

    func testTheNextMessageDoesNotReplaceTheEdit() {
        var tracker = DeliveredEditTracker(delivered: delivered)
        _ = tracker.observe("我们用 Claude Code 重构登录模块，明天上线。")
        XCTAssertEqual(tracker.observe("好的，收到"), .gone)
        XCTAssertEqual(tracker.finalText, "我们用 Claude Code 重构登录模块，明天上线。")
    }

    func testUndoneEditCountsAsUnchanged() {
        var tracker = DeliveredEditTracker(delivered: delivered)
        _ = tracker.observe("我们用 Claude Code 重构登录模块，明天上线。")
        XCTAssertEqual(tracker.observe(delivered), .unchanged)
        XCTAssertEqual(tracker.finalText, delivered)
    }
}

final class WobblyTermMinerTests: XCTestCase {
    private let common: (String) -> Bool = { ["cloud", "form", "from", "in"].contains($0) }
    private func sample(_ asr: String, _ output: String? = nil) -> WobblyTermMiner.Sample { .init(asr: asr, output: output ?? asr) }

    private func mine(_ samples: [WobblyTermMiner.Sample], existing: Set<String> = [], dismissed: Set<String> = [], capacity: Int = 10) -> [String] {
        WobblyTermMiner.terms(from: samples, existingLowercased: existing, dismissedLowercased: dismissed,
                              capacity: capacity, isCommonWord: common)
    }

    func testLearnsTermsTheTidyingStepKeepsRepairing() {
        let samples = [sample("打开 Cloud 看看", "打开 Claude 看看"), sample("问问 Clode", "问问 Claude")]
        XCTAssertEqual(mine(samples), ["Claude"])
        XCTAssertEqual(mine([samples[0]]), [], "one repair may be a coincidence")
    }

    func testLearnsTheUsualSpellingWhenRecognitionWobbles() {
        let right = Array(repeating: sample("部署到 Kubernetes 上"), count: 3)
        XCTAssertEqual(mine(right + [sample("重启 Kubernets")]), ["Kubernetes"])
        XCTAssertEqual(mine(right), [], "always recognised correctly: nothing to gain")
    }

    func testNeverLearnsCommonKnownOrDismissedWords() {
        let repairs = [sample("the form me", "the from me"), sample("a form you", "a from you")]
        XCTAssertEqual(mine(repairs), [])
        let claude = [sample("用 Clode", "用 Claude"), sample("开 Clode", "开 Claude")]
        XCTAssertEqual(mine(claude, existing: ["claude"]), [])
        XCTAssertEqual(mine(claude, dismissed: ["claude"]), [])
        XCTAssertEqual(mine(claude, capacity: 0), [])
    }

    func testAMisspellingOfAKnownWordIsNotLearned() {
        let samples = Array(repeating: sample("打开 Claudee"), count: 3) + [sample("打开 Claudeee")]
        XCTAssertEqual(mine(samples, existing: ["claude"]), [])
    }

    func testATermMisheardEveryTimeIsLearnedInItsRepairedForm() {
        let repair = sample("打开 Tapcho", "打开 Typcho")
        XCTAssertEqual(mine([repair, repair]), ["Typcho"])
    }

    func testOnlyTheDominantSpellingOfATermIsLearned() {
        let right = Array(repeating: sample("部署 Kubernetes"), count: 5)
        let wrong = Array(repeating: sample("部署 Kubernets"), count: 3) + [sample("部署 Kubernts")]
        XCTAssertEqual(mine(right + wrong), ["Kubernetes"])
        let damaged = [sample("重启 Kubernetes", "重启 Kubernets"), sample("查看 Kubernetes", "查看 Kubernets")]
        XCTAssertEqual(mine(right + damaged), ["Kubernetes"], "a slip of the tidying step must not become vocabulary")
    }

    func testChineseTermsNeedMoreEvidence() {
        let repair = sample("续费玉米", "续费域名")
        XCTAssertEqual(mine([repair, repair]), [])
        XCTAssertEqual(mine([repair, repair, repair]), ["域名"])
    }
}

final class VocabularyHintsTests: XCTestCase {
    func testPointsOutOnlyWordsThatMayHaveBeenMisheard() {
        let hints = VocabularyHints.find(in: "用 Cloud 改一下玉米解析", words: ["Claude", "域名", "Kubernetes"], observed: [])
        XCTAssertEqual(hints, [LearnedCorrection(target: "Claude", variant: "Cloud"), LearnedCorrection(target: "域名", variant: "玉米")])
        XCTAssertEqual(VocabularyHints.find(in: "Claude 和域名都对", words: ["Claude", "域名"], observed: []), [])
        XCTAssertEqual(VocabularyHints.find(in: "get code from the course", words: ["Git", "Claude", "Cursor"], observed: []), [])
    }

    func testACorrectionSeenOnceAlreadyHelps() {
        let once = LearnedCorrection(target: "Claude", variant: "克劳德")
        XCTAssertEqual(VocabularyHints.find(in: "打开克劳德", words: [], observed: [once]), [once])
        XCTAssertEqual(VocabularyHints.find(in: "打开终端", words: [], observed: [once]), [])
    }

    func testPromptIsAbsentWithoutHintsAndLeavesTheDecisionToContext() {
        XCTAssertNil(VocabularyHints.promptSection([]))
        let section = VocabularyHints.promptSection([LearnedCorrection(target: "Claude", variant: "Cloud")])
        XCTAssertTrue(section?.contains("「Cloud」可能是「Claude」") == true)
        XCTAssertTrue(section?.contains("上下文") == true)
    }
}

final class EditHabitsTests: XCTestCase {
    private let text = "今天下午三点开会，记得带电脑。"
    private var trimmed: String { String(text.dropLast()) }

    func testRepeatedlyRemovedFinalPeriodBecomesAHabitOfThatSceneOnly() {
        var habits = EditHabits()
        for _ in 0..<2 { habits.record(delivered: text, final: trimmed, scene: .chat) }
        XCTAssertNil(habits.promptSection(for: .chat))
        habits.record(delivered: text, final: trimmed, scene: .chat)
        XCTAssertTrue(habits.promptSection(for: .chat)?.contains("句号") == true)
        XCTAssertNil(habits.promptSection(for: .writing))
    }

    func testTextAcceptedAsIsCountsAgainstAHabit() {
        var habits = EditHabits()
        for _ in 0..<3 { habits.record(delivered: text, final: trimmed, scene: .chat) }
        for _ in 0..<3 { habits.record(delivered: text, final: text, scene: .chat) }
        XCTAssertNil(habits.promptSection(for: .chat))
    }

    func testAddingThePeriodBackUnlearnsTheHabit() {
        var habits = EditHabits()
        for _ in 0..<3 { habits.record(delivered: text, final: trimmed, scene: .chat) }
        for _ in 0..<2 { habits.record(delivered: trimmed, final: text, scene: .chat) }
        XCTAssertNil(habits.promptSection(for: .chat))
    }

    func testListsAndParagraphs() {
        let list = "要做三件事：\n1. 改登录\n2. 写测试\n3. 发版本"
        let flat = "要做三件事：改登录、写测试、发版本"
        XCTAssertEqual(EditHabits.observations(delivered: list, final: flat)[.avoidsLists], true)
        XCTAssertEqual(EditHabits.observations(delivered: list, final: list)[.avoidsLists], false)
        XCTAssertEqual(EditHabits.observations(delivered: "第一段内容。\n\n第二段内容。", final: "第一段内容。第二段内容。")[.joinsParagraphs], true)
    }

    func testCuttingTheTextShortIsNotAFormattingHabit() {
        XCTAssertNil(EditHabits.observations(delivered: text, final: "今天下午三点开会")[.dropsFinalPeriod])
    }

    func testOnlyCountersAreStored() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        var habits = EditHabits()
        for _ in 0..<3 { habits.record(delivered: text, final: trimmed, scene: .chat) }
        habits.save(to: url)
        XCTAssertFalse(String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("开会"))
        XCTAssertEqual(EditHabits.load(from: url), habits)
        XCTAssertEqual(habits.summaries, ["聊天对话：最后一句末尾不加句号"])
    }
}

/// What was learned must actually reach the tidying request.
final class LearnedPromptTests: XCTestCase {
    private final class Capture: TextGenerating {
        var system = ""
        func generate(task: TextGenerationTask, messages: [[String: String]], onPartial: ((String) -> Void)?,
                      completion: @escaping (Result<TextGenerationResult, Error>) -> Void) -> AIRequestCancelling? {
            system = messages.first?["content"] ?? ""
            completion(.success(TextGenerationResult(text: "ok"))); return nil
        }
    }
    private var directory: URL!
    private var config: VoicePolishConfig!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        config = VoicePolishConfig(configDir: directory, secrets: InMemorySecretStore())
        config.save(values: ["polish_provider": "azure_openai"])
    }
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private func system(for text: String, app: String = "微信") -> String {
        let capture = Capture()
        let polisher = AIPolisher(config: config, azureGenerator: capture)
        polisher.polishLogAppNameProvider = { app }
        polisher.polishCloudASROutput(text: text) { _ in }
        return capture.system
    }

    func testMisheardVocabularyIsPointedOutOnlyWhenSuspected() {
        let plain = system(for: "明天开会")
        config.save(values: ["term_corrections": [["target": "Claude", "variants": [String](), "source": "auto"]]])
        XCTAssertEqual(system(for: "明天开会"), plain)
        XCTAssertTrue(system(for: "打开 Clode").contains("「Clode」可能是「Claude」"))
    }

    func testACorrectionMadeOnceIsUsedBeforeItBecomesARule() {
        config.save(values: ["term_correction_learning_candidates": [["target": "Claude", "variant": "克劳德", "count": 1, "last_seen": "2026-12-23"]]])
        XCTAssertTrue(system(for: "打开克劳德").contains("「克劳德」可能是「Claude」"))
    }

    func testEditHabitsApplyInTheirSceneAndFollowTheMasterSwitch() {
        var habits = EditHabits()
        for _ in 0..<3 { habits.record(delivered: "三点开会，带电脑。", final: "三点开会，带电脑", scene: .chat) }
        habits.save(to: EditHabits.fileURL(for: config))
        XCTAssertTrue(system(for: "明天开会").contains("末尾不加句号"))
        XCTAssertFalse(system(for: "明天开会", app: "Notion").contains("末尾不加句号"))
        config.save(bool: false, forKey: "term_corrections_auto_learn_enabled")
        XCTAssertFalse(system(for: "明天开会").contains("末尾不加句号"))
    }
}
