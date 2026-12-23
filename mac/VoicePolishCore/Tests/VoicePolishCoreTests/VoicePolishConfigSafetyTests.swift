// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class VoicePolishConfigSafetyTests: XCTestCase {
    private var directory: URL!
    private var config: VoicePolishConfig!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        config = VoicePolishConfig(configDir: directory, secrets: InMemorySecretStore())
    }
    override func tearDownWithError() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.configFileURL.path)
        try? FileManager.default.removeItem(at: directory)
    }
    private func corruptBackups() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("config.json.corrupt-") }
    }

    func testDamagedConfigIsBackedUpInsteadOfSilentlyReplaced() throws {
        let damaged = Data(#"{"hot_words":["Typcho"],"term_corr"#.utf8)
        try damaged.write(to: config.configFileURL)
        config.save(value: "qwen", forKey: "polish_provider")

        let backups = try corruptBackups()
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups.first)), damaged)
        let mode = try FileManager.default.attributesOfItem(atPath: XCTUnwrap(backups.first).path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(config.string(forKey: "polish_provider"), "qwen")
    }

    func testSettingsLoadedEarlierSurviveDamageOnDisk() throws {
        config.save(values: ["hot_words": ["Typcho"], "polish_provider": "qwen"])
        try Data("{".utf8).write(to: config.configFileURL)
        XCTAssertEqual(config.string(forKey: "polish_provider"), "qwen", "读到损坏文件时沿用上次有效配置")
        config.save(bool: true, forKey: "sound")
        XCTAssertEqual(config.loadConfig()["hot_words"] as? [String], ["Typcho"])
        XCTAssertTrue(config.bool(forKey: "sound"))
    }

    func testUnreadableConfigIsNeverOverwritten() throws {
        config.save(value: "qwen", forKey: "polish_provider")
        let original = try Data(contentsOf: config.configFileURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: config.configFileURL.path)
        config.save(value: "none", forKey: "polish_provider")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.configFileURL.path)
        XCTAssertEqual(try Data(contentsOf: config.configFileURL), original)
    }

    func testDeletedConfigStartsFreshWithoutRevivingOldValues() throws {
        config.save(value: "qwen", forKey: "polish_provider")
        try FileManager.default.removeItem(at: config.configFileURL)
        XCTAssertNil(config.string(forKey: "polish_provider"))
        config.save(value: "x", forKey: "other")
        XCTAssertEqual(config.loadConfig().count, 1)
        XCTAssertTrue(try corruptBackups().isEmpty)
    }

    func testConcurrentSavesDoNotLoseEachOther() {
        let other = VoicePolishConfig(configDir: directory, secrets: InMemorySecretStore())
        DispatchQueue.concurrentPerform(iterations: 60) { i in
            (i % 2 == 0 ? self.config! : other).save(value: "v", forKey: "key\(i)")
        }
        XCTAssertEqual(config.loadConfig().count, 60)
    }
}
