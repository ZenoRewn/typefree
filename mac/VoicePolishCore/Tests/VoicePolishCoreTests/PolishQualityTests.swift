// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class PolishQualityTests: XCTestCase {
    private var directory: URL!
    private var config: VoicePolishConfig!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        config = VoicePolishConfig(configDir: directory, secrets: InMemorySecretStore())
        config.save(value: "azure_openai", forKey: "polish_provider")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private final class Capture: TextGenerating {
        var messages: [[String: String]] = []
        var reply = "ok"
        func generate(task: TextGenerationTask, messages: [[String: String]], onPartial: ((String) -> Void)?,
                      completion: @escaping (Result<TextGenerationResult, Error>) -> Void) -> AIRequestCancelling? {
            self.messages = messages
            completion(.success(TextGenerationResult(text: reply))); return nil
        }
    }
    private func prompts(for text: String, language: OutputLanguage? = nil) -> (system: String, user: String) {
        let capture = Capture()
        AIPolisher(config: config, azureGenerator: capture).polishCloudASROutput(text: text, outputLanguage: language) { _ in }
        return (capture.messages.first?["content"] ?? "", capture.messages.last?["content"] ?? "")
    }

    // MARK: 提示词

    /// 对比实测没有显示新提示词更好，默认必须仍是一直在用的那一版。
    func testDefaultStaysOnTheProvenPrompt() {
        for saved in ["", "unknown", "standard"] {
            config.save(value: saved, forKey: PolishStyle.configKey)
            XCTAssertEqual(PolishStyle.current(config), .standard)
        }
        let request = prompts(for: "我和 WeCare 开了一个 call，说了很多")
        XCTAssertTrue(request.system.contains("同义词不替换"))
        XCTAssertTrue(request.user.contains("as they appear"))
    }

    func testConciseStyleTreatsTranscriptPunctuationAsPauses() {
        config.save(value: "concise", forKey: PolishStyle.configKey)
        let request = prompts(for: "帮我把这个，PR，merge 一下，然后 release note 也更新")
        for rule in ["停顿", "重新断句", "只保留最后", "不要回答", "不要翻译用户输入的语言种类", "否定"] {
            XCTAssertTrue(request.system.contains(rule), rule)
        }
        XCTAssertTrue(request.user.hasPrefix("Keep the original language. Do not translate."))
        XCTAssertFalse(request.user.contains("as they appear"))
    }

    func testTranslationStillOverridesTheNoTranslationRule() throws {
        let english = try XCTUnwrap(OutputLanguage.configured(config: config).first { $0.id == "en" })
        for style in ["standard", "concise"] {
            config.save(value: style, forKey: PolishStyle.configKey)
            XCTAssertTrue(prompts(for: "明天下午开会", language: english).system.contains("「不要翻译用户输入的语言种类」这条不适用"))
        }
    }

    // MARK: 标点收尾

    func testRepeatedPauseMarksCollapseToTheStrongestOne() {
        XCTAssertEqual(PunctuationTidy.clean("好的，，明天，。再说"), "好的，明天。再说")
        XCTAssertEqual(PunctuationTidy.clean("真的吗，？对、，是"), "真的吗？对，是")
        XCTAssertEqual(PunctuationTidy.clean("，那就这样，"), "那就这样")
        XCTAssertEqual(PunctuationTidy.clean("第一段。\n，第二段"), "第一段。\n第二段")
    }

    func testDeliberatePunctuationIsUntouched() {
        for text in ["什么？！", "等等……再说", "a,,b 和 1,000", "分三步：\n1. 打开\n2. 保存", "他说：“好。”", ""] {
            XCTAssertEqual(PunctuationTidy.clean(text), text)
        }
    }

    /// 实时听写和历史页的重试共用同一个收尾。
    func testFinalizeAppliesCorrectionsThenTidies() {
        config.save(values: ["term_corrections": [["target": "Typcho", "variants": ["泰普乔"]]]])
        XCTAssertEqual(AIPolisher(config: config).finalizeOutput("打开泰普乔，，看看，"), "打开Typcho，看看")
    }

    func testPipelineDeliversTidiedText() {
        let capture = Capture(); capture.reply = "登录页面，，有点慢，。"
        let pipeline = VoicePolishPipeline(aiPolisher: AIPolisher(config: config, azureGenerator: capture),
                                           cloudTranscriber: CloudASRTranscriber(config: config), historyEnabled: false)
        let done = expectation(description: "done")
        pipeline.onStateChange = { state in
            if case .done(let text) = state { XCTAssertEqual(text, "登录页面，有点慢。"); done.fulfill() }
        }
        pipeline.processTranscribedText("嗯，登录页面，然后，加载的时候，有点慢", samples: [0], mode: .cloudOnly)
        wait(for: [done], timeout: 3)
    }
}
