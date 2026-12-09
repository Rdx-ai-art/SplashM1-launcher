import AppKit
import Foundation
import SwiftUI

/// One release from the paperniuk/splash GitHub repository.
struct SplashEngineRelease: Decodable, Equatable {
    let tagName: String
    let name: String?
    let body: String?
    let publishedAt: String?
    let htmlURL: String?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case publishedAt = "published_at"
        case htmlURL = "html_url"
    }

    /// The version number without any prefix (e.g. "1.7.7-m1.1").
    var version: String { tagName }

    /// Extracts the install command from the release body: the first ```bash block
    /// containing "install" (the curl | sh one-liner).
    var installCommand: String? {
        guard let body else { return nil }
        // Find fenced code blocks
        var searchRange = body.startIndex..<body.endIndex
        while let fenceStart = body.range(of: "```", range: searchRange) {
            let contentStart = body.index(after: fenceStart.upperBound)
            guard let fenceEnd = body.range(of: "```", range: contentStart..<body.endIndex) else { break }
            let block = String(body[contentStart..<fenceEnd.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Skip the language marker line if present
            let lines = block.components(separatedBy: "\n")
            let commandLines = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("bash") && !$0.hasPrefix("sh") && !$0.hasPrefix("shell") }
            let command = commandLines.joined(separator: "\n")
            if command.contains("install") && command.contains("curl") {
                return command
            }
            searchRange = fenceEnd.upperBound..<body.endIndex
        }
        return nil
    }

    /// Changelog: the release body with the install command block removed.
    var changelog: String {
        guard let body else { return "" }
        guard let command = installCommand else { return body }
        // Remove the code block containing the install command
        if let cmdRange = body.range(of: command) {
            // Expand to include the surrounding fences
            var start = cmdRange.lowerBound
            var end = cmdRange.upperBound
            // Walk back to find the opening fence
            if let fence = body.range(of: "```", options: .backwards, range: body.startIndex..<start) {
                // Also include the language line after the fence
                if let newline = body.range(of: "\n", range: fence.upperBound..<start) {
                    start = newline.lowerBound
                } else {
                    start = fence.lowerBound
                }
            }
            // Walk forward to find the closing fence
            if let fence = body.range(of: "```", range: end..<body.endIndex) {
                end = fence.upperBound
            }
            var cleaned = body
            cleaned.removeSubrange(start..<end)
            return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return body
    }
}

/// Checks GitHub for newer Splash engine releases (paperniuk/splash, the M1/M2 fork).
final class SplashUpdateChecker: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate(current: String)
        case updateAvailable(release: SplashEngineRelease, current: String)
        case failed(String)
        case installing(String)
        /// Install finished; the app must restart to run the new engine.
        case installedSuccessfully(version: String)
    }

    @Published var state: State = .idle
    /// Set by the sidebar badge to request the Settings update sheet open.
    @Published var shouldOpenSheet = false

    private static let releasesURL = URL(string: "https://api.github.com/repos/paperniuk/splash/releases/latest")!

    /// The currently installed engine version (from the `current` symlink), or nil.
    var currentVersion: String? {
        SplashVersionDiscovery.currentVersionName()
    }

    /// True when an update is available (for the sidebar badge).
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
                      let release = try? JSONDecoder().decode(SplashEngineRelease.self, from: data) else {
                    self.state = .failed("Could not parse the release information from GitHub.")
                    return
                }
                let current = self.currentVersion ?? "unknown"
                if release.version == current {
                    self.state = .upToDate(current: current)
                } else {
                    self.state = .updateAvailable(release: release, current: current)
                }
            }
        }.resume()
    }

    /// Runs the release's install command. Refuses while the server is running:
    /// installing under a live engine can corrupt the running session's files.
    func install(_ release: SplashEngineRelease, serverRunning: Bool) {
        if serverRunning {
            state = .failed("Stop the Splash session before installing an update. The running engine holds its files open; installing underneath it can corrupt the session.")
            return
        }
        guard let command = release.installCommand else {
            state = .failed("This release does not contain an install command.")
            return
        }
        state = .installing(command)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]

        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                // Don't re-check automatically: the new version is on disk but the
                // running app still uses the old one until it restarts.
                self.state = .installedSuccessfully(version: release.version)
            }
        }

        do {
            try process.run()
        } catch {
            state = .failed("Could not run the install command: \(error.localizedDescription)")
        }
    }

    /// Relaunches the app so the newly installed engine is used on next start.
    ///
    /// Opening the bundle while this instance is still running would only
    /// re-activate it — LaunchServices never starts a second copy of an app that
    /// is already running — so the relaunch is handed to a small shell helper
    /// that outlives us: it waits until this process has fully exited (including
    /// any graceful Splash shutdown) and only then asks LaunchServices for a
    /// fresh instance. Without this, "Relaunch app now" can appear to do nothing.
    func relaunchApp() {
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix(".app") else {
            // Running unpackaged (swift run): nothing to relaunch into.
            NSApp.terminate(nil)
            return
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.1; done; open \"\(bundlePath)\""]
        do {
            try helper.run()
        } catch {
            // Helper couldn't start; fall back to the direct (racy) approach.
            NSWorkspace.shared.open(URL(fileURLWithPath: bundlePath))
        }
        NSApp.terminate(nil)
    }

    func reset() {
        state = .idle
    }
}

