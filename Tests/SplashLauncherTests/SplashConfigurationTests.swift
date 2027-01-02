import Foundation
import XCTest
@testable import SplashLauncher

final class SplashConfigurationTests: XCTestCase {
    func testConfigurationValidation() {
        var configuration = SplashConfiguration()
        XCTAssertNil(configuration.validationError)
        configuration.model = "bad model"
        XCTAssertNotNil(configuration.validationError)
        configuration.model = "incoai/Qwen3.8-27B-Splash"
        configuration.port = 0
        XCTAssertNotNil(configuration.validationError)
        configuration.port = 8000
        configuration.maxContext = "999999999999999999999K"
        XCTAssertNotNil(configuration.validationError)
        configuration.maxContext = "128K"
        configuration.maxImagePixels = "2"
        XCTAssertNotNil(configuration.validationError)
        configuration.maxImagePixels = "1048576"
        configuration.servedModelNames = ["bad?alias"]
        XCTAssertNotNil(configuration.validationError)
        configuration.servedModelNames = ["good-alias"]
        XCTAssertNil(configuration.validationError)
        configuration.kvFormat = "nvfp4"
        XCTAssertNil(configuration.validationError)
        configuration.kvFormat = "q4"
        XCTAssertNotNil(configuration.validationError)
        configuration.kvFormat = "int8"
        XCTAssertNil(configuration.validationError)
    }

