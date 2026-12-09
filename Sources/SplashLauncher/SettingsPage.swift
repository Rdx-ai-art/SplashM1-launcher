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
            FlagInfo(option: "--max-concurrent-requests", value: "Requests the engine runs at once (1–8)"),
            FlagInfo(option: "--max-image-pixels", value: "Max pixels after resize (e.g. 4194304)"),
            FlagInfo(option: "--max-request-size", value: "Largest HTTP request body (e.g. 128MB)"),
            FlagInfo(option: "--offline", value: "No Hub check"),
            FlagInfo(option: "--ple-memory", value: "PLE table memory"),
            FlagInfo(option: "--prefill-bound-ms", value: "Prefill buffer bound (ms)"),
            FlagInfo(option: "--prefill-bound-scope", value: "Prefill bound scope (buffer | command)"),
            FlagInfo(option: "--prefill-mode", value: "Prefill mode (bounded | full)"),
            FlagInfo(option: "--queue-size", value: "Concurrent request limit"),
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
                                 helpText: "Server-wide defaults for requests that set no sampling parameters of their own; a value sent with a request always wins. Blank fields use the model family's published defaults (Splash 1.7.8+).")
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 10) {
                        samplingCell("Temperature", placeholder: "e.g. 0.7", text: samplingBinding(\.samplingTemperature))
                        samplingCell("Top p", placeholder: "e.g. 0.95", text: samplingBinding(\.samplingTopP))
                        samplingCell("Top k", placeholder: "e.g. 40", text: samplingBinding(\.samplingTopK))
                        samplingCell("Presence penalty", placeholder: "e.g. 0", text: samplingBinding(\.samplingPresencePenalty))
                        samplingCell("Frequency penalty", placeholder: "e.g. 0", text: samplingBinding(\.samplingFrequencyPenalty))
                        samplingCell("Repetition penalty", placeholder: "e.g. 1", text: samplingBinding(\.samplingRepetitionPenalty))
                        samplingCell("min p", placeholder: "e.g. 0.05", text: samplingBinding(\.samplingMinP))
                    }
                }
                .disabled(isLocked)
                HStack {
                    SettingLabel("KV cache format", helpText: "Precision of the context cache. int8 uses less memory; bf16 uses more memory for higher precision.")
                    Picker("", selection: $controller.configuration.kvFormat) {
                        Text("int8 (default)").tag("int8")
                        Text("bf16").tag("bf16")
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
                HStack {
                    SettingLabel("Disable web UI", defaultValue: "Web UI enabled",
                                 helpText: "Hides Splash's built-in browser chat page. The API remains available.")
                    Toggle("", isOn: $controller.configuration.noWebUI)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("Disable web UI")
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
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text("Model \(modelId) is ready.").font(.callout.weight(.medium))
                        }
                        Text("The model has been prepared and can now be selected and started.")
                            .font(.caption).foregroundStyle(.secondary)
                        if !preparerOutput.isEmpty {
                            Text(preparerOutput.prefix(200) + (preparerOutput.count > 200 ? "…" : ""))
                                .font(.caption).monospaced().foregroundStyle(.tertiary)
                        }
                        HStack {
                            Button("Save & add to models list") {
                                controller.configuration.localModelId = modelId
                                controller.configuration.localModelDir = localModelDir
                                controller.configuration.localDraftModel = localDraftModel
                                controller.configuration.localMmproj = localMmproj
                                controller.configuration.model = modelId
                                refreshModels()
                                preparer.reset()
                                preparerOutput = ""
                            }
                            .buttonStyle(.borderedProminent)
                            Button("Start Splash with this model") {
                                controller.configuration.localModelId = modelId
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
        installedModels = SplashModelDiscovery.installedModels()
        Task {
            let storage = await Task.detached(priority: .utility) { SplashModelStorage.scan() }.value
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
                       let family = dict["family"] as? String,
                       "local/\(family)" == entry.id {
                        try? fm.removeItem(at: selection)
                        try? fm.removeItem(at: resolved)
                        if let sourcePath = SplashModelDiscovery.resolvedDirectories[entry.id] {
                            try? fm.removeItem(atPath: sourcePath)
                        }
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
        draftDownloading = true
        draftDownloadOutput = ""
        draftDownloadProgress = 0

        let parts = draftDownloadId.components(separatedBy: "/")
        guard parts.count == 2 else {
            draftDownloading = false
            draftDownloadOutput = "Invalid repo ID. Use format: author/model-name"
            return
        }
        let repoName = parts[1]
        let cloneDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Splash/models/\(repoName)")

        // Remove existing clone if present
        try? FileManager.default.removeItem(at: cloneDir)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["clone", "https://huggingface.co/\(draftDownloadId)", cloneDir.path]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        var output = Data()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            output.append(data)
            let text = String(decoding: output, as: UTF8.self)
            Task { @MainActor in
                self.draftDownloadOutput = text
                // Parse git progress: "Receiving objects:  75% (1234/1645)"
                let patterns = ["Receiving objects:", "Resolving deltas:", "Checking out files:"]
                for pattern in patterns {
                    if let range = text.range(of: pattern) {
                        let afterPattern = text[range.upperBound...]
                        if let pctRange = afterPattern.range(of: #"^\s*\d+"#, options: .regularExpression) {
                            let numStr = String(text[pctRange]).trimmingCharacters(in: .whitespaces)
                            if let percent = Double(numStr), percent > 0 {
                                let base: Double
                                if text.contains("Receiving objects") { base = 0 }
                                else if text.contains("Resolving deltas") { base = 60 }
                                else { base = 80 }
                                let span: Double
                                if text.contains("Receiving objects") { span = 0.60 }
                                else if text.contains("Resolving deltas") { span = 0.20 }
                                else { span = 0.20 }
                                self.draftDownloadProgress = min((base + percent / 100.0 * span), 1.0)
                            }
                        }
                        break
                    }
                }
            }
        }

        process.terminationHandler = { _ in
            DispatchQueue.main.async {
                self.draftDownloading = false
                self.showingDraftDownload = false
                if FileManager.default.fileExists(atPath: cloneDir.path) {
                    self.localDraftModel = cloneDir.path
                }
            }
        }

        do {
            try process.run()
        } catch {
            draftDownloading = false
            draftDownloadOutput = "Failed to start git clone: \(error.localizedDescription)"
        }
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
