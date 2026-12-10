import AppKit
import Foundation
import SwiftUI

/// One release of the Splash Launcher app itself (Rdx-ai-art/splashM1-launcher).
struct SplashAppRelease: Decodable, Equatable {
    struct Asset: Decodable, Equatable {
        let name: String
        let browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }

    let tagName: String
    let body: String?
    let htmlURL: String?
    let assets: [Asset]?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case body
        case htmlURL = "html_url"
        case assets
    }

    /// Version without any leading "v" (e.g. "1.5.0").
    var version: String {
        tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName
    }

    /// The downloadable .zip asset, if present.
    var zipAsset: Asset? {
        assets?.first { $0.name.lowercased().hasSuffix(".zip") }
    }
}

/// Checks GitHub for newer Splash Launcher app releases and installs them.
final class SplashAppUpdateChecker: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate(current: String)
        case updateAvailable(release: SplashAppRelease, current: String)
        case failed(String)
        case downloading(progress: String)
        case installedSuccessfully(version: String)
    }

    @Published var state: State = .idle
    /// Set by the menu-bar button to request the App-settings sheet open.
    @Published var shouldOpenSheet = false

    private static let releasesURL = URL(string: "https://api.github.com/repos/Rdx-ai-art/splashM1-launcher/releases/latest")!

    /// The running app's version from its bundle.
    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    var isUpdateAvailable: Bool {
        if case .updateAvailable = state { return true }
        return false
    }

    func check() {
        state = .checking
        var request = URLRequest(url: Self.releasesURL)
        request.timeoutInterval = 15
        request.setValue("SplashLauncher/1.0", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.state = .failed("Could not reach GitHub: \(error.localizedDescription)")
                    return
                }
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    if http.statusCode == 403 || http.statusCode == 429 {
                        self.state = .failed("GitHub is rate-limiting requests from this network. Wait a few minutes and try again.")
                    } else {
                        self.state = .failed("GitHub returned HTTP \(http.statusCode).")
                    }
                    return
                }
                guard let data,
                      let release = try? JSONDecoder().decode(SplashAppRelease.self, from: data) else {
                    self.state = .failed("Could not parse the release information from GitHub.")
                    return
                }
                let current = self.currentVersion
                if Self.isNewer(release.version, than: current) {
                    self.state = .updateAvailable(release: release, current: current)
                } else {
                    self.state = .upToDate(current: current)
                }
            }
        }.resume()
    }

    /// True when version `a` is strictly newer than `b` (numeric dot-separated).
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").prefix(3).compactMap { Int($0) }
        let pb = b.split(separator: ".").prefix(3).compactMap { Int($0) }
        for i in 0..<max(pa.count, pb.count) {
            let va = i < pa.count ? pa[i] : 0
            let vb = i < pb.count ? pb[i] : 0
            if va != vb { return va > vb }
        }
        return false
    }

    /// Downloads the release zip, swaps the app bundle, and asks for a relaunch.
    func install(_ release: SplashAppRelease) {
        guard let asset = release.zipAsset else {
            state = .failed("This release has no downloadable .zip asset.")
            return
        }
        state = .downloading(progress: "Downloading \(asset.name)…")

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("SplashLauncherUpdate-\(UUID().uuidString)")
        let zipPath = tempDir.appendingPathComponent(asset.name)

        // Download the zip.
        let downloadTask = URLSession.shared.downloadTask(with: URL(string: asset.browserDownloadURL)!) { [weak self] url, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.state = .failed("Download failed: \(error.localizedDescription)")
                    return
                }
                guard let tempURL = url else {
                    self.state = .failed("Download returned no file.")
                    return
                }
                // Move the downloaded zip into our temp dir.
                do {
                    try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                    try fm.moveItem(at: tempURL, to: zipPath)
                    self.unzipAndInstall(at: zipPath, in: tempDir, release: release)
                } catch {
                    self.state = .failed("Could not stage the download: \(error.localizedDescription)")
                }
            }
        }
        downloadTask.resume()
    }

    private func unzipAndInstall(at zipPath: URL, in tempDir: URL, release: SplashAppRelease) {
        state = .downloading(progress: "Unpacking…")
        let fm = FileManager.default
        let unzipDir = tempDir.appendingPathComponent("unpacked")

        // Unzip with /usr/bin/ditto (handles .app bundles correctly).
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zipPath.path, unzipDir.path]
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            state = .failed("Could not unpack the update: \(error.localizedDescription)")
            return
        }

        // Find the .app bundle inside.
        guard let enumerator = fm.enumerator(at: unzipDir, includingPropertiesForKeys: [.isDirectoryKey]),
              let appURL = enumerator.allObjects.compactMap({ $0 as? URL }).first(where: { $0.pathExtension == "app" }) else {
            state = .failed("No .app bundle found in the update archive.")
            return
        }

        // Swap the running bundle. The current app is renamed aside, the new one
        // takes its place, then we relaunch.
        let currentBundle = Bundle.main.bundleURL
        let backupBundle = currentBundle.deletingLastPathComponent()
            .appendingPathComponent(currentBundle.lastPathComponent + ".old-\(Int(Date().timeIntervalSince1970))")

        do {
            try fm.moveItem(at: currentBundle, to: backupBundle)
            try fm.moveItem(at: appURL, to: currentBundle)
            // Ad-hoc re-sign so Gatekeeper accepts the swapped bundle.
            let sign = Process()
            sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            sign.arguments = ["--force", "--sign", "-", currentBundle.path]
            try sign.run()
            sign.waitUntilExit()
            // Best-effort cleanup of the backup.
            try? fm.removeItem(at: backupBundle)
            state = .installedSuccessfully(version: release.version)
        } catch {
            // Try to restore the backup if the swap failed midway.
            try? fm.moveItem(at: backupBundle, to: currentBundle)
            state = .failed("Could not replace the app bundle: \(error.localizedDescription). You can install manually from the release page.")
        }
    }

    /// Relaunches the app so the newly installed version runs.
    func relaunchApp() {
        let bundlePath = Bundle.main.bundlePath
        if bundlePath.hasSuffix(".app") {
            NSWorkspace.shared.open(URL(fileURLWithPath: bundlePath))
            NSApp.terminate(nil)
        } else {
            NSApp.terminate(nil)
        }
    }

    func reset() {
        state = .idle
    }
}

