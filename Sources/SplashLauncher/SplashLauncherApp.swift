import AppKit
import SwiftUI

private final class SplashAppCoordinator {
    static let shared = SplashAppCoordinator()
    weak var controller: SplashProcessController?
}

final class SplashAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // A packaged .app already gets its icon from Contents/Resources. When run unpackaged
        // (swift run), draw it from the shared mark instead of loading a resource file.
        if Bundle.main.bundleURL.pathExtension != "app" {
            NSApp.applicationIconImage = SplashMark.appIconImage()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller = SplashAppCoordinator.shared.controller else { return .terminateNow }
        let waiting = controller.stopBeforeQuit {
            sender.reply(toApplicationShouldTerminate: true)
        }
        return waiting ? .terminateLater : .terminateNow
    }
}

@main
struct SplashLauncherApp: App {
    @NSApplicationDelegateAdaptor(SplashAppDelegate.self) private var appDelegate
    @AppStorage("SplashLauncher.appearance") private var appearance = "system"
    @StateObject private var controller: SplashProcessController
    @StateObject private var appUpdateChecker = SplashAppUpdateChecker()

    /// The appearance chosen on the App page; nil follows macOS.
    private var colorScheme: ColorScheme? {
        switch appearance {
        case "dark": return .dark
        case "light": return .light
        default: return nil
        }
    }

    init() {
        // Discover installed models (and their declared reasoning levels) before the
        // controller normalizes the saved configuration against them.
        _ = SplashModelDiscovery.installedModels()
        let settings = SplashSettingsStore()
        let savedPath = settings.loadExecutablePath()
        let discovery = SplashExecutableDiscovery.filesystem
        let executable = savedPath.flatMap { discovery.discover(candidatePaths: [$0]) } ?? discovery.discover()
        let controller = SplashProcessController(
            configuration: settings.loadConfiguration(),
            executable: executable,
            settingsStore: settings
        )
        _controller = StateObject(wrappedValue: controller)
        SplashAppCoordinator.shared.controller = controller
    }

    var body: some Scene {
        // Singleton Window scene (not WindowGroup): openWindow(id: "main")
        // focuses the existing window instead of stacking a new one — with a
        // WindowGroup the menu bar's "Open…" buttons spawned duplicate windows.
        Window("Splash Launcher", id: "main") {
            ContentView(controller: controller, appUpdateChecker: appUpdateChecker)
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 1040, height: 790)
        MenuBarExtra {
            SplashMenuView(controller: controller, appUpdateChecker: appUpdateChecker)
                .preferredColorScheme(colorScheme)
        } label: {
            Image(nsImage: SplashMark.menuBarImage())
                .accessibilityLabel("Splash Launcher")
        }
        .menuBarExtraStyle(.window)
    }
}

private struct SplashMenuView: View {
    @ObservedObject var controller: SplashProcessController
    @ObservedObject var appUpdateChecker: SplashAppUpdateChecker
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text("Splash Launcher")
            } icon: {
                SplashMarkShape().fill(SplashTheme.accent).frame(width: 20, height: 20)
            }
            .font(.system(size: 21, weight: .semibold))
            .foregroundStyle(SplashTheme.accent)
            Text("Version \(appUpdateChecker.currentVersion)")
                .font(.caption)
                .foregroundStyle(.secondary)

            // App update check (below the app identity block).
            HStack {
                Button("Check for app updates") { appUpdateChecker.check() }
                    .disabled(isAppUpdateBusy)
                Spacer()
                switch appUpdateChecker.state {
                case .checking:
                    ProgressView().controlSize(.small)
                case .updateAvailable(let release, _):
                    Text("v\(release.version) available")
                        .font(.caption).foregroundStyle(.yellow)
                case .upToDate:
                    Text("Up to date").font(.caption).foregroundStyle(.green)
                case .downloading(let progress):
                    Text(progress).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                case .installedSuccessfully:
                    Text("Installed — relaunch").font(.caption).foregroundStyle(.green)
                case .failed:
                    Text("Check failed").font(.caption).foregroundStyle(.red)
                case .idle:
                    EmptyView()
                }
            }
            if case .updateAvailable = appUpdateChecker.state {
                Button("Open App settings to install…") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                    appUpdateChecker.shouldOpenSheet = true
                }
                .font(.caption)
            }

            Text("Process: \(controller.isStopping ? "Stopping" : controller.state.label)")
            Text("Readiness: \(controller.isStopping ? "Shutting down" : controller.readiness.label)")
            if let pid = controller.state.processID { Text("PID: \(String(pid))") }
            HStack {
                Button("Start") { controller.start() }
                    .disabled(!controller.hasExecutable || controller.state.isRunning)
                Button("Stop") { controller.stop() }
                    .disabled(!controller.state.isRunning || controller.isStopping)
                Button("Restart") { controller.restart() }
                    .disabled(!controller.hasExecutable)
            }
            if let message = controller.shutdownMessage { Text(message).font(.caption).foregroundStyle(.secondary) }
            if let error = controller.launchErrorMessage { Text(error).font(.caption).foregroundStyle(.red) }
            Divider()
            HStack {
                Button("Open Launcher") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(22)
        .frame(width: 340)
        .background(SplashTheme.canvas)
        .tint(SplashTheme.accent)
    }

    private var isAppUpdateBusy: Bool {
        if case .checking = appUpdateChecker.state { return true }
        if case .downloading = appUpdateChecker.state { return true }
        return false
    }
}
