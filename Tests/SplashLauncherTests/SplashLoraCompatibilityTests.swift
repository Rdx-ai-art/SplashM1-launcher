import XCTest
@testable import SplashLauncher

final class SplashLoraCompatibilityTests: XCTestCase {
    private func writeConfig(_ config: [String: Any], in dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: config)
        try data.write(to: dir.appendingPathComponent("adapter_config.json"))
    }

    func testDetectsExplicitRoutedExpertTargets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("uncensored-style")
        try writeConfig([
            "target_modules": ["model.language_model.layers.9.linear_attn.out_proj"],
            "target_parameters": [
                "model.language_model.layers.8.mlp.experts.down_proj",
                "model.language_model.layers.9.mlp.experts.down_proj",
            ],
        ], in: dir)
        let hits = SplashLoraCompatibility.routedExpertTargets(in: dir.path)
        XCTAssertEqual(hits?.count, 2)
        XCTAssertTrue(hits?.allSatisfy { $0.contains(".experts.") } ?? false)
    }

    func testCleanAttentionOnlyAdapterPasses() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("clean")
        try writeConfig([
            "target_modules": [
                "model.language_model.layers.0.self_attn.q_proj",
                "model.language_model.layers.0.mlp.shared_expert.down_proj",
            ],
            "target_parameters": NSNull(),
        ], in: dir)
        XCTAssertEqual(SplashLoraCompatibility.routedExpertTargets(in: dir.path), [])
    }

    func testRegexTargetsAreSkippedNotFlagged() throws {
        // Concise-Hermes style: a regex whose negative lookahead mentions
        // experts — it must NOT be flagged (patterns aren't judged).
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("regex-style")
        let regex = "(?:.*?(?:language|text).*?self_attn.*?\\.(?:q_proj|k_proj))"
            + "|(?:\\bmodel\\.layers\\.[\\d]{1,}(?!.*\\.experts\\.\\d)\\..*?\\.(?:q_proj))"
        try writeConfig(["target_modules": regex, "target_parameters": NSNull()], in: dir)
        XCTAssertEqual(SplashLoraCompatibility.routedExpertTargets(in: dir.path), [])
    }

    func testCommaSeparatedStringIsSplitAndJudged() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("csv-style")
        try writeConfig([
            "target_modules": "model.layers.0.mlp.experts.0.down_proj, model.layers.1.self_attn.q_proj",
        ], in: dir)
        let hits = SplashLoraCompatibility.routedExpertTargets(in: dir.path)
        XCTAssertEqual(hits, ["model.layers.0.mlp.experts.0.down_proj"])
    }

    func testMissingOrUnreadableConfigReturnsNil() {
        XCTAssertNil(SplashLoraCompatibility.routedExpertTargets(in: "/nonexistent/path/xyz"))
    }
}