import AppKit
import SwiftUI

/// Popup manager for installed engine versions: on-disk sizes, current/selected
/// badges, and per-version delete. Nothing is scanned until this sheet opens —
/// size calculation walks every file of every version, so it must never run on
/// a plain Settings page visit.
struct EngineVersionManagerSheet: View {
    @ObservedObject var controller: SplashProcessController
    var onDismiss: () -> Void

    @State private var versions: [SplashEngineVersion] = []
    @State private var sizes: [String: Int64] = [:]
    @State private var isLoadingSizes = false
    @State private var confirmingDelete: SplashEngineVersion?
    @State private var showingDeleteConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Installed engine versions").font(.headline)
                Spacer()
                Button("Done", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
            }

            if versions.isEmpty {
                Text("No engine versions found.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(versions) { version in
                            row(version)
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: .infinity)
                .background(SplashTheme.inset, in: RoundedRectangle(cornerRadius: 10))
            }

            HStack(spacing: 8) {
                if isLoadingSizes {
                    ProgressView().controlSize(.small)
                    Text("Calculating sizes…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if controller.state.isRunning {
                    Label("Stop the server to delete engine versions.", systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button("Refresh") { reload() }
                    .font(.caption)
            }
        }
        .padding(20)
        // Fixed width AND height: without the height the sheet window sizes to
        // the ScrollView's collapsed ideal and opens short (user must drag it).
        .frame(width: 660, height: 580)
        .onAppear { reload() }
        .confirmationDialog(
            confirmingDelete.map { "Delete engine \($0.name)?" } ?? "Delete engine version?",
            isPresented: $showingDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let version = confirmingDelete {
                    delete(version)
                }
                confirmingDelete = nil
            }
            Button("Cancel", role: .cancel) { confirmingDelete = nil }
        } message: {
            Text("This permanently removes the engine build and all its files from disk. This action cannot be undone.")
        }
    }

    private func row(_ version: SplashEngineVersion) -> some View {
        let isProtected = isProtected(version)
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(version.name).font(.callout).textSelection(.enabled)
                    if SplashVersionDiscovery.currentVersionName() == version.name {
                        badge("current", color: .green)
                    }
                    if controller.configuration.selectedEngineVersion == version.name {
                        badge("selected", color: .blue)
                    }
                }
                Text(detail(version)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Delete", role: .destructive) {
                confirmingDelete = version
                showingDeleteConfirm = true
            }
            .font(.caption)
            .disabled(controller.state.isRunning || isProtected)
            .help(helpText(version, isProtected: isProtected))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }

    private func detail(_ version: SplashEngineVersion) -> String {
        if let bytes = sizes[version.name] {
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        return isLoadingSizes ? "Calculating size…" : "—"
    }

    private func helpText(_ version: SplashEngineVersion, isProtected: Bool) -> String {
        if controller.state.isRunning {
            return "Stop the server to manage engine versions."
        }
        if isProtected {
            if SplashVersionDiscovery.currentVersionName() == version.name {
                return "This is the current engine, used by \"Latest (current)\"."
            }
            return "This is the selected engine version."
        }
        return "Delete this engine version from disk."
    }

    private func isProtected(_ version: SplashEngineVersion) -> Bool {
        if SplashVersionDiscovery.currentVersionName() == version.name { return true }
        if controller.configuration.selectedEngineVersion == version.name { return true }
        return false
    }

    /// Loads the (cheap) version list right away; the size walk runs in the
    /// background so the sheet stays responsive.
    private func reload() {
        let found = SplashVersionDiscovery.installedVersions()
        versions = found
        guard !found.isEmpty else {
            sizes = [:]
            isLoadingSizes = false
            return
        }
        isLoadingSizes = true
        Task {
            let computed = await Task.detached(priority: .utility) {
                var result: [String: Int64] = [:]
                for version in found {
                    result[version.name] = SplashVersionDiscovery.versionSize(version)
                }
                return result
            }.value
            await MainActor.run {
                sizes = computed
                isLoadingSizes = false
            }
        }
    }

    private func delete(_ version: SplashEngineVersion) {
        Task {
            await Task.detached(priority: .utility) {
                try? SplashVersionDiscovery.deleteVersion(version)
            }.value
            await MainActor.run { reload() }
        }
    }
}

/// Model, connection and server options, the installed models list, and the API key.
struct SettingsPage: View {
    @ObservedObject var controller: SplashProcessController
    @ObservedObject var updateChecker: SplashUpdateChecker
    @State private var installedModels: [String] = []
    @State private var modelStorage: SplashModelStorage?
    @State private var useCustomModel = false
    @State private var keyDraft = ""
    @State private var customFlagsHelp = false
    @State private var customFlagsText: String = ""
    @State private var localModelId: String = ""
    @State private var localModelDir: String = ""
    @State private var localDraftModel: String = ""
    @State private var localMmproj: String = ""
    @StateObject private var preparer = SplashModelPreparer()
    @State private var preparerOutput: String = ""
    @State private var downloadModelId: String = ""
    @State private var downloaderOutput: String = ""
    @StateObject private var downloader = SplashModelDownloader()
    @State private var downloadLoraId: String = ""
    @State private var loraDownloaderOutput: String = ""
    @StateObject private var loraDownloader = SplashLoraDownloader()
    @State private var showingSavePresetAlert = false
    @State private var showingDeletePresetAlert = false
    @State private var newPresetName = ""
    @State private var showingPrepareProgress = false
    @State private var isPreparing = false
    @State private var showingDraftDownload = false
    @State private var draftDownloadId = ""
    @State private var draftDownloading = false
    @State private var draftDownloadOutput = ""
    @State private var draftDownloadProgress: Double = 0
    @State private var confirmingDelete: SplashModelStorage.Model?
    @State private var showingDeleteConfirm = false
    @State private var showingCacheDeleteConfirm = false
    @State private var showingVersionManager = false

    private var localModelReady: Bool {
        !localModelDir.isEmpty && FileManager.default.fileExists(atPath: localModelDir)
    }

    private struct FlagInfo: Identifiable, Equatable {
        let id = UUID()
        let option: String
        let value: String
    }

    private var unmanagedFlags: [FlagInfo] {
        [
            FlagInfo(option: "--activations", value: "Activation precision (auto | bf16)"),
            FlagInfo(option: "--allow-idle-sleep", value: "Allow system sleep"),
            FlagInfo(option: "--allowed-host", value: "Extra HTTP Host names (repeatable)"),
            FlagInfo(option: "--allowed-origin", value: "Browser origins (repeatable)"),
            FlagInfo(option: "--ane-ffn-minimum-rows", value: "Least rows for an ANE FFN split"),
            FlagInfo(option: "--ane-ffn-share", value: "ANE share of the prefill FFN"),
            FlagInfo(option: "--announce-served-name", value: "Report alias in responses"),
            FlagInfo(option: "--cache-dir", value: "Persistent cache path"),
            FlagInfo(option: "--cache-history-spacing", value: "SSD cache turn spacing (tokens)"),
            FlagInfo(option: "--cached-states", value: "Cached state storage (int8 | exact)"),
            FlagInfo(option: "--chat-template-file", value: "Custom Jinja chat template file"),
            FlagInfo(option: "--contended-prefill-rows", value: "Smallest prefill under contention"),
            FlagInfo(option: "--decode-share", value: "Decode time ratio"),
            FlagInfo(option: "--disable-ane", value: "GPU-only prefill"),
            FlagInfo(option: "--draft-revision", value: "Draft branch, tag, or commit"),
            FlagInfo(option: "--expert-memory", value: "Expert cache size"),
            FlagInfo(option: "--language-only", value: "Skip vision"),
            FlagInfo(option: "--loop-adapter", value: "Looped Qwen4 adapter folder"),
            FlagInfo(option: "--max-cache-disk-writes", value: "Daily write budget"),
            FlagInfo(option: "--ple-memory", value: "PLE table memory"),
            FlagInfo(option: "--prefill-bound-ms", value: "Prefill buffer bound (ms)"),
            FlagInfo(option: "--prefill-bound-scope", value: "Prefill bound scope (buffer | command)"),
            FlagInfo(option: "--prefill-mode", value: "Prefill mode (bounded | full)"),
            FlagInfo(option: "--reasoning-effort", value: "Force effort on every request"),
            FlagInfo(option: "--recalibrate-ane", value: "Recalibrate the ANE share at start"),
            FlagInfo(option: "--revision", value: "Branch, tag, or commit"),
            FlagInfo(option: "--shutdown-timeout", value: "Grace period for requests on stop"),
            FlagInfo(option: "--sparse-kv-memory", value: "SSD KV block memory"),
            FlagInfo(option: "--state-format", value: "fp32 | bf16"),
            FlagInfo(option: "--strict-thinking", value: "No stop tokens while thinking"),
            FlagInfo(option: "--thinking-end-text", value: "End-of-thinking marker"),
            FlagInfo(option: "--verify-rows", value: "auto | all"),
            FlagInfo(option: "--weights", value: "Weight loading (original | auto)"),
        ]
    }