    func testConfigurationRoundTripsWithoutSecrets() throws {
        var configuration = SplashConfiguration()
        configuration.maxContext = "128K"
        configuration.noWebUI = true
        let data = try JSONEncoder().encode(configuration)
        XCTAssertEqual(try JSONDecoder().decode(SplashConfiguration.self, from: data), configuration)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("apiKey"))
    }

    func testModelVariantsMatchSplashSelectionSyntax() {
        var configuration = SplashConfiguration()
        for model in ["incoai/Qwen3.8-27B-Splash", "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M", "prism-ml/Ternary-Bonsai-2-27B-gguf:PQ2_0"] {
            configuration.model = model
            XCTAssertNil(configuration.validationError, model)
            XCTAssertEqual(SplashServeArguments.serveArguments(configuration)[2], model)
        }
        for model in ["", "owner/repo:", "owner/repo:Q4:extra", "owner/repo:../file", "owner/repo:_Q4", "owner/repo:Q4\n", "owner/repo.git:Q4", "owner/repo:Q4 --host", "owner/repo:" + String(repeating: "a", count: 65)] {
            configuration.model = model
            XCTAssertNotNil(configuration.validationError, model)
        }
    }

    func testQwenReasoningChoicesAndNormalization() {
        var configuration = SplashConfiguration()
        XCTAssertEqual(configuration.reasoningEfforts, ["none", "low", "medium", "xhigh"])
        configuration.defaultReasoningEffort = "high"
        XCTAssertNotNil(configuration.validationError)
        configuration.normalizeReasoningEffort()
        XCTAssertEqual(configuration.defaultReasoningEffort, "")
        XCTAssertFalse(SplashServeArguments.serveArguments(configuration).contains("--default-reasoning-effort"))
        configuration.defaultReasoningEffort = "xhigh"
        XCTAssertNil(configuration.validationError)
        configuration.model = "incoai/Qwen3.6-35B-A3B-Splash"
        XCTAssertEqual(configuration.reasoningEfforts, ["none", "high"])
        configuration.normalizeReasoningEffort()
        XCTAssertEqual(configuration.defaultReasoningEffort, "")
        for effort in configuration.reasoningEfforts {
            configuration.defaultReasoningEffort = effort
            XCTAssertNil(configuration.validationError)
            XCTAssertEqual(SplashServeArguments.serveArguments(configuration).last, effort)
        }
        XCTAssertEqual(configuration.reasoningLabel("high"), "Thinking on")
        configuration.model = "other/model"
        XCTAssertEqual(configuration.reasoningEfforts.count, 7)
        XCTAssertNil(configuration.reasoningGuide)
    }

    func testDeclaredReasoningLevelsReplaceGenericDefaults() {
        SplashModelDiscovery.reasoningMetadata["local/Qwen4-35B-A3B"] =
            SplashModelDiscovery.Reasoning(thinks: true, efforts: ["low", "high", "xhigh"], defaultEffort: "high")
        defer { SplashModelDiscovery.reasoningMetadata = [:] }
        var configuration = SplashConfiguration()
        configuration.model = "local/Qwen4-35B-A3B"
        XCTAssertEqual(configuration.reasoningEfforts, ["none", "low", "high", "xhigh"])
        XCTAssertEqual(configuration.reasoningGuide,
                       "Model default: High. Choose thinking off, Low, High, or Extra high.")
        XCTAssertEqual(configuration.reasoningLabel("none"), "Thinking off")
        XCTAssertEqual(configuration.reasoningLabel("xhigh"), "Extra high")
        for effort in configuration.reasoningEfforts {
            configuration.defaultReasoningEffort = effort
            XCTAssertNil(configuration.validationError, effort)
        }
        // A saved generic level maps onto the real one instead of being dropped.
        configuration.defaultReasoningEffort = "max"
        configuration.normalizeReasoningEffort()
        XCTAssertEqual(configuration.defaultReasoningEffort, "xhigh")
        configuration.defaultReasoningEffort = "minimal"
        configuration.normalizeReasoningEffort()
        XCTAssertEqual(configuration.defaultReasoningEffort, "low")
        configuration.defaultReasoningEffort = "medium"
        configuration.normalizeReasoningEffort()
        XCTAssertEqual(configuration.defaultReasoningEffort, "high")
        configuration.defaultReasoningEffort = "bogus"
        configuration.normalizeReasoningEffort()
        XCTAssertEqual(configuration.defaultReasoningEffort, "")
    }

    func testDeclaredNonThinkingModelOmitsNoneAndGuideFallsBack() {
        SplashModelDiscovery.reasoningMetadata["local/NoThink"] =
            SplashModelDiscovery.Reasoning(thinks: false, efforts: ["low"], defaultEffort: "")
        defer { SplashModelDiscovery.reasoningMetadata = [:] }
        var configuration = SplashConfiguration()
        configuration.model = "local/NoThink"
        XCTAssertEqual(configuration.reasoningEfforts, ["low"])
        XCTAssertEqual(configuration.reasoningGuide, "Choose Low.")
        configuration.defaultReasoningEffort = "high"
        XCTAssertNotNil(configuration.validationError)
        configuration.normalizeReasoningEffort()
        XCTAssertEqual(configuration.defaultReasoningEffort, "")
        XCTAssertNil(configuration.validationError)
    }

    func testNewOptionalFieldsRoundTripAndLegacyDecode() throws {
        var configuration = SplashConfiguration()
        configuration.loraAdapter = "/tmp/lora"
        configuration.maxConcurrentRequests = "4"
        configuration.queueSize = "64"
        configuration.gpuShare = "90"
        configuration.decodeGap = "500"
        configuration.offline = true
        configuration.loraDirectory = "/tmp/lora-dir"
        configuration.samplingPresets = [SplashConfiguration.SamplingPreset(name: "X", values: ["temperature": "0.5"])]
        configuration.samplingPresetSelection = "X"
        let roundTripped = try JSONDecoder().decode(
            SplashConfiguration.self, from: try JSONEncoder().encode(configuration))
        XCTAssertEqual(roundTripped, configuration)

        // JSON saved by older builds lacks the new keys entirely; decoding must
        // succeed with them nil rather than resetting all settings.
        let data = try JSONEncoder().encode(SplashConfiguration())
        var dict = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        for key in ["loraAdapter", "loraDirectory", "maxConcurrentRequests", "queueSize", "gpuShare", "decodeGap", "offline", "samplingPresets", "samplingPresetSelection"] {
            dict.removeValue(forKey: key)
        }
        let legacy = try JSONDecoder().decode(
            SplashConfiguration.self, from: try JSONSerialization.data(withJSONObject: dict))
        XCTAssertNil(legacy.loraAdapter)
        XCTAssertNil(legacy.offline)
    }

    func testSamplingPresetsRoundTripAndApply() throws {
        var configuration = SplashConfiguration()
        configuration.samplingTemperature = "0.6"
        configuration.samplingTopP = " 0.90 "
        XCTAssertEqual(configuration.currentSamplingValues, ["temperature": "0.6", "top_p": "0.90"])

        let preset = SplashConfiguration.SamplingPreset(name: "Coding",
                                                        values: configuration.currentSamplingValues)
        configuration.samplingPresets = [preset]
        configuration.samplingTemperature = "9.9"  // drift away from the preset

        // Re-applying restores the combination and clears absent parameters.
        configuration.applySamplingPreset(preset)
        XCTAssertEqual(configuration.samplingTemperature, "0.6")
        XCTAssertEqual(configuration.samplingTopP, "0.90")
        XCTAssertNil(configuration.samplingTopK)

        // Codable round-trip.
        let data = try JSONEncoder().encode(configuration)
        let decoded = try JSONDecoder().decode(SplashConfiguration.self, from: data)
        XCTAssertEqual(decoded.samplingPresets, [preset])

        // Clearing empties every field so the family defaults apply.
        configuration.clearSampling()
        XCTAssertTrue(configuration.currentSamplingValues.isEmpty)
    }

    func testDefaults() {
        let configuration = SplashConfiguration()
        XCTAssertEqual(configuration.model, "incoai/Qwen3.8-27B-Splash")
        XCTAssertEqual(configuration.host, "127.0.0.1")
        XCTAssertEqual(configuration.port, 8000)
    }

    func testSettingsSavedByOlderBuildsStillDecode() throws {
        // Schema without the sampling fields and without later optional keys:
        // decoding must succeed instead of throwing keyNotFound and resetting
        // every setting. This is why new fields stay optional.
        let olderSchema = Data(#"{"model":"incoai/Qwen3.8-27B-Splash","host":"127.0.0.1","port":8000,"servedModelNames":[],"defaultReasoningEffort":"","kvFormat":"int8","maxMemory":"","maxContext":"","allowedHosts":[],"maxRequestSize":"","maxImagePixels":"","noWebUI":false,"customFlags":[],"idleRelease":"","maxCacheDisk":"","persistentCache":false,"thinkingTokenBudget":"","requestTimeout":"","localModelId":"","localModelDir":"","localDraftModel":"","localMmproj":""}"#.utf8)
        let configuration = try JSONDecoder().decode(SplashConfiguration.self, from: olderSchema)
        XCTAssertEqual(configuration.port, 8000)
        XCTAssertNil(configuration.samplingTemperature)
        XCTAssertNil(configuration.samplingMinP)
        XCTAssertNil(configuration.validationError)
    }

    func testSamplingValidationAndRoundTrip() throws {
        var configuration = SplashConfiguration()
        configuration.samplingTemperature = "0.7"
        configuration.samplingTopP = "0.95"
        configuration.samplingTopK = "40"
        configuration.samplingMinP = "0.05"
        XCTAssertNil(configuration.validationError)
        let data = try JSONEncoder().encode(configuration)
        XCTAssertEqual(try JSONDecoder().decode(SplashConfiguration.self, from: data), configuration)
        configuration.samplingTemperature = "hot"
        XCTAssertNotNil(configuration.validationError)
        configuration.samplingTemperature = "0.7"
        configuration.samplingTopK = "40.5"
        XCTAssertNotNil(configuration.validationError)
        configuration.samplingTopK = "40"
        XCTAssertNil(configuration.validationError)
    }
}
