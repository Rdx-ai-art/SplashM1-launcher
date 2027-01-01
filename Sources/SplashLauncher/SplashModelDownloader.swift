import Foundation

/// Downloads a model from the Hugging Face Hub by running Splash's own
/// installer directly: `install/models.py --models <root> --model <id> prepare
/// --json-progress`. The installer downloads and prepares the model — and any
/// compatible draft the family needs (upstream._resolve_draft) — exactly the
/// way a normal start's _ensure_installed step does, minus starting a server.
///
/// Progress comes from the engine's own JSON protocol (install/hub.py
/// report_json_progress, built "for a front end"):
///   {"event":"download","repo":…,"done":…,"total":…}  cumulative bytes,
///                                                     aggregated per repo
///   {"event":"error","message":…}                     fail fast
///   {"event":"prepared","outcome":…}                  final success
/// Parsing splash's console output instead is unreliable: serve's download
/// bars are tqdm, which disables itself on a non-TTY pipe — the bar sat at
/// 0% forever. The serve-based flow remains as a fallback for engines whose
/// internal installer interface changed (detected by an early exit with no
/// protocol traffic).
final class SplashModelDownloader: ObservableObject {
    enum State: Equatable {
        case idle
        case downloading(progress: Float, message: String)
        case ready(modelId: String)
        case failed(message: String)

        var isFinal: Bool {
            switch self {
            case .idle, .downloading: return false
            case .ready, .failed: return true
            }
        }
    }

    @Published private(set) var state: State = .idle

    private enum Mode { case prepare, serve }

    private var mode: Mode = .prepare
    private var process: Process?
    private var statusTimer: Timer?
    private var partialLine = Data()
    private var requestedModelId = ""
    private var outputHandler: ((String) -> Void)?
    /// Per-repo cumulative (done, total) bytes for overall progress.
    private var repoProgress: [String: (done: Int, total: Int)] = [:]
    private var sawDownloadEvent = false
    private var sawErrorEvent = false
    /// Incremented per download/reset; stale runs' callbacks are discarded.
    private var generation = 0

    /// Full path to the Python interpreter running Splash's installer.
    var executablePath: String = "splash-m1"
    /// Splash's launcher script (…/<version>/install/launcher.py); the
    /// installer sits beside it at models.py. Nil → serve fallback.
    var launcherPath: String? = nil
    /// Splash's models root the installer writes selections into.
    var modelsRoot: String = "~/Library/Application Support/Splash/models"
    /// Port for the serve fallback's temporary server.
    var port: Int = 8003

    var isBusy: Bool {
        if case .downloading = state { return true }
        return false
    }

    /// Downloads and prepares `modelId` (and its family draft) via Splash's
    /// installer. The outputHandler callback receives each line of output.
    func download(modelId: String, outputHandler: ((String) -> Void)? = nil) {
        guard case .idle = state else { return }
        let trimmed = modelId.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              !trimmed.contains(where: { $0.isWhitespace }) else {
            state = .failed(message: "Enter a repository ID like mlx-community/Qwen4-35B-A3B-oQ6e-mtp (owner/repository).")
            return
        }
        requestedModelId = trimmed
        self.outputHandler = outputHandler
        repoProgress = [:]
        sawDownloadEvent = false
        sawErrorEvent = false
        generation += 1

        if let launcherPath {
            mode = .prepare
            startPrepare(modelId: trimmed, launcherPath: launcherPath)
        } else {
            mode = .serve
            startServe(modelId: trimmed)
        }
    }

    // MARK: - Prepare path (direct installer, JSON progress)

    private func startPrepare(modelId: String, launcherPath: String) {
        // …/<version>/install/launcher.py → …/<version>/install/models.py
        let installDir = URL(fileURLWithPath: launcherPath).deletingLastPathComponent()
        let installer = installDir.appendingPathComponent("models.py").path
        guard FileManager.default.fileExists(atPath: installer) else {
            // Engine layout unexpected — fall back to the serve flow.
            mode = .serve
            startServe(modelId: modelId)
            return
        }
        let root = installDir.deletingLastPathComponent().path

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.currentDirectoryURL = URL(fileURLWithPath: root)
        process.arguments = [installer,
                             "--models", (modelsRoot as NSString).expandingTildeInPath,
                             "--model", modelId,
                             "prepare", "--json-progress"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        partialLine = Data()
        self.process = process
        attach(pipe: pipe, process: process, generation: generation)

        state = .downloading(progress: 0, message: "Preparing \(modelId)… Splash will download the weights and any compatible draft.")
        do {
            try process.run()
        } catch {
            DispatchQueue.main.async {
                self.state = .failed(message: "Could not start Splash's installer: \(error.localizedDescription)")
            }
        }
    }

    private func handlePrepareExit(runGeneration: Int, status: Int32) {
        DispatchQueue.main.async {
            guard runGeneration == self.generation, case .downloading = self.state else { return }
            self.process = nil
            if status == 0 {
                self.state = .ready(modelId: self.requestedModelId)
            } else if !self.sawDownloadEvent, !self.sawErrorEvent {
                // Early exit with no protocol traffic — the engine's internal
                // interface may have changed; retry once via the serve flow.
                self.mode = .serve
                self.startServe(modelId: self.requestedModelId)
            } else {
                self.state = .failed(message: "Splash's installer exited with status \(status). See the output for details.")
            }
        }
    }

    // MARK: - Serve path (fallback: temporary server + /status polling)

    private func startServe(modelId: String) {
        var args: [String]
        if let launcherPath {
            args = ["-u", launcherPath, "serve",
                    "--model", modelId,
                    "--port", String(port),
                    "--no-webui"]
        } else {
            args = ["serve", "--model", modelId,
                    "--port", String(port),
                    "--no-webui"]
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = args

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        partialLine = Data()
        self.process = process
        attach(pipe: pipe, process: process, generation: generation)

        state = .downloading(progress: 0, message: "Downloading — Splash prepares the model and any compatible draft…")
        do {
            try process.run()
        } catch {
            DispatchQueue.main.async {
                self.state = .failed(message: "Could not start Splash: \(error.localizedDescription)")
            }
            return
        }
        startStatusPolling()
    }

    /// Polls the temporary server's /status; `ready: true` means the model
    /// (and draft) are fully installed and the server is serving.
    private func startStatusPolling() {
        statusTimer?.invalidate()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self, case .downloading = self.state else { return }
            guard let url = URL(string: "http://127.0.0.1:\(self.port)/status") else { return }
            var request = URLRequest(url: url)
            request.timeoutInterval = 2
            URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
                guard let self,
                      let data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      json["ready"] as? Bool == true else { return }
                DispatchQueue.main.async {
                    self.markReady()
                }
            }.resume()
        }
    }