    private var aliases: Binding<String> {
        Binding(
            get: { controller.configuration.servedModelNames.joined(separator: ", ") },
            set: { controller.configuration.servedModelNames = splitList($0) }
        )
    }
    // --- LoRA adapters (Model & connection panel) ---

    /// The folder adapters are looked up in and downloaded to; defaults to
    /// Splash's models/LoRas directory.
    private var effectiveLoraDirectory: String {
        let configured = controller.configuration.loraDirectory?.trimmingCharacters(in: .whitespaces) ?? ""
        if !configured.isEmpty { return configured }
        return ("~/Library/Application Support/Splash/models/LoRas" as NSString).expandingTildeInPath
    }

    private var availableLoras: [String] {
        SplashLoraDownloader.validAdapterFolders(in: effectiveLoraDirectory)
    }

    /// Picker selection: an adapter folder name under the LoRA directory, ""
    /// for none, or "__custom__" for a path outside the directory.
    private var loraSelection: Binding<String> {
        Binding(
            get: {
                guard let adapter = controller.configuration.loraAdapter, !adapter.isEmpty else { return "" }
                let dir = effectiveLoraDirectory
                let relative = adapter.hasPrefix(dir + "/") ? String(adapter.dropFirst(dir.count + 1)) : nil
                if let relative, !relative.contains("/") { return relative }
                return "__custom__"
            },
            set: { selection in
                if selection == "" {
                    controller.configuration.loraAdapter = nil
                } else if selection != "__custom__" {
                    controller.configuration.loraAdapter =
                        (effectiveLoraDirectory as NSString).appendingPathComponent(selection)
                }
            }
        )
    }

    private var customLoraLabel: String {
        let path = controller.configuration.loraAdapter ?? ""
        return URL(fileURLWithPath: path).lastPathComponent + " (custom path)"
    }

    /// Warning text when the selected adapter explicitly targets routed MoE
    /// experts — Splash refuses such adapters at load. Nil when clean,
    /// unreadable, or nothing selected.
    private var selectedLoraExpertWarning: String? {
        guard let adapter = controller.configuration.loraAdapter, !adapter.isEmpty,
              let hits = SplashLoraCompatibility.routedExpertTargets(in: adapter),
              !hits.isEmpty else { return nil }
        let sample = hits.count == 1 ? hits[0] : "\(hits[0]) (+\(hits.count - 1) more)"
        return "This adapter targets routed MoE experts (e.g. \(sample)) — Splash does not apply LoRA to routed experts and will refuse it at load. Use an adapter targeting attention / shared-expert projections, or merge it into the weights."
    }

