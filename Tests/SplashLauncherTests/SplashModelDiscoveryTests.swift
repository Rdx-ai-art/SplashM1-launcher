import Foundation
import XCTest
@testable import SplashLauncher

final class SplashModelDiscoveryTests: XCTestCase {
    func testSameFamilyVariantsGetUniqueIDs() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let models = root.appendingPathComponent("models")
        let selections = models.appendingPathComponent(".selections")
        try files.createDirectory(at: selections, withIntermediateDirectories: true)
        // Two assemblies of the same family: the original quant and an abliterated one.
        for (hash, source) in [
            ("a", "/Users/x/.omlx/models/unsloth/Qwen4-35B-A3B-GGUF/UD-Q4_K_XL"),
            ("b", "/Users/x/.omlx/models/SC117/Qwen4-35B-A3B-abliterated-UD-GGUF/UD-IQ4_XS"),
        ] {
            let bundle = root.appendingPathComponent("bundle-\(hash)")
            try files.createDirectory(at: bundle, withIntermediateDirectories: true)
            let json = "{\"model\": \"\(source)\", \"family\": \"Qwen4-35B-A3B\"}"
            try Data(json.utf8).write(to: bundle.appendingPathComponent("model.json"))
            try files.createSymbolicLink(at: selections.appendingPathComponent(hash), withDestinationURL: bundle)
        }
        let found = SplashModelDiscovery.installedModels(in: models)
        XCTAssertEqual(found, [
            "local/Qwen4-35B-A3B-UD-IQ4_XS",
            "local/Qwen4-35B-A3B-UD-Q4_K_XL",
        ])
        // Each ID maps back to its own source directory.
        XCTAssertEqual(SplashModelDiscovery.resolvedDirectories["local/Qwen4-35B-A3B-UD-Q4_K_XL"],
                       "/Users/x/.omlx/models/unsloth/Qwen4-35B-A3B-GGUF/UD-Q4_K_XL")
        XCTAssertEqual(SplashModelDiscovery.resolvedDirectories["local/Qwen4-35B-A3B-UD-IQ4_XS"],
                       "/Users/x/.omlx/models/SC117/Qwen4-35B-A3B-abliterated-UD-GGUF/UD-IQ4_XS")
    }

    func testSingleRepoFamilyStaysCleanLocalFamilyID() {
        XCTAssertEqual(SplashModelDiscovery.localID(source: "/x/incoai/Qwen3.8-27B", family: "Qwen3.8-27B"),
                       "local/Qwen3.8-27B")
        XCTAssertEqual(SplashModelDiscovery.localID(source: "/x/owner/Qwen4-35B-A3B-GGUF", family: "Qwen4-35B-A3B"),
                       "local/Qwen4-35B-A3B-GGUF")
    }

    func testUnanchoredUserPathsStayReadable() {
        // Real-world local sources are arbitrary user directories, not rooted at the
        // models root — the family-named component must still anchor the ID.
        XCTAssertEqual(SplashModelDiscovery.localID(source: "/Users/x/Documents/Models/Qwen4-35B-A3B-DFlash2",
                                                    family: "Qwen4-35B-A3B"),
                       "local/Qwen4-35B-A3B-DFlash2")
        XCTAssertEqual(SplashModelDiscovery.localID(source: "/Users/x/Documents/Models/Qwen4-35B-A3B",
                                                    family: "Qwen4-35B-A3B"),
                       "local/Qwen4-35B-A3B")
        XCTAssertEqual(SplashModelDiscovery.localID(source: "/Users/x/Documents/Models/Qwen4-35B-A3B-abliterated/UD-IQ4_XS",
                                                    family: "Qwen4-35B-A3B"),
                       "local/Qwen4-35B-A3B-UD-IQ4_XS")
        // No component mentions the family: the last component keeps sources distinct.
        XCTAssertEqual(SplashModelDiscovery.localID(source: "/Users/x/Documents/Models/Other-Repo",
                                                    family: "Qwen4-35B-A3B"),
                       "local/Qwen4-35B-A3B-Other-Repo")
    }

    func testParsesReasoningMetadataFromSelectionsAndResolved() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? files.removeItem(at: root)
            SplashModelDiscovery.reasoningMetadata = [:]
        }
        let models = root.appendingPathComponent("models")
        let selected = root.appendingPathComponent("selected-cache")
        try files.createDirectory(at: selected, withIntermediateDirectories: true)
        let json = """
        {"model": "/tmp/source/Qwen4-35B-A3B-GGUF/UD-Q4_K_XL", "family": "Qwen4-35B-A3B", \
        "reasoning": {"default": "high", "efforts": ["low", "high", "xhigh"], "thinks": true}}
        """
        try Data(json.utf8).write(to: selected.appendingPathComponent("model.json"))
        try files.createDirectory(at: models.appendingPathComponent(".selections"), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: models.appendingPathComponent(".selections/hash"), withDestinationURL: selected)
        // An unselected assembly under .resolved with the same family but unknown effort names.
        let unselected = models.appendingPathComponent(".resolved/other")
        try files.createDirectory(at: unselected, withIntermediateDirectories: true)
        let otherJSON = """
        {"model": "/tmp/source/Other", "family": "Other-7B", \
        "reasoning": {"default": "bogus", "efforts": ["low", "nonsense"], "thinks": false}}
        """
        try Data(otherJSON.utf8).write(to: unselected.appendingPathComponent("model.json"))

        XCTAssertEqual(SplashModelDiscovery.installedModels(in: models), ["local/Other-7B-Other", "local/Qwen4-35B-A3B-UD-Q4_K_XL"])
        XCTAssertEqual(SplashModelDiscovery.reasoningMetadata["local/Qwen4-35B-A3B-UD-Q4_K_XL"],
                       SplashModelDiscovery.Reasoning(thinks: true, efforts: ["low", "high", "xhigh"], defaultEffort: "high"))
        XCTAssertEqual(SplashModelDiscovery.reasoningMetadata["local/Other-7B-Other"],
                       SplashModelDiscovery.Reasoning(thinks: false, efforts: ["low"], defaultEffort: ""))
        XCTAssertNil(SplashModelDiscovery.reasoningMetadata["missing/model"])
    }

    func testReasoningMetadataAbsentWithoutReasoningField() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let models = root.appendingPathComponent("models")
        let cached = root.appendingPathComponent("cached")
        try files.createDirectory(at: cached, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: cached.appendingPathComponent("model.json"))
        try files.createDirectory(at: models.appendingPathComponent(".selections"), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: models.appendingPathComponent(".selections/hash"), withDestinationURL: cached)
        XCTAssertEqual(SplashModelDiscovery.installedModels(in: models), [])
        XCTAssertTrue(SplashModelDiscovery.reasoningMetadata.isEmpty)
    }

    func testTypedIdRenameCarriesReasoningMetadata() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? files.removeItem(at: root)
            SplashModelDiscovery.reasoningMetadata = [:]
        }
        let models = root.appendingPathComponent("models")
        let selections = models.appendingPathComponent(".selections")
        try files.createDirectory(at: selections, withIntermediateDirectories: true)
        let source = "/Users/x/.omlx/models/unsloth/Qwen4-35B-A3B-GGUF/UD-Q4_K_XL"
        let bundle = root.appendingPathComponent("bundle")
        try files.createDirectory(at: bundle, withIntermediateDirectories: true)
        let json = """
        {"model": "\(source)", "family": "Qwen4-35B-A3B", \
        "reasoning": {"default": "high", "efforts": ["low", "high"], "thinks": true}}
        """
        try Data(json.utf8).write(to: bundle.appendingPathComponent("model.json"))
        try files.createSymbolicLink(at: selections.appendingPathComponent("hash"), withDestinationURL: bundle)

        let found = SplashModelDiscovery.installedModels(in: models,
                                                         localModelId: "local/my-q4",
                                                         localModelDir: source)
        XCTAssertEqual(found, ["local/my-q4"])
        XCTAssertEqual(SplashModelDiscovery.reasoningMetadata["local/my-q4"],
                       SplashModelDiscovery.Reasoning(thinks: true, efforts: ["low", "high"], defaultEffort: "high"))
    }

    func testHubPackageDirectoriesParseReasoningMetadata() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? files.removeItem(at: root)
            SplashModelDiscovery.reasoningMetadata = [:]
        }
        let models = root.appendingPathComponent("models")
        let owner = models.appendingPathComponent("dicksondickson")
        let cached = root.appendingPathComponent("cached")
        try files.createDirectory(at: cached, withIntermediateDirectories: true)
        let json = """
        {"model": "dicksondickson/Swift-1.5-Qwen3.8-27b-oQ6e-bf16-mtp-MLX", \
        "reasoning": {"default": "xhigh", "efforts": ["low", "medium", "xhigh"], "thinks": true}}
        """
        try Data(json.utf8).write(to: cached.appendingPathComponent("model.json"))
        try files.createDirectory(at: owner, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: owner.appendingPathComponent("Swift-1.5-Qwen3.8-27b-oQ6e-bf16-mtp-MLX"),
                                     withDestinationURL: cached)
        let found = SplashModelDiscovery.installedModels(in: models)
        XCTAssertEqual(found, ["dicksondickson/Swift-1.5-Qwen3.8-27b-oQ6e-bf16-mtp-MLX"])
        XCTAssertEqual(SplashModelDiscovery.reasoningMetadata["dicksondickson/Swift-1.5-Qwen3.8-27b-oQ6e-bf16-mtp-MLX"],
                       SplashModelDiscovery.Reasoning(thinks: true, efforts: ["low", "medium", "xhigh"], defaultEffort: "xhigh"))
    }

    func testIsGGUFModelDetectsWeightsAtAnyBoundedDepth() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        // A .gguf file source counts directly.
        let file = root.appendingPathComponent("model.gguf")
        try Data("x".utf8).write(to: file)
        XCTAssertTrue(SplashModelDiscovery.isGGUFModel(at: file.path))
        // Weights directly inside the directory.
        let flat = root.appendingPathComponent("flat")
        try files.createDirectory(at: flat, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: flat.appendingPathComponent("Q.gguf"))
        XCTAssertTrue(SplashModelDiscovery.isGGUFModel(at: flat.path))
        // Weights nested one level down (unsloth-style repo root).
        let nested = root.appendingPathComponent("repo/Qwen4-35B-A3B-GGUF")
        try files.createDirectory(at: nested.appendingPathComponent("UD-Q4_K_XL"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: nested.appendingPathComponent("UD-Q4_K_XL/model.gguf"))
        XCTAssertTrue(SplashModelDiscovery.isGGUFModel(at: nested.path))
        // A prepared MLX assembly carries its own vision/mmproj.gguf — that
        // must NOT count, or the stale-projector gate re-triggers.
        let mlx = root.appendingPathComponent("mlx-assem")
        try files.createDirectory(at: mlx.appendingPathComponent("vision"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: mlx.appendingPathComponent("vision/mmproj.gguf"))
        XCTAssertFalse(SplashModelDiscovery.isGGUFModel(at: mlx.path))
        // Empty and missing paths are not GGUF.
        XCTAssertFalse(SplashModelDiscovery.isGGUFModel(at: ""))
        XCTAssertFalse(SplashModelDiscovery.isGGUFModel(at: root.appendingPathComponent("absent").path))
    }

    func testFindsNewAssembliesAndVariantsAlongsideLegacyPackages() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let models = root.appendingPathComponent("models")
        for (name, marker) in [("incoai/Legacy", "manifest.json"), ("unsloth/Qwen-GGUF:UD-Q4_K_M", "model.json"), ("mlx-community/Qwen-4bit", "model.json"), (".selections/hash", "model.json"), ("unsloth/Invalid:Q4:extra", "model.json")] {
            let cached = root.appendingPathComponent(UUID().uuidString)
            try files.createDirectory(at: cached, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: cached.appendingPathComponent(marker))
            let link = models.appendingPathComponent(name)
            try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: link, withDestinationURL: cached)
        }
        XCTAssertEqual(SplashModelDiscovery.installedModels(in: models), ["incoai/Legacy", "mlx-community/Qwen-4bit", "unsloth/Qwen-GGUF:UD-Q4_K_M"])
    }

    func testFindsRegisteredPackagesIncludingSymlinksAndSkipsIncompleteEntries() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let models = root.appendingPathComponent("models")
        let owner = models.appendingPathComponent("incoai")
        let cached = root.appendingPathComponent("cached")
        try files.createDirectory(at: owner.appendingPathComponent("Incomplete"), withIntermediateDirectories: true)
        try files.createDirectory(at: cached, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: cached.appendingPathComponent("manifest.json"))
        try files.createSymbolicLink(at: owner.appendingPathComponent("Qwen-Splash"), withDestinationURL: cached)
        try files.createSymbolicLink(at: owner.appendingPathComponent("Missing"), withDestinationURL: root.appendingPathComponent("absent"))
        XCTAssertEqual(SplashModelDiscovery.installedModels(in: models), ["incoai/Qwen-Splash"])
        XCTAssertTrue(SplashModelDiscovery.installedModels(in: root.appendingPathComponent("absent")).isEmpty)
    }
}