    private func markReady() {
        guard case .downloading = state else { return }
        stopStatusPolling()
        state = .ready(modelId: requestedModelId)
        // Give Splash a moment to settle, then stop the temporary server —
        // the download is complete once it serves.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.process?.terminate()
        }
    }

    private func handleServeExit(runGeneration: Int) {
        DispatchQueue.main.async {
            guard runGeneration == self.generation else { return }
            self.process = nil
            self.stopStatusPolling()
            if case .downloading = self.state {
                self.state = .failed(message: "Splash exited before the model was ready. Check the output for details.")
            }
        }
    }

    // MARK: - Shared plumbing

    private func attach(pipe: Pipe, process: Process, generation: Int) {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async {
                self?.processPipeData(data)
            }
        }
        let runGeneration = generation
        process.terminationHandler = { [weak self] proc in
            guard let self else { return }
            if self.mode == .prepare {
                self.handlePrepareExit(runGeneration: runGeneration, status: proc.terminationStatus)
            } else {
                self.handleServeExit(runGeneration: runGeneration)
            }
        }
    }

    private func processPipeData(_ data: Data) {
        var buffer = partialLine + data
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
            processLine(line)
            outputHandler?(line)
            buffer = Data(buffer[buffer.index(after: newline)...])
        }
        partialLine = Data(buffer.suffix(4_096))
    }

    private func processLine(_ line: String) {
        // Engine JSON progress protocol (install/hub.py report_json_progress).
        if let data = line.data(using: .utf8),
           let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let kind = event["event"] as? String {
            switch kind {
            case "download":
                sawDownloadEvent = true
                let repo = event["repo"] as? String ?? "model"
                let done = event["done"] as? Int ?? 0
                let total = event["total"] as? Int ?? 0
                repoProgress[repo] = (done, total)
                let doneSum = repoProgress.values.reduce(0) { $0 + $1.done }
                let totalSum = repoProgress.values.reduce(0) { $0 + $1.total }
                if totalSum > 0, case .downloading = state {
                    let percent = min(Float(doneSum) / Float(totalSum), 1)
                    state = .downloading(progress: percent,
                                         message: "Downloading \(repo)… (\(formatBytes(doneSum)) of \(formatBytes(totalSum)))")
                }
            case "error":
                sawErrorEvent = true
                if case .downloading = state {
                    fail(message: event["message"] as? String ?? "Splash reported an error.")
                }
            default:
                break // "prepared" and anything else: the exit status decides.
            }
            return
        }
        // Human-readable output (serve fallback, diagnostics): best-effort %.
        if line.contains("Downloading") || line.contains("Receiving objects") || line.contains("Progress") {
            if let range = line.range(of: #"\d+%"#), case .downloading = state {
                let text = String(line[range]).dropLast()
                if let percent = Int(text), percent > 0 {
                    state = .downloading(progress: min(Float(percent) / 100.0, 1.0),
                                         message: "Downloading — Splash prepares the model and any compatible draft…")
                }
            }
        }
        // Fatal errors: fail fast instead of waiting for the process to exit.
        if case .downloading = state, line.contains("Error:") || line.contains("error:") {
            let message = line.trimmingCharacters(in: .whitespaces)
            fail(message: message.isEmpty ? "Splash reported an error." : message)
        }
    }

    private func formatBytes(_ bytes: Int) -> String {
        let mb = Double(bytes) / 1_048_576
        return mb >= 1024 ? String(format: "%.2f GB", mb / 1024) : String(format: "%.0f MB", mb)
    }

    private func fail(message: String) {
        stopStatusPolling()
        state = .failed(message: message)
        process?.terminate()
    }

    private func stopStatusPolling() {
        statusTimer?.invalidate()
        statusTimer = nil
    }

    func reset() {
        generation += 1
        stopStatusPolling()
        process?.terminate()
        process = nil
        state = .idle
    }

    deinit {
        stopStatusPolling()
        process?.terminate()
        process = nil
    }
}