/// The engine-update sheet: check status, changelog, and install controls.
/// Presented from the window root (ContentView) so presentation never depends
/// on a panel buried inside the Settings scroll view.
struct EngineUpdateSheet: View {
    @ObservedObject var controller: SplashProcessController
    @ObservedObject var updateChecker: SplashUpdateChecker
    var onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Engine updates").font(.headline)
                Spacer()
                Button("Done", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
            }

            switch updateChecker.state {
            case .idle, .checking:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(updateChecker.state == .checking ? "Checking GitHub for newer releases…" : "Ready to check.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 60)

            case .upToDate(let current):
                VStack(alignment: .leading, spacing: 6) {
                    Label("You're up to date.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("Installed engine: \(current) — the latest published release.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)

            case .updateAvailable(let release, let current):
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Update available: \(release.version)")
                                .font(.callout.weight(.semibold))
                            Text("Installed: \(current)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    ScrollView {
                        Text(release.changelog)
                            .font(.caption)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 260)
                    .padding(10)
                    .background(SplashTheme.inset, in: RoundedRectangle(cornerRadius: 8))

                    if let url = release.htmlURL {
                        Link("View release on GitHub", destination: URL(string: url) ?? URL(fileURLWithPath: "/"))
                            .font(.caption)
                    }

                    if controller.state.isRunning {
                        // Never offer to install under a live engine.
                        Label("Stop the Splash session before installing. The running engine holds its files open.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    HStack {
                        if let command = release.installCommand {
                            Text(command)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("Install update") {
                            updateChecker.install(release, serverRunning: controller.state.isRunning)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(controller.state.isRunning)
                    }
                }

            case .installing(let command):
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Installing the update…")
                            .foregroundStyle(.secondary)
                    }
                    Text(command)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(3)
                        .truncationMode(.middle)
                    Text("The install script downloads and installs the engine next to the current one, then switches the splash-m1 pointer.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)

            case .installedSuccessfully(let version):
                VStack(alignment: .leading, spacing: 12) {
                    Label("Update installed: \(version)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.callout.weight(.semibold))
                    Text("The new engine is on disk, but this app is still running the old one. Relaunch the app to use the updated engine.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Relaunch app now") {
                            updateChecker.relaunchApp()
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Later") {
                            onDismiss()
                            updateChecker.reset()
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)

            case .failed(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Label("Update check failed", systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Try again") { updateChecker.check() }
                        .font(.caption)
                }
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}