    private var loraDirectoryBinding: Binding<String> {
        Binding(
            get: { controller.configuration.loraDirectory ?? "" },
            set: { controller.configuration.loraDirectory = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        )
    }
    private var maxConcurrentRequestsBinding: Binding<String> {
        Binding(get: { controller.configuration.maxConcurrentRequests ?? "" },
                set: { controller.configuration.maxConcurrentRequests = $0.isEmpty ? nil : $0 })
    }
    private var queueSizeBinding: Binding<String> {
        Binding(get: { controller.configuration.queueSize ?? "" },
                set: { controller.configuration.queueSize = $0.isEmpty ? nil : $0 })
    }
    private var gpuShareBinding: Binding<String> {
        Binding(get: { controller.configuration.gpuShare ?? "" },
                set: { controller.configuration.gpuShare = $0.isEmpty ? nil : $0 })
    }
    private var decodeGapBinding: Binding<String> {
        Binding(get: { controller.configuration.decodeGap ?? "" },
                set: { controller.configuration.decodeGap = $0.isEmpty ? nil : $0 })
    }
    private var offlineBinding: Binding<Bool> {
        Binding(get: { controller.configuration.offline ?? false },
                set: { controller.configuration.offline = $0 })
    }

    private var allowedHosts: Binding<String> {
        Binding(
            get: { controller.configuration.allowedHosts.joined(separator: ", ") },
            set: { controller.configuration.allowedHosts = splitList($0) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            MissingSplashNotice(controller: controller)
            if controller.state.isRunning {
                Notice("Stop Splash to edit server settings. Changes apply on the next start.", symbol: "lock")
            }
            Panel("Model & connection", symbol: "cpu") {
                HStack {
                    SettingLabel("Executable", helpText: "The installed splash-m1 program this launcher starts. Choose a different executable if automatic discovery found the wrong one.")
                    Text(controller.executable?.path ?? "Not found")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose…") { chooseSplashExecutable(for: controller) }
                        .disabled(controller.state.isRunning)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        SettingLabel("Model", defaultValue: "incoai/Qwen3.8-27B-Splash",
                                     helpText: "Choose an installed Splash model, or select Other model to enter a Hugging Face owner/repository ID, optionally followed by :VARIANT for GGUF models in Splash 1.1 or newer. Stop the server before changing models.")
                        Picker("Model", selection: Binding(
                            get: { useCustomModel || !installedModels.contains(controller.configuration.model) ? "__custom__" : controller.configuration.model },
                            set: { value in
                                useCustomModel = value == "__custom__"
                                if !useCustomModel { controller.configuration.model = value }
                            }
                        )) {
                            ForEach(installedModels, id: \.self) { Text($0).tag($0) }
                            Text("Other model…").tag("__custom__")
                        }
                        .labelsHidden().frame(width: 300)
                        .accessibilityLabel("Installed model")
                        .disabled(controller.state.isRunning)
                    }
                    if useCustomModel || !installedModels.contains(controller.configuration.model) {
                        field("Model ID", text: $controller.configuration.model,
                                     prompt: "owner/repository", defaultValue: "incoai/Qwen3.8-27B-Splash",
                                     helpText: "Enter a supported model ID, such as incoai/Qwen3.8-27B-Splash. Splash 1.1 or newer also accepts GGUF variants such as unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M. Splash may download it the next time you start the server.")
                    }
                    HStack {
                        Text(installedModels.isEmpty ? "No installed models found." : "\(String(installedModels.count)) installed models")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Refresh") { refreshModels() }
                    }
                    installedModelsList
                }
                .onAppear { refreshModels() }

                // Download a model from the Hub: run Splash's own startup path
                // (serve --model <id>) on a temporary port so Splash downloads
                // and prepares the model — and any compatible draft the family
                // needs — exactly like a normal start would.
                VStack(alignment: .leading, spacing: 8) {
                    SettingLabel("Download model",
                                 helpText: "Enter a Hugging Face repository ID (e.g. unsloth/Qwen4-35B-A3B-GGUF:Q4_K_M). Splash downloads and prepares it the same way a normal cli start would — including a compatible draft model when the family has one — on a temporary server. The model appears in the list above when it is ready. Works while the server runs: the temporary server takes its own port and lock.")
                    HStack(spacing: 8) {
                        TextField("owner/repository", text: $downloadModelId)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 320)
                            .disabled(downloader.isBusy)
                        Button("Download") { startModelDownload() }
                            .disabled(downloader.isBusy
                                       || downloadModelId.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    switch downloader.state {
                    case .idle:
                        EmptyView()
                    case .downloading(let progress, let message):
                        HStack(spacing: 10) {
                            ProgressView(value: progress).frame(width: 180)
                            Text("\(Int(progress * 100))%").font(.callout).monospacedDigit()
                            Text(message)
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Stop") { downloader.reset() }.font(.caption)
                        }
                    case .ready(let modelId):
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            Text("\(modelId) is installed. Pick it in the model list above to serve it.")
                                .font(.callout)
                            Spacer()
                            Button("Dismiss") {
                                downloader.reset()
                                downloadModelId = ""
                                downloaderOutput = ""
                            }
                            .font(.caption)
                        }
                    case .failed(let message):
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                                Text(message).font(.caption).foregroundStyle(.red)
                                Spacer()
                                Button("Try again") {
                                    downloader.reset()
                                    downloaderOutput = ""
                                }
                                .font(.caption)
                            }
                            if !downloaderOutput.isEmpty {
                                Text(String(downloaderOutput.suffix(300)))
                                    .font(.caption2).monospaced().foregroundStyle(.tertiary)
                                    .lineLimit(3)
                            }
                        }
                    }
                }
                .onChange(of: downloader.state) { _, state in
                    if case .ready = state { refreshModels() }
                }

                // LoRA adapters — loaded with the selected model via --lora.
                // Chosen from the LoRA directory or downloaded from the Hub
                // straight into it.
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    SettingLabel("LoRA adapter",
                                 helpText: "A PEFT LoRA adapter loaded alongside the selected model — applied at runtime, weights unchanged. Adapters are folders holding adapter_config.json and adapter_model.safetensors.")
                    Picker("", selection: loraSelection) {
                        Text("None").tag("")
                        ForEach(availableLoras, id: \.self) { name in
                            Text(name).tag(name)
                        }
                        if loraSelection.wrappedValue == "__custom__" {
                            Text(customLoraLabel).tag("__custom__")
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320)
                    .disabled(isLocked)

                    if let warning = selectedLoraExpertWarning {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(warning)
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }

                    HStack(spacing: 8) {
                        SettingLabel("LoRA directory", defaultValue: "…/Splash/models/LoRas",
                                     helpText: "Where adapters are looked up and downloaded. Defaults to Splash's models/LoRas folder.")
                        TextField("…/Splash/models/LoRas", text: loraDirectoryBinding)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 260)
                            .disabled(isLocked)
                        Button("Choose…") { chooseLoraDirectory() }
                            .disabled(isLocked)
                    }

                    SettingLabel("Download LoRA",
                                 helpText: "Enter a Hugging Face repository ID (e.g. mlx-community/Qwen4-LoRA); the adapter downloads into the LoRA directory above. Downloads work while the server runs; the adapter is available on the next start.")
                    HStack(spacing: 8) {
                        TextField("owner/repository", text: $downloadLoraId)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 320)
                            .disabled(loraDownloader.isBusy)
                        Button("Download") { startLoraDownload() }
                            .disabled(loraDownloader.isBusy
                                       || downloadLoraId.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    switch loraDownloader.state {
                    case .idle:
                        EmptyView()
                    case .downloading(let progress, let message):
                        HStack(spacing: 10) {
                            ProgressView(value: progress).frame(width: 180)
                            Text("\(Int(progress * 100))%").font(.callout).monospacedDigit()
                            Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Button("Stop") { loraDownloader.reset() }.font(.caption)
                        }
                    case .ready(let names):
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            Text(names.count == 1
                                 ? "\(names[0]) downloaded — select it above."
                                 : "\(names.count) adapters downloaded — select one above.")
                                .font(.callout)
                            Spacer()
                            Button("Dismiss") {
                                loraDownloader.reset()
                                downloadLoraId = ""
                                loraDownloaderOutput = ""
                            }
                            .font(.caption)
                        }
                    case .failed(let message):
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                                Text(message).font(.caption).foregroundStyle(.red)
                                Spacer()
                                Button("Try again") {
                                    loraDownloader.reset()
                                    loraDownloaderOutput = ""
                                }
                                .font(.caption)
                            }
                            if !loraDownloaderOutput.isEmpty {
                                Text(String(loraDownloaderOutput.suffix(300)))
                                    .font(.caption2).monospaced().foregroundStyle(.tertiary)
                                    .lineLimit(3)
                            }
                        }
                    }
                }

                field("Host", text: $controller.configuration.host,
                             prompt: "127.0.0.1", defaultValue: "127.0.0.1",
                             helpText: "The network address Splash listens on. 127.0.0.1 allows connections from this Mac only; 0.0.0.0 listens on all IPv4 interfaces.")
                HStack {
                    SettingLabel("Port", defaultValue: "8000",
                                 helpText: "The network port for Splash's API and browser chat page. Use a port that is not already in use.")
                    TextField("", value: $controller.configuration.port, format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 230)
                        .accessibilityLabel("Port")
                        .disabled(controller.state.isRunning)
                }
                HStack {
                    SettingLabel("Engine version",
                                 helpText: "Which Splash engine build to run. Defaults to the latest installed (current).")
                    Picker("", selection: $controller.configuration.selectedEngineVersion) {
                        Text("Latest (current)").tag(String?.none)
                        ForEach(SplashVersionDiscovery.installedVersions()) { version in
                            Text(version.label).tag(String?.some(version.name))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 230)
                    .disabled(controller.state.isRunning)
                }
                HStack {
                    SettingLabel("Installed versions",
                                 helpText: "Engine builds installed on this Mac. Open the manager to check their sizes and delete old versions to free disk space. The current engine and the selected version are protected.")
                    Spacer()
                    Button("Manage…") { showingVersionManager = true }
                        .font(.caption)
                }
                .sheet(isPresented: $showingVersionManager) {
                    EngineVersionManagerSheet(controller: controller) {
                        showingVersionManager = false
                    }
                }
                HStack {
                    SettingLabel("Engine updates",
                                 helpText: "Check GitHub for a newer Splash engine build (paperniuk/splash, the M1/M2 port). Installing switches the splash-m1 pointer to the new version; the next start uses it.")
                    Spacer()
                    if let current = updateChecker.currentVersion {
                        Text(current)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospaced()
                    }
                    Button("Check for updates") {
                        // Open the sheet FIRST, then check. Calling check() in the
                        // same tap as shouldOpenSheet races sheet presentation
                        // against the state reset to .checking, which can leave the
                        // sheet stuck on the spinner and the changelog never shown.
                        // Opening first guarantees the user sees Checking… → result.
                        updateChecker.shouldOpenSheet = true
                        updateChecker.check()
                    }
                    .font(.caption)
                }
            }

            Panel("Server settings", symbol: "slider.horizontal.3") {
                field("Model aliases", text: aliases,
                             prompt: "Comma-separated names", defaultValue: "None",
                             helpText: "Extra names that API clients can use for the loaded model. Separate names with commas. This does not load additional models.")
                HStack {
                    SettingLabel("Reasoning effort", helpText: "The default thinking level when a request does not specify one. Model default leaves the choice to the model. Higher levels may take longer and use more tokens.")
                    Picker("", selection: $controller.configuration.defaultReasoningEffort) {
                        Text("Model default").tag("")
                        ForEach(controller.configuration.reasoningEfforts, id: \.self) { Text(controller.configuration.reasoningLabel($0)).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 230)
                    .accessibilityLabel("Reasoning effort")
                    .disabled(controller.state.isRunning)
                }
                if let guide = controller.configuration.reasoningGuide {
                    Text(guide + " Chat apps can override this default with their own reasoning setting.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 8) {
                    SettingLabel("Default sampling",
                                 helpText: "Server-wide defaults for requests that set no sampling parameters of their own; a value sent with a request always wins. Blank fields use the model family's published defaults (Splash 1.7.8+). Pick 'None' to fall back to those defaults, or select a preset and edit the fields freely — 'Update' saves your changes into the selected preset, 'Save as new…' creates another.")
                    HStack(spacing: 8) {
                        Picker("", selection: samplingPresetSelection) {
                            Text("None (server defaults)").tag("none")
                            Text("Custom").tag("")
                            ForEach(controller.configuration.samplingPresets ?? [], id: \.name) { preset in
                                Text(preset.name).tag(preset.name)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 220)
                        .disabled(isLocked)
                        Button("Update") { updateSelectedPreset() }
                            .disabled(isLocked || !isSelectedRealPreset)
                        Button("Save as new…") {
                            let tag = selectedSamplingPresetTag
                            newPresetName = (tag.isEmpty || tag == "none") ? "" : "\(tag) copy"
                            showingSavePresetAlert = true
                        }
                        .disabled(isLocked)
                        if isSelectedRealPreset {
                            Button("Delete") { showingDeletePresetAlert = true }
                                .disabled(isLocked)
                        }
                    }
                    .alert("Save as new preset", isPresented: $showingSavePresetAlert) {
                        TextField("Preset name", text: $newPresetName)
                        Button("Save") { saveSamplingPreset() }
                        Button("Cancel", role: .cancel) { }
                    } message: {
                        Text("Saves the current field values under this name. An existing name is updated.")
                    }
                    .confirmationDialog("Delete sampling preset?", isPresented: $showingDeletePresetAlert, titleVisibility: .visible) {
                        Button("Delete \"\(selectedSamplingPresetTag)\"", role: .destructive) { deleteSelectedPreset() }
                        Button("Cancel", role: .cancel) { }
                    } message: {
                        Text("Removes the saved combination. The current field values stay as they are.")
                    }
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 10) {
                        samplingCell("Temperature", placeholder: "e.g. 0.7", text: samplingBinding(\.samplingTemperature))
                        samplingCell("Top p", placeholder: "e.g. 0.95", text: samplingBinding(\.samplingTopP))
                        samplingCell("Top k", placeholder: "e.g. 40", text: samplingBinding(\.samplingTopK))
                        samplingCell("Presence penalty", placeholder: "e.g. 0", text: samplingBinding(\.samplingPresencePenalty))
                        samplingCell("Frequency penalty", placeholder: "e.g. 0", text: samplingBinding(\.samplingFrequencyPenalty))
                        samplingCell("Repetition penalty", placeholder: "e.g. 1", text: samplingBinding(\.samplingRepetitionPenalty))
                        samplingCell("min p", placeholder: "e.g. 0.05", text: samplingBinding(\.samplingMinP))
                    }
                    .disabled(isLocked)
                }
                HStack {
                    SettingLabel("KV cache format", helpText: "Precision of the context cache. int8 uses less memory; bf16 uses more memory for higher precision. nvfp4 stores the 4-bit KV Qwen4-35B-A3B was trained with, in about 0.58× int8's memory — that model only.")
                    Picker("", selection: $controller.configuration.kvFormat) {
                        Text("int8 (default)").tag("int8")
                        Text("bf16").tag("bf16")
                        Text("nvfp4 (4-bit)").tag("nvfp4")
                    }
                    .labelsHidden()
                    .frame(width: 230)
                    .accessibilityLabel("KV cache format")
                    .disabled(controller.state.isRunning)
                }
                field("Maximum memory", text: $controller.configuration.maxMemory,
                             prompt: "e.g. 28GB", defaultValue: "Automatic when blank",
                             helpText: "Caps the memory Splash may use for Metal. Leave blank to let Splash choose. Splash treats GB as 1,024 cubed bytes.")
                field("Maximum context (tokens)", text: $controller.configuration.maxContext,
                             prompt: "e.g. 128K", defaultValue: "Automatic when blank",
                             helpText: "Limits the number of tokens in one request's context. 128K means 131,072 tokens. Blank lets Splash choose within the memory budget.")
                field("Maximum concurrent requests", text: maxConcurrentRequestsBinding,
                             prompt: "e.g. 4", defaultValue: "Splash default when blank",
                             helpText: "How many requests Splash serves at once. Requests beyond this wait in the queue.")
                field("Queue size", text: queueSizeBinding,
                             prompt: "e.g. 64", defaultValue: "Splash default when blank",
                             helpText: "How many waiting requests are kept before new ones are rejected.")
                field("Idle release", text: $controller.configuration.idleRelease,
                             prompt: "e.g. 2m", defaultValue: "Automatic when blank",
                             helpText: "How long Splash stays loaded after the last request before releasing the model. e.g. 2m, 30s, 1h.")
                field("Max cache disk", text: $controller.configuration.maxCacheDisk,
                             prompt: "e.g. 16G", defaultValue: "Auto (up to 32 GiB); 0 turns it off",
                             helpText: "Maximum disk space for Splash's SSD/KV cache. e.g. 16G, 32G. Set 0 to disable disk caching.")
                HStack {
                    SettingLabel("Persistent cache", defaultValue: "Off",
                                 helpText: "Keep the KV cache on disk across Splash restarts instead of clearing it on exit.")
                    Toggle("", isOn: $controller.configuration.persistentCache)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("Persistent cache")
                        .disabled(controller.state.isRunning)
                }
                field("Thinking token budget", text: $controller.configuration.thinkingTokenBudget,
                             prompt: "e.g. 4096", defaultValue: "Model default when blank",
                             helpText: "Maximum tokens the model may spend on thinking/reasoning per request.")
                field("Request timeout", text: $controller.configuration.requestTimeout,
                             prompt: "e.g. 120s", defaultValue: "Automatic when blank",
                             helpText: "Maximum time to wait for a request to complete before timing out. e.g. 120s, 5m.")
                field("Maximum request size", text: $controller.configuration.maxRequestSize,
                             prompt: "e.g. 256M", defaultValue: "Splash default when blank",
                             helpText: "Largest accepted request payload, e.g. inline images. e.g. 256M.")
                field("Maximum image pixels", text: $controller.configuration.maxImagePixels,
                             prompt: "e.g. 1048576", defaultValue: "Splash default when blank",
                             helpText: "Upper bound on pixels per uploaded image; larger images are downscaled.")
                field("GPU share (%)", text: gpuShareBinding,
                             prompt: "e.g. 90", defaultValue: "100 when blank",
                             helpText: "The share of time the engine keeps the GPU at work. Lower values leave the GPU cooler and quieter at some speed cost.")
                field("Decode gap (ms)", text: decodeGapBinding,
                             prompt: "e.g. 500", defaultValue: "Splash default when blank",
                             helpText: "The longest a prompt's prefill runs at once while other requests are decoding, in milliseconds. Limits prefill stalls during busy periods.")
                HStack {
                    SettingLabel("Disable web UI", defaultValue: "Web UI enabled",
                                 helpText: "Hides Splash's built-in browser chat page. The API remains available.")
                    Toggle("", isOn: $controller.configuration.noWebUI)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("Disable web UI")
                        .disabled(controller.state.isRunning)
                }
                HStack {
                    SettingLabel("Offline mode", defaultValue: "Online",
                                 helpText: "Start Splash without contacting the Hugging Face Hub — serve only installed models.")
                    Toggle("", isOn: offlineBinding)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("Offline mode")
                        .disabled(controller.state.isRunning)
                }
            }

            Panel("Additional/Custom Flags", symbol: "wrench.and.screwdriver") {
                if controller.state.isRunning {
                    Notice("Stop Splash to edit custom flags. Changes apply on the next start.", symbol: "lock")
                }
                SettingLabel("Additional arguments",
                             helpText: "Extra arguments passed directly to Splash on startup. Enter each flag and its value on its own line (e.g. \"--idle-release off\"). Tap a flag below to add it here. Only flags that the launcher does not already manage are listed below; use those instead when possible.")
                TextEditor(text: $customFlagsText)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(minHeight: 50, maxHeight: 120)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isLocked)
                    .accessibilityLabel("Additional server flags")
                    .onChange(of: customFlagsText) {
                        controller.configuration.customFlags = customFlagsText.split(separator: "\n", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                    }
                    .onAppear {
                        customFlagsText = controller.configuration.customFlags.joined(separator: "\n")
                    }
                    .submitLabel(.done)
                Button("Show all available flags") { customFlagsHelp.toggle() }
                    .buttonStyle(.link)
                    .help("View the complete list of Splash serve options.")
                .popover(isPresented: $customFlagsHelp, arrowEdge: .trailing) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Tap a flag to add it to your custom arguments:")
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(unmanagedFlags, id: \.option) { f in
                                Button {
                                    let insertion = "\n\(f.option)"
                                    // Insert at cursor or end
                                    var text = customFlagsText
                                    if text.hasSuffix("\n") || text.isEmpty {
                                        text = text + insertion
                                    } else {
                                        text = text + "\n" + insertion
                                    }
                                    customFlagsText = text
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(f.option).font(.callout.monospaced())
                                        Text(f.value).font(.caption).foregroundStyle(.secondary)
                                        Spacer()
                                    }
                                    .padding(6)
                                    .background(SplashTheme.inset, in: RoundedRectangle(cornerRadius: 6))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .buttonBorderShape(.roundedRectangle)
                            }
                        }
                        .padding(12)
                        .frame(width: 480, alignment: .leading)
                    }
                }
            }

            Panel("Model cache", symbol: "internaldrive") {
                cachePanel
            }

            Panel("Local Model Preparation", symbol: "folder.badge.plus") {
                if controller.state.isRunning {
                    Notice("Stop Splash to prepare a local model. Changes apply on the next start.", symbol: "lock")
                }
                
                // Model ID
                SettingLabel("Model ID",
                             helpText: "A short name for this model as it appears in the launcher and API. Default is extracted from the file name.")
                TextField("e.g. local/mymodel", text: $localModelId)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isLocked)
                
                // Local model
                SettingLabel("Local model",
                             helpText: "A GGUF file (.gguf) or a model folder containing the model weights.")
                HStack(spacing: 8) {
                    Button("Choose…") { chooseLocalModel() }
                        .disabled(isLocked)
                    if localModelDir.isEmpty {
                        Text("No model selected")
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        let info = localModelInfo()
                        Text("\(info.name)  (\(info.size))")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .help(info.path)
                    }
                }
                
                // Draft model
                SettingLabel("Draft model",
                             helpText: "A draft/speculative model for faster generation. Use 'Download…' to fetch a compatible one from the Hub, or 'Choose…' to select a local one.")
                HStack(spacing: 8) {
                    Button("Choose…") { chooseDraftModel() }
                        .disabled(isLocked)
                    Button("Download…") { downloadDraftModel() }
                        .disabled(isLocked)
                    if localDraftModel.isEmpty {
                        Text("No draft selected")
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(localDraftModel)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .help(localDraftModel)
                    }
                }
                
                // Vision projector
                SettingLabel("Vision projector (mmproj)",
                             helpText: "Optional: a GGUF vision projector file for multimodal support. Only needed for GGUF models.")
                HStack(spacing: 8) {
                    Button("Choose…") { chooseMmproj() }
                        .disabled(isLocked)
                    if localMmproj.isEmpty {
                        Text("None")
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(localMmproj)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .help(localMmproj)
                    }
                }
                switch preparer.state {
                case .idle:
                    Button("Prepare model") {
                        prepareLocalModel()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!localModelReady || isLocked || isPreparing)
                case .preparing(let progress):
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            ProgressView(value: progress)
                                .frame(width: 200)
                            Text("\(Int(progress * 100))%")
                                .font(.callout).monospacedDigit()
                        }
                        Text("Preparing model… Splash will download and prepare the weights.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Stop") {
                            isPreparing = false
                            preparer.reset()
                            preparerOutput = ""
                        }
                    }
                case .ready(let modelId):
                    VStack(alignment: .leading, spacing: 8) {
                        // The Model ID the user typed wins. Splash's parsed
                        // "identity:" line is only a fallback, and "local/default"
                        // means parsing found nothing — so prefer the folder name,
                        // the same default the Model ID field pre-fills. The old
                        // code always saved the parsed value, silently discarding
                        // whatever was typed.
                        let effectiveId = effectivePreparedModelId(
                            typed: localModelId, parsed: modelId, modelDir: localModelDir)
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text("Model \(effectiveId) is ready.").font(.callout.weight(.medium))
                        }
                        Text("The model has been prepared and can now be selected and started.")
                            .font(.caption).foregroundStyle(.secondary)
                        if !preparerOutput.isEmpty {
                            Text(preparerOutput.prefix(200) + (preparerOutput.count > 200 ? "…" : ""))
                                .font(.caption).monospaced().foregroundStyle(.tertiary)
                        }
                        HStack {
                            Button("Save & add to models list") {
                                controller.configuration.localModelId = effectiveId
                                controller.configuration.localModelDir = localModelDir
                                controller.configuration.localDraftModel = localDraftModel
                                controller.configuration.localMmproj = localMmproj
                                controller.configuration.model = effectiveId
                                refreshModels()
                                preparer.reset()
                                preparerOutput = ""
                            }
                            .buttonStyle(.borderedProminent)
                            Button("Start Splash with this model") {
                                controller.configuration.localModelId = effectiveId
                                controller.configuration.localModelDir = localModelDir
                                controller.configuration.localDraftModel = localDraftModel
                                controller.configuration.localMmproj = localMmproj
                                preparer.reset()
                                preparerOutput = ""
                                controller.start()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(SplashTheme.accent)
                            Button("Discard") {
                                preparer.reset()
                                preparerOutput = ""
                            }
                            .buttonStyle(.link)
                        }
                    }
                case .failed(let message):
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.red)
                            Text("Preparation failed").font(.callout.weight(.medium))
                        }
                        Text(message).font(.caption).foregroundStyle(.red)
                        Button("Try again") {
                            preparer.reset()
                            preparerOutput = ""
                        }
                            .buttonStyle(.link)
                    }
                }
            }

            Panel("API access", symbol: "lock.shield") {
                Text(controller.hasAPIKey ? "Saved in Keychain" : "No API key saved")
                    .foregroundStyle(.secondary)
                HStack {
                    SettingLabel("New API key", helpText: "Optional key saved in macOS Keychain. API clients must send it as a Bearer token. The saved key is never shown here.")
                    SecureField("", text: $keyDraft, prompt: Text("Enter a key"))
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .frame(width: 230)
                        .accessibilityLabel("New API key")
                        .disabled(controller.state.isRunning)
                        .onSubmit(saveKey)
                }
                HStack {
                    Button("Save key", action: saveKey)
                        .disabled(keyDraft.isEmpty || controller.state.isRunning)
                    Button("Remove key") { controller.removeAPIKey() }
                        .disabled(!controller.hasAPIKey || controller.state.isRunning)
                }
                // Splash reads the key only when it starts, so changes wait until it's stopped.
                if controller.state.isRunning {
                    Notice("Stop Splash to change the API key. The key is applied when Splash starts.", symbol: "lock")
                }
                if let error = controller.keyErrorMessage { Text(error).foregroundStyle(.red) }
            }
        }
    }

    private func refreshModels() {
        // Pass the saved local Model ID so the list shows the name the user
        // typed instead of Splash's auto-detected family name.
        let typedId = controller.configuration.localModelId
        let typedDir = controller.configuration.localModelDir
        installedModels = SplashModelDiscovery.installedModels(localModelId: typedId,
                                                               localModelDir: typedDir)
        Task {
            let storage = await Task.detached(priority: .utility) {
                SplashModelStorage.scan(localModelId: typedId, localModelDir: typedDir)
            }.value
            modelStorage = storage
        }
        refreshCacheSizes()
    }

    // MARK: - Model Cache

    @ViewBuilder
    private var cachePanel: some View {
        Group {
            HStack {
                SettingLabel("Models and Cache (SSD, persistent) size", helpText: "Installed models, their on-disk footprint, and SSD KV cache usage.")
                Spacer()
                Button("Refresh") { refreshModels() }
                    .font(.caption)
            }
            
            if modelStorage?.models.isEmpty == true {
                Text("No models found.").foregroundStyle(.secondary)
            } else {
                ForEach(modelStorage?.models ?? []) { entry in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(entry.id)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(entry.locations.first?.path ?? "—")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: entry.bytes, countStyle: .file))
                            .foregroundStyle(.secondary)
                        Button("Delete", role: .destructive) {
                            confirmingDelete = entry
                            showingDeleteConfirm = true
                        }
                        .font(.caption)
                        .disabled(isLocked)
                    }
                    .padding(.vertical, 2)
                }
            }
            
            // SSD KV cache
            if let ssdPath = modelStorage?.ssdCachePath, modelStorage?.ssdCacheBytes ?? 0 > 0 {
                HStack {
                    VStack(alignment: .leading) {
                        Text("SSD KV cache")
                            .lineLimit(1)
                        Text(ssdPath)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: modelStorage!.ssdCacheBytes, countStyle: .file))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                .padding(.top, 8)
            }
            
            // Persistent KV cache
            if let persistPath = modelStorage?.persistentCachePath, modelStorage?.persistentCacheBytes ?? 0 > 0 {
                HStack {
                    VStack(alignment: .leading) {
                        Text("Persistent KV cache")
                            .lineLimit(1)
                        Text(persistPath)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: modelStorage!.persistentCacheBytes, countStyle: .file))
                        .foregroundStyle(.secondary)
                    Button("Delete", role: .destructive) {
                        showingCacheDeleteConfirm = true
                    }
                    .font(.caption)
                }
                .padding(.vertical, 2)
                .padding(.top, 4)
            }
        }
        .confirmationDialog(
            "Delete persistent KV cache?",
            isPresented: $showingCacheDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete Cache", role: .destructive) {
                guard let path = modelStorage?.persistentCachePath else { return }
                Task {
                    try? FileManager.default.removeItem(atPath: path)
                    let storage = await Task.detached(priority: .utility) { SplashModelStorage.scan() }.value
                    await MainActor.run { modelStorage = storage }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all cached KV prefix data. Splash will rebuild it on next use.")
        }
        .confirmationDialog(
            confirmingDelete.map { "Delete \($0.id)?" } ?? "Delete model?",
            isPresented: $showingDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let entry = confirmingDelete {
                    deleteModel(entry)
                }
                confirmingDelete = nil
            }
            Button("Cancel", role: .cancel) {
                confirmingDelete = nil
            }
        } message: {
            Text("This will remove the model and its source files. This action cannot be undone.")
        }
        .sheet(isPresented: $showingDraftDownload) {
            VStack(spacing: 16) {
                Text(draftDownloading ? "Downloading draft…" : "Download draft model")
                    .font(.headline)
                if draftDownloading {
                    ProgressView(value: draftDownloadProgress)
                        .frame(width: 320)
                    Text("\(Int(draftDownloadProgress * 100))%")
                        .font(.callout).monospacedDigit()
                    if !draftDownloadOutput.isEmpty {
                        Text(String(draftDownloadOutput.suffix(120)))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: 380, alignment: .leading)
                            .lineLimit(2)
                    }
                    Button("Cancel") {
                        showingDraftDownload = false
                    }
                } else {
                    if !draftDownloadOutput.isEmpty {
                        Text(draftDownloadOutput)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: 380, alignment: .leading)
                    }
                    TextField("Drafter's HF repo ID (e.g. incoai/Inkling-2-Mini-DFlash2)", text: $draftDownloadId)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 380)
                    HStack {
                        Button("Cancel") {
                            showingDraftDownload = false
                        }
                        Button("Download") {
                            draftDownloadProgress = 0
                            executeDraftDownload()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(draftDownloadId.isEmpty)
                    }
                }
            }
            .padding(24)
        }
    }
    
    private func refreshCacheSizes() {
        // modelStorage is already populated by refreshModels()
    }
    
    private func deleteModel(_ entry: SplashModelStorage.Model) {
        Task {
            let fm = FileManager.default
            let modelsRoot = SplashModelDiscovery.directory
            
            if entry.id.hasPrefix("local/") {
                // Local model: remove .selections symlink, .resolved dir, and source files
                let selectionsDir = modelsRoot.appendingPathComponent(".selections")
                let selections = (try? fm.contentsOfDirectory(at: selectionsDir, includingPropertiesForKeys: nil)) ?? []
                for selection in selections {
                    let resolved = (try? selection.resolvingSymlinksInPath()) ?? selection
                    let modelJSON = resolved.appendingPathComponent("model.json")
                    if let data = try? String(contentsOf: modelJSON, encoding: .utf8),
                       let json = try? JSONSerialization.jsonObject(with: data.data(using: .utf8)!, options: []),
                       let dict = json as? [String: Any],
                       let sourcePath = dict["model"] as? String,
                       // Match the source directory the entry resolves to. With unique
                       // per-variant local IDs this is the only precise match — comparing
                       // family names could delete a different variant of the same family.
                       SplashModelDiscovery.resolvedDirectories[entry.id] == sourcePath {
                        try? fm.removeItem(at: selection)
                        try? fm.removeItem(at: resolved)
                        // The selection's recorded source directory (matched
                        // above) — the real model files live there.
                        try? fm.removeItem(atPath: sourcePath)
                        break
                    }
                }
            }
            
            // Also remove from any location the model reports
            for location in entry.locations {
                if location.path.hasPrefix("/") {
                    try? fm.removeItem(atPath: location.path)
                }
            }
            
            // Remove from models directory (for owner/repo models)
            if !entry.id.hasPrefix("local/") {
                let modelPath = modelsRoot.appendingPathComponent(entry.id)
                try? fm.removeItem(at: modelPath)
            }
            
            // Force re-scan
            let storage = await Task.detached(priority: .utility) { SplashModelStorage.scan() }.value
            await MainActor.run {
                modelStorage = storage
            }
        }
    }

    /// Each installed model's real size and location. Splash's models folder holds only links,
    /// so "Show files" opens the folder that actually contains the model's files.
    @ViewBuilder
    private var installedModelsList: some View {
        if let storage = modelStorage, !storage.models.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(storage.models) { model in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.id).font(.callout).textSelection(.enabled)
                            Text(modelDetail(model)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Text(formattedFileSize(model.bytes + model.preparedBytes)).font(.callout.weight(.medium)).monospacedDigit()
                        Button("Show files") { revealInFinder(model.locations.first) }
                            .disabled(model.locations.isEmpty)
                            .help(model.locations.map(\.path).joined(separator: "\n"))
                    }
                    .padding(.vertical, 9)
                    Divider()
                }
            }
            .padding(.horizontal, 14)
            .background(SplashTheme.inset, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func modelDetail(_ model: SplashModelStorage.Model) -> String {
        var parts = [model.format.rawValue]
        if model.preparedBytes > 0 {
            parts.append("\(formattedFileSize(model.bytes)) download + \(formattedFileSize(model.preparedBytes)) prepared")
        }
        if model.sharedBytes > 0 { parts.append("\(formattedFileSize(model.sharedBytes)) shared with other models") }
        if model.locations.count > 1 { parts.append("files in \(model.locations.count) folders") }
        return parts.joined(separator: " · ")
    }

    private func preparedCacheDetail(_ storage: SplashModelStorage) -> String {
        let summary = "Weights Splash converted for its engine. Rebuilt automatically if removed."
        guard storage.orphanedPreparedBytes > 0 else { return summary }
        return "\(formattedFileSize(storage.orphanedPreparedBytes)) is from models that are no longer installed. "
            + "Splash doesn't remove it when a model is deleted; it's safe to delete. " + summary
    }

    private func formattedFileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func revealInFinder(_ url: URL?) {
        guard let url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func saveKey() {
        guard !keyDraft.isEmpty, !controller.state.isRunning else { return }
        controller.saveAPIKey(keyDraft)
        if controller.keyErrorMessage == nil { keyDraft = "" }
    }

    private func splitList(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private var isLocked: Bool { controller.state.isRunning }

    /// The explicitly selected preset tag ("none", "" = Custom, or a preset
    /// name). Editing fields never changes it — Update saves edits into the
    /// selected preset.
    private var selectedSamplingPresetTag: String {
        controller.configuration.samplingPresetSelection ?? ""
    }

    /// True when the selection names an existing preset (Update/Delete apply).
    private var isSelectedRealPreset: Bool {
        let tag = selectedSamplingPresetTag
        guard !tag.isEmpty, tag != "none" else { return false }
        return controller.configuration.samplingPresets?.contains { $0.name == tag } ?? false
    }

    private func updateSelectedPreset() {
        guard let name = controller.configuration.samplingPresetSelection, !name.isEmpty, name != "none",
              var presets = controller.configuration.samplingPresets,
              let index = presets.firstIndex(where: { $0.name == name }) else { return }
        presets[index].values = controller.configuration.currentSamplingValues
        controller.configuration.samplingPresets = presets
    }

    /// Preset picker: "none" clears every field (server defaults), "" is
    /// Custom (fields as edited), a name applies that preset. The selection
    /// is explicit and survives field edits; "None" displays as Custom once
    /// the fields hold values again.
    private var samplingPresetSelection: Binding<String> {
        Binding(
            get: {
                let tag = selectedSamplingPresetTag
                if tag == "none", !controller.configuration.currentSamplingValues.isEmpty { return "" }
                return tag
            },
            set: { selection in
                controller.configuration.samplingPresetSelection = selection.isEmpty ? nil : selection
                switch selection {
                case "none":
                    controller.configuration.clearSampling()
                case "":
                    break // Custom — fields stay as edited.
                default:
                    if let preset = controller.configuration.samplingPresets?.first(where: { $0.name == selection }) {
                        controller.configuration.applySamplingPreset(preset)
                    }
                }
            }
        )
    }

    private func saveSamplingPreset() {
        let name = newPresetName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        var presets = controller.configuration.samplingPresets ?? []
        if let index = presets.firstIndex(where: { $0.name == name }) {
            presets[index].values = controller.configuration.currentSamplingValues
        } else {
            presets.append(SplashConfiguration.SamplingPreset(name: name,
                                                              values: controller.configuration.currentSamplingValues))
        }
        presets.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        controller.configuration.samplingPresets = presets
        controller.configuration.samplingPresetSelection = name
        newPresetName = ""
    }

    private func deleteSelectedPreset() {
        guard let name = controller.configuration.samplingPresetSelection else { return }
        controller.configuration.samplingPresets?.removeAll { $0.name == name }
        controller.configuration.samplingPresetSelection = nil // fields keep their values
    }

    /// Binding for an optional sampling field: empty text stores nil so saved
    /// settings stay clean and the engine only receives flags that are set.
    private func samplingBinding(_ keyPath: WritableKeyPath<SplashConfiguration, String?>) -> Binding<String> {
        Binding(
            get: { controller.configuration[keyPath: keyPath] ?? "" },
            set: { controller.configuration[keyPath: keyPath] = $0.isEmpty ? nil : $0 }
        )
    }

    private func samplingCell(_ title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(title)
        }
    }

    private func field(_ title: String, text: Binding<String>, prompt: String,
                       defaultValue: String, helpText: String) -> some View {
        SettingField(title, text: text, prompt: prompt, defaultValue: defaultValue,
                     helpText: helpText, isLocked: isLocked)
    }

    // MARK: - File pickers

    private func chooseLocalModel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            localModelDir = url.path
            if localModelId.isEmpty {
                let name = url.lastPathComponent
                localModelId = "local/\(name)"
            }
        }
    }

    private func chooseDraftModel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            localDraftModel = url.path
        }
    }

    private func downloadDraftModel() {
        draftDownloadId = ""
        draftDownloadOutput = ""
        showingDraftDownload = true
    }

    private func executeDraftDownload() {
        guard !draftDownloadId.isEmpty else { return }
        let parts = draftDownloadId
            .components(separatedBy: "/")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard parts.count == 2 else {
            draftDownloadOutput = "Invalid repo ID. Use format: author/model-name"
            return
        }
        let repoId = "\(parts[0])/\(parts[1])"
        draftDownloading = true
        draftDownloadOutput = ""
        draftDownloadProgress = 0

        let modelsRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Splash/models", isDirectory: true)
        // Owner-prefixed folder (incoai-Qwen4-35B-A3B-DFlash2): different owners'
        // same-named repos — and case variants like Dflash2/DFlash2 — no longer
        // collide on the case-insensitive volume; re-downloading the same repo
        // still replaces it, which is the intended update behavior.
        let finalName = "\(parts[0])-\(parts[1])"
        let finalDir = modelsRoot.appendingPathComponent(finalName, isDirectory: true)
        // Stage the clone and only swap it in once the weights verify — a failed
        // download must never destroy an existing draft. The old code deleted
        // the target first, cloned second, and ignored the exit status.
        let stagingDir = modelsRoot.appendingPathComponent(
            ".download-\(finalName)-\(UUID().uuidString.prefix(8).lowercased())",
            isDirectory: true)

        DispatchQueue.global(qos: .userInitiated).async {
            Self.runDraftDownload(repoId: repoId, stagingDir: stagingDir, finalDir: finalDir) { line in
                DispatchQueue.main.async {
                    self.draftDownloadOutput = line
                    let value = Self.draftGitProgress(line)
                    if value > 0 { self.draftDownloadProgress = value }
                }
            } completion: { success, message in
                DispatchQueue.main.async {
                    self.draftDownloading = false
                    if success {
                        self.localDraftModel = finalDir.path
                        self.showingDraftDownload = false
                        self.draftDownloadOutput = ""
                    } else {
                        // Keep the sheet open so the error stays visible and the
                        // user can retry with a corrected repo ID.
                        self.draftDownloadOutput = message
                    }
                }
            }
        }
    }

    /// Clones `repoId` into `stagingDir`, verifies real weights landed, then
    /// swaps the finished clone into `finalDir`. Runs synchronously on a
    /// background queue; `progress` receives the accumulated git output and
    /// `completion` runs once with the outcome.
    private static func runDraftDownload(
        repoId: String,
        stagingDir: URL,
        finalDir: URL,
        progress: @escaping (String) -> Void,
        completion: @escaping (Bool, String) -> Void
    ) {
        let fm = FileManager.default
        // A GUI app inherits launchd's minimal PATH — without Homebrew's bin
        // directories git cannot find git-lfs, and cloning an LFS repo yields
        // pointer files (or fails the checkout outright). Terminal clones work,
        // in-app ones didn't, for exactly this reason.
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (environment["PATH"] ?? "/usr/bin:/bin")
            + ":/opt/homebrew/bin:/usr/local/bin"

        func runGit(_ arguments: [String]) -> (status: Int32, output: String) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = arguments
            process.environment = environment
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            var collected = Data()
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else { return }
                collected.append(data)
                progress(String(decoding: collected, as: UTF8.self))
            }
            do {
                try process.run()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                return (-1, "Failed to start git: \(error.localizedDescription)")
            }
            process.waitUntilExit()
            pipe.fileHandleForReading.readabilityHandler = nil
            collected.append(pipe.fileHandleForReading.readDataToEndOfFile())
            return (process.terminationStatus, String(decoding: collected, as: UTF8.self))
        }

        try? fm.createDirectory(at: finalDir.deletingLastPathComponent(),
                                withIntermediateDirectories: true)

        // 1. Clone into the staging directory (shallow — drafts are weights).
        //    --progress: without it git suppresses the progress meter whenever
        //    stderr is not a TTY — which it never is inside a GUI app — and the
        //    download bar would sit at 0% for the entire clone.
        progress("Cloning \(repoId)…")
        let clone = runGit(["clone", "--progress", "--depth", "1",
                            "https://huggingface.co/\(repoId)", stagingDir.path])
        guard clone.status == 0 else {
            try? fm.removeItem(at: stagingDir)
            completion(false, "Download failed — git clone exited \(clone.status). Check the repo ID and your connection to huggingface.co, then try again.\(clone.output.suffix(300))")
            return
        }

        // 2. Pointer files mean the LFS weights never arrived; pull them now.
        if containsLFSPointers(stagingDir) {
            progress("Downloading model weights (Git LFS)…")
            let pull = runGit(["-C", stagingDir.path, "lfs", "pull"])
            if pull.status != 0 || containsLFSPointers(stagingDir) {
                try? fm.removeItem(at: stagingDir)
                completion(false, "The model weights did not download (Git LFS failed). Make sure Git LFS is installed (brew install git-lfs, then git lfs install) and try again.\(pull.output.suffix(300))")
                return
            }
        }

        // 3. Verify real weights before touching any existing draft.
        guard hasWeightFiles(stagingDir) else {
            try? fm.removeItem(at: stagingDir)
            completion(false, "The clone finished but no weight files (over 1 MB: .safetensors, .bin, .gguf, …) were found. Is this really a draft-model repository?")
            return
        }

        // 4. Swap: the old draft is removed only now that the new one verifies.
        //    Owner-prefixed names keep different owners' drafts side by side;
        //    re-downloading the same repo replaces it on purpose.
        do {
            if fm.fileExists(atPath: finalDir.path) {
                try fm.removeItem(at: finalDir)
            }
            try fm.moveItem(at: stagingDir, to: finalDir)
        } catch {
            try? fm.removeItem(at: stagingDir)
            completion(false, "Could not install the download: \(error.localizedDescription)")
            return
        }
        progress("Installed.")
        completion(true, "")
    }

    /// True when any small file under `directory` is a Git-LFS pointer, i.e.
    /// the real content never downloaded.
    private static func containsLFSPointers(_ directory: URL) -> Bool {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return false }
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize, size < 4096 else { continue }
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else { continue }
            defer { try? handle.close() }
            let prefix = (try? handle.read(upToCount: 64)) ?? Data()
            if String(decoding: prefix, as: UTF8.self)
                .hasPrefix("version https://git-lfs.github.com/spec/v1") {
                return true
            }
        }
        return false
    }

    /// True when the directory holds at least one plausible weight file over 1 MB.
    private static func hasWeightFiles(_ directory: URL) -> Bool {
        let weightExtensions: Set<String> = ["safetensors", "bin", "gguf", "pt", "npz", "onnx", "mlmodel"]
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return false }
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize, size > 1_000_000,
                  weightExtensions.contains(fileURL.pathExtension.lowercased()) else { continue }
            return true
        }
        return false
    }

    /// Maps git progress output to 0…1; later stages override earlier ones.
    private static func draftGitProgress(_ text: String) -> Double {
        let stages: [(pattern: String, base: Double, span: Double)] = [
            ("Checking out files:", 80, 0.20),
            ("Resolving deltas:", 60, 0.20),
            ("Receiving objects:", 0, 0.60),
        ]
        for stage in stages {
            guard let range = text.range(of: stage.pattern, options: .backwards) else { continue }
            let after = text[range.upperBound...]
            if let pctRange = after.range(of: #"^\s*\d+"#, options: .regularExpression),
               let percent = Double(String(text[pctRange]).trimmingCharacters(in: .whitespaces)),
               percent > 0 {
                return min(stage.base + percent / 100.0 * stage.span, 1.0)
            }
        }
        return 0
    }

    private func chooseMmproj() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.plainText, .item]
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            localMmproj = url.path
        }
    }

    private struct LocalModelInfo {
        let name: String
        let path: String
        let size: String
    }

    private func localModelInfo() -> LocalModelInfo {
        let url = URL(fileURLWithPath: localModelDir)
        var totalSize: Int64 = 0
        func walk(_ path: URL) {
            guard let enumerator = FileManager.default.enumerator(at: path, includingPropertiesForKeys: [.fileSizeKey]) else { return }
            for case let file as URL in enumerator {
                guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true else { continue }
                totalSize += Int64(values.fileSize ?? 0)
            }
        }
        walk(url)
        return LocalModelInfo(
            name: url.lastPathComponent,
            path: localModelDir,
            size: ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
        )
    }

    /// The model ID to save after preparation: the typed Model ID wins, then
    /// Splash's parsed identity, then the folder name (the field's own default).
    private func effectivePreparedModelId(typed: String, parsed: String, modelDir: String) -> String {
        let trimmed = typed.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed }
        if parsed != "local/default" { return parsed }
        return "local/\(URL(fileURLWithPath: modelDir).lastPathComponent)"
    }

    private func chooseLoraDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder that holds your LoRA adapter folders"
        if panel.runModal() == .OK, let url = panel.url {
            controller.configuration.loraDirectory = url.path
        }
    }

    private func startLoraDownload() {
        loraDownloaderOutput = ""
        loraDownloader.download(repoId: downloadLoraId,
                                destinationDirectory: effectiveLoraDirectory) { line in
            Task { @MainActor in
                self.loraDownloaderOutput += line + "\n"
                if self.loraDownloaderOutput.count > 4000 {
                    self.loraDownloaderOutput = String(self.loraDownloaderOutput.suffix(2000))
                }
            }
        }
    }

    /// Runs the Hub download through the selected engine version, resolving
    /// the executable the same way the local-model preparer does.
    private func startModelDownload() {
        downloaderOutput = ""
        downloader.port = 8003
        if let selectedVersion = controller.configuration.selectedEngineVersion, !selectedVersion.isEmpty,
           let version = SplashVersionDiscovery.installedVersions().first(where: { $0.name == selectedVersion }) {
            downloader.executablePath = version.pythonPath
            downloader.launcherPath = version.launcherPath
        } else {
            downloader.executablePath = controller.executable?.path ?? "splash-m1"
            downloader.launcherPath = nil
        }
        downloader.download(modelId: downloadModelId) { line in
            Task { @MainActor in
                self.downloaderOutput += line + "\n"
                if self.downloaderOutput.count > 4000 {
                    self.downloaderOutput = String(self.downloaderOutput.suffix(2000))
                }
            }
        }
    }

    private func prepareLocalModel() {
        isPreparing = true
        preparerOutput = ""

        // Configure the stored preparer with the selected engine version
        preparer.port = 8002
        if let selectedVersion = controller.configuration.selectedEngineVersion, !selectedVersion.isEmpty,
           let version = SplashVersionDiscovery.installedVersions().first(where: { $0.name == selectedVersion }) {
            preparer.executablePath = version.pythonPath
            preparer.launcherPath = version.launcherPath
        } else {
            preparer.executablePath = controller.executable?.path ?? "splash-m1"
            preparer.launcherPath = nil
        }

        let modelId = localModelId.isEmpty ? "local/default" : localModelId

        preparer.prepare(
            modelId: modelId,
            modelDirectory: localModelDir,
            draftModel: localDraftModel.isEmpty ? nil : localDraftModel,
            mmproj: localMmproj.isEmpty ? nil : localMmproj,
            maxMemory: nil
        ) { line in
            Task { @MainActor in
                self.preparerOutput += line + "\n"
            }
        }
    }
}