/// The app-update sheet: check status, changelog, and install controls.
struct AppUpdateSheet: View {
    @ObservedObject var checker: SplashAppUpdateChecker
    var onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Splash Launcher updates").font(.headline)
                Spacer()
                Button("Done", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
            }

            switch checker.state {
            case .idle, .checking:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(checker.state == .checking ? "Checking GitHub for a newer launcher…" : "Ready to check.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 60)

            case .upToDate(let current):
                VStack(alignment: .leading, spacing: 6) {
                    Label("You're up to date.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("Installed: Splash Launcher \(current) — the latest published release.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)

            case .updateAvailable(let release, let current):
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Update available: \(release.version)")
                                .font(.callout.weight(.semibold))
                            Text("Installed: \(current)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    // Always render the changelog box — a nil/empty body used to
                    // skip it silently, so the sheet looked like it had no notes.
                    ScrollView {
                        Text(release.body.flatMap { $0.isEmpty ? nil : $0 }
                            ?? "No release notes were published for this release.")
                            .font(.caption)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 220)
                    .padding(10)
                    .background(SplashTheme.inset, in: RoundedRectangle(cornerRadius: 8))
                    if let url = release.htmlURL {
                        Link("View release on GitHub", destination: URL(string: url) ?? URL(fileURLWithPath: "/"))
                            .font(.caption)
                    }
                    HStack {
                        Spacer()
                        Button("Install update") { checker.install(release) }
                            .buttonStyle(.borderedProminent)
                    }
                }

            case .downloading(let progress):
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(progress).foregroundStyle(.secondary)
                    }
                    Text("The app will be replaced and you'll be asked to relaunch.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)

            case .installedSuccessfully(let version):
                VStack(alignment: .leading, spacing: 12) {
                    Label("Installed Splash Launcher \(version)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.callout.weight(.semibold))
                    Text("Relaunch the app to run the new version.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Relaunch app now") { checker.relaunchApp() }
                            .buttonStyle(.borderedProminent)
                        Button("Later") { onDismiss(); checker.reset() }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)

            case .failed(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Label("Update check failed", systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red)
                    Text(message).font(.caption).foregroundStyle(.secondary)
                    Button("Try again") { checker.check() }.font(.caption)
                }
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            }
        }
        .padding(20)
        // Fixed height: the sheet window is sized once at presentation. A check
        // started from Settings presents mid-.checking (short content) and
        // macOS never grows the window when the state later becomes
        // .updateAvailable — the changelog got squeezed into an empty track.
        .frame(width: 520, height: 480)
    }
}