import ServiceManagement
import SwiftUI

/// Launcher preferences: appearance, launch at login, engine update checks, and app updates.
struct AppPage: View {
    @ObservedObject var controller: SplashProcessController
    @ObservedObject var appUpdateChecker: SplashAppUpdateChecker
    @AppStorage("SplashLauncher.appearance") private var appearance = "system"
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?
    /// Launch at login needs a real .app bundle (not `swift run`).
    private let isAppBundle = Bundle.main.bundleURL.pathExtension == "app"

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Panel("Preferences", symbol: "gearshape") {
                HStack {
                    SettingLabel("Appearance", defaultValue: "Follow macOS",
                                 helpText: "Choose a light or dark look, or follow your Mac's appearance setting.")
                    Picker("Appearance", selection: $appearance) {
                        Text("Follow macOS").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }
                    .labelsHidden().frame(width: 230)
                    .accessibilityLabel("Appearance")
                }
                HStack {
                    SettingLabel("Launch at login", helpText: "Opens Splash Launcher when you sign in to macOS. It does not automatically start the Splash server.")
                    Toggle("", isOn: $launchAtLogin)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("Launch at login")
                        .disabled(!isAppBundle)
                        .onChange(of: launchAtLogin) { _, enabled in updateLoginItem(enabled) }
                }
                HStack {
                    SettingLabel("Check for engine updates automatically",
                                 helpText: "On every app launch, check GitHub for a newer Splash engine release (paperniuk/splash). When one is found, an \"Engine update\" badge appears in the sidebar. Nothing is installed automatically — you choose in Settings.")
                    Toggle("", isOn: Binding(
                        get: { controller.configuration.engineUpdatesAutoCheckEnabled },
                        set: { controller.configuration.autoCheckEngineUpdates = $0 }
                    ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("Check for engine updates automatically")
                }
                if !isAppBundle {
                    Text("Launch at login is available from an installed .app bundle.")
                        .foregroundStyle(.secondary)
                }
                if let loginItemError { Text(loginItemError).foregroundStyle(.red) }
            }

            Panel("App updates", symbol: "arrow.down.app") {
                HStack {
                    SettingLabel("Splash Launcher version",
                                 helpText: "This launcher app. Check GitHub (Rdx-ai-art/splashM1-launcher) for a newer release. Installing downloads the update, replaces the app, and asks you to relaunch.")
                    Spacer()
                    Text(appUpdateChecker.currentVersion)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospaced()
                    Button("Check for updates") {
                        // Sheet first, then check — same presentation race the
                        // engine updates button hit: check() in the same tap as
                        // shouldOpenSheet can leave the sheet stuck on the
                        // spinner and the changelog never shown.
                        appUpdateChecker.shouldOpenSheet = true
                        appUpdateChecker.check()
                    }
                    .font(.caption)
                }
                if appUpdateChecker.isUpdateAvailable {
                    if case .updateAvailable(let release, _) = appUpdateChecker.state {
                        Label("Version \(release.version) is available. Open the update sheet to see the changelog and install.",
                              systemImage: "arrow.down.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                    }
                }
            }
        }
    }

    private func updateLoginItem(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
