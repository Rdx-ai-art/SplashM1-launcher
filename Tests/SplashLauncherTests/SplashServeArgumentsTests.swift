import XCTest
@testable import SplashLauncher

final class SplashServeArgumentsTests: XCTestCase {

    func testMmprojPassedOnlyForGGUFSources() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        SplashModelDiscovery.resolvedDirectories = [:]
        SplashModelDiscovery.resolvedDraftDirectories = [:]

        let ggufDir = root.appendingPathComponent("Qwen-GGUF")
        try files.createDirectory(at: ggufDir, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: ggufDir.appendingPathComponent("model.gguf"))
        let mlxDir = root.appendingPathComponent("Qwen-MLX")
        try files.createDirectory(at: mlxDir, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: mlxDir.appendingPathComponent("model.safetensors"))

        var configuration = SplashConfiguration()
        configuration.model = "local/Qwen"
        configuration.localMmproj = "/tmp/mmproj-BF16.gguf"
        configuration.localModelDir = ggufDir.path
        XCTAssertTrue(SplashServeArguments.serveArguments(configuration).contains("--mmproj"))

        configuration.localModelDir = mlxDir.path
        XCTAssertFalse(SplashServeArguments.serveArguments(configuration).contains("--mmproj"))
    }

    func testTier1FlagsEmitWhenSet() {
        var configuration = SplashConfiguration()
        configuration.loraAdapter = "/tmp/lora"
        configuration.maxConcurrentRequests = "4"
        configuration.queueSize = "64"
        configuration.gpuShare = "90"
        configuration.decodeGap = "500"
        configuration.offline = true
        configuration.maxRequestSize = "256M"
        configuration.maxImagePixels = "1048576"
        let arguments = SplashServeArguments.serveArguments(configuration)
        XCTAssertTrue(arguments.contains("--lora"))
        XCTAssertTrue(arguments.contains("--max-concurrent-requests"))
        XCTAssertTrue(arguments.contains("--queue-size"))
        XCTAssertTrue(arguments.contains("--gpu-share"))
        XCTAssertTrue(arguments.contains("--decode-gap"))
        XCTAssertTrue(arguments.contains("--offline"))
        XCTAssertTrue(arguments.contains("--max-request-size"))
        XCTAssertTrue(arguments.contains("--max-image-pixels"))
    }

    func testServeArgumentsProducesServeSubcommandAndFlags() {
        let arguments = SplashServeArguments.serveArguments(
            SplashConfiguration(model: "incoai/Qwen3.8-27B-Splash", host: "127.0.0.1", port: 8000)
        )
        XCTAssertEqual(
            arguments,
            [
                "serve",
                "--model", "incoai/Qwen3.8-27B-Splash",
                "--host", "127.0.0.1",
                "--port", "8000",
            ]
        )
    }

    func testServeArgumentsFollowFlagThenValueOrdering() {
        let arguments = SplashServeArguments.serveArguments(
            SplashConfiguration(model: "some/model", host: "0.0.0.0", port: 9999)
        )
        XCTAssertEqual(arguments[0], "serve")
        XCTAssertEqual(arguments[1], "--model")
        XCTAssertEqual(arguments[2], "some/model")
        XCTAssertEqual(arguments[3], "--host")
        XCTAssertEqual(arguments[4], "0.0.0.0")
        XCTAssertEqual(arguments[5], "--port")
        XCTAssertEqual(arguments[6], "9999")
        XCTAssertEqual(arguments.count, 7)
    }

    func testServeArgumentsFromConfiguration() {
        let configuration = SplashConfiguration(
            model: "custom/model",
            host: "10.0.0.1",
            port: 7000
        )
        XCTAssertEqual(
            SplashServeArguments.serveArguments(configuration),
            ["serve", "--model", "custom/model", "--host", "10.0.0.1", "--port", "7000"]
        )
    }

    func testServeArgumentsUsesDefaultConfiguration() {
        XCTAssertEqual(
            SplashServeArguments.serveArguments(SplashConfiguration()),
            [
                "serve",
                "--model", "incoai/Qwen3.8-27B-Splash",
                "--host", "127.0.0.1",
                "--port", "8000",
            ]
        )
    }

    func testOptionalServeFlagsUseExplicitArgumentsWithoutAPIKey() {
        var configuration = SplashConfiguration()
        configuration.servedModelNames = ["alias-one", "alias-two"]
        configuration.defaultReasoningEffort = "xhigh"
        configuration.kvFormat = "bf16"
        configuration.maxMemory = "28G"
        configuration.maxContext = "128K"
        configuration.allowedHosts = ["localhost", "example.local"]
        configuration.maxRequestSize = "256M"
        configuration.maxImagePixels = "1048576"
        configuration.noWebUI = true
        XCTAssertEqual(SplashServeArguments.serveArguments(configuration), [
            "serve", "--model", configuration.model, "--host", "127.0.0.1", "--port", "8000",
            "--served-model-name", "alias-one", "--served-model-name", "alias-two",
            "--default-reasoning-effort", "xhigh", "--kv-format", "bf16",
            "--max-memory", "28G", "--max-context", "128K",
            "--allowed-host", "localhost", "--allowed-host", "example.local",
            "--max-request-size", "256M", "--max-image-pixels", "1048576", "--no-webui"
        ])
    }

    func testPortIsFormattedAsDecimalString() {
        let arguments = SplashServeArguments.serveArguments(
            SplashConfiguration(model: "m", host: "h", port: 1)
        )
        XCTAssertEqual(arguments.last, "1")
    }

    func testSamplingDefaultsUseRepeatableFlagsAndTrimValues() {
        var configuration = SplashConfiguration()
        configuration.samplingTemperature = "0.7"
        configuration.samplingTopK = "40"
        configuration.samplingMinP = " 0.05 "
        configuration.samplingTopP = "   "
        XCTAssertEqual(SplashServeArguments.serveArguments(configuration), [
            "serve", "--model", configuration.model, "--host", "127.0.0.1", "--port", "8000",
            "--sampling-default", "temperature=0.7",
            "--sampling-default", "top_k=40",
            "--sampling-default", "min_p=0.05",
        ])
    }
}
