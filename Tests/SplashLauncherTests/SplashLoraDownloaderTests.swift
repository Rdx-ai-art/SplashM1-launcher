import XCTest
@testable import SplashLauncher

final class SplashLoraDownloaderTests: XCTestCase {
    func testValidAdapterFoldersFiltersNonAdapters() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: root, withIntermediateDirectories: true)

        // A complete PEFT adapter folder.
        let good = root.appendingPathComponent("good-adapter")
        try files.createDirectory(at: good, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: good.appendingPathComponent("adapter_config.json"))
        try Data("x".utf8).write(to: good.appendingPathComponent("adapter_model.safetensors"))

        // Missing adapter_model.safetensors — not a valid adapter.
        let incomplete = root.appendingPathComponent("incomplete")
        try files.createDirectory(at: incomplete, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: incomplete.appendingPathComponent("adapter_config.json"))

        // Dot-folders (staging leftovers) are skipped even when complete.
        let hidden = root.appendingPathComponent(".lora-staging-abc")
        try files.createDirectory(at: hidden, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: hidden.appendingPathComponent("adapter_config.json"))
        try Data("x".utf8).write(to: hidden.appendingPathComponent("adapter_model.safetensors"))

        // Loose files are not folders.
        try Data("x".utf8).write(to: root.appendingPathComponent("loose-file"))

        XCTAssertEqual(SplashLoraDownloader.validAdapterFolders(in: root.path), ["good-adapter"])
    }

    func testIsAdapterFolderRequiresBothFiles() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        XCTAssertFalse(SplashLoraDownloader.isAdapterFolder(root))
        try Data("{}".utf8).write(to: root.appendingPathComponent("adapter_config.json"))
        XCTAssertFalse(SplashLoraDownloader.isAdapterFolder(root))
        try Data("x".utf8).write(to: root.appendingPathComponent("adapter_model.safetensors"))
        XCTAssertTrue(SplashLoraDownloader.isAdapterFolder(root))
    }

    func testDownloadRejectsMalformedRepoIds() {
        let downloader = SplashLoraDownloader()
        // Malformed IDs fail validation before any process starts — no network.
        for bad in ["", "not-a-repo", "a/b/c", "owner/ repo", "owner/", "/repo"] {
            downloader.reset()
            downloader.download(repoId: bad, destinationDirectory: NSTemporaryDirectory())
            if case .failed = downloader.state {
                continue
            }
            XCTFail("Expected failure for repo id: '\(bad)'")
        }
    }
}