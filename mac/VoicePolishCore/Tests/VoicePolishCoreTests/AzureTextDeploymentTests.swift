// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class AzureTextDeploymentTests: XCTestCase {
    private func deployment(_ name: String, _ model: String, _ version: String, format: String = "OpenAI",
                            chat: String = "true", state: String = "Succeeded") -> [String: Any] {
        ["name": name, "properties": ["provisioningState": state, "capabilities": ["chatCompletion": chat],
                                       "model": ["name": model, "version": version, "format": format]]]
    }

    func testFindsTheResourceBehindTheConfiguredAddress() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            ["name": "other", "resourceGroup": "g1", "properties": ["endpoint": "https://other.openai.azure.com/"]],
            ["name": "mine", "resourceGroup": "g2", "properties": ["endpoint": "https://mine.cognitiveservices.azure.com/",
                "endpoints": ["OpenAI Language Model Instance API": "https://Mine.openai.azure.com/"]]],
        ])
        let found = AzureTextDeployment.resource(in: data, endpoint: "https://mine.openai.azure.com/openai/v1")
        XCTAssertEqual(found?.name, "mine"); XCTAssertEqual(found?.group, "g2")
        XCTAssertNil(AzureTextDeployment.resource(in: data, endpoint: "https://absent.openai.azure.com"))
        XCTAssertNil(AzureTextDeployment.resource(in: Data("oops".utf8), endpoint: "https://mine.openai.azure.com"))
    }

    func testOnlyUsableChatDeploymentsNewestFirstWithSlowOnesLast() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            deployment("gpt-4.1-mini", "gpt-4.1-mini", "2025-04-14"),
            deployment("gpt-6.1-sol", "gpt-6.1-sol", "2026-09-29"),
            deployment("gpt-6-luna", "gpt-6-luna", "2026-09-22"),
            deployment("tidy", "gpt-6.1-terra", "2026-10-26"),
            deployment("gpt-transcribe", "gpt-transcribe", "2026-07-28", chat: "false"),
            deployment("grok", "grok-4.7", "1", format: "xAI"),
            deployment("broken", "gpt-6-luna", "2026-09-22", state: "Failed"),
        ])
        let list = AzureTextDeployment.parse(data)
        XCTAssertEqual(list.map(\.name), ["tidy", "gpt-6-luna", "gpt-4.1-mini", "gpt-6.1-sol"])
        XCTAssertEqual(list.map(\.family), ["reasoning", "reasoning", "standard", "reasoning"])
        XCTAssertEqual(list[0].title, "tidy（gpt-6.1-terra）")
        XCTAssertEqual(list[1].title, "gpt-6-luna")
        XCTAssertTrue(list[3].title.contains("不能关闭推理"))
        XCTAssertTrue(AzureTextDeployment.parse(Data("oops".utf8)).isEmpty)
    }
}
