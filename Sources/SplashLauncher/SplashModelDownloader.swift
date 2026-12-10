import Foundation

/// Downloads a model from the Hugging Face Hub by running Splash exactly the
/// way a normal start does: `splash serve --model <repo-id>` makes Splash
/// download and prepare the model — and any compatible draft model the family
/// needs — when they are not installed yet. The temporary server runs on its
/// own port; as soon as Splash's /status reports ready the model is installed,
/// so the process is stopped and the list can refresh.
///
/// Readiness is polled from /status rather than parsed from the output: the
/// loose "ready" substring also matches lines like "Splash is already
/// serving…", which would declare success before anything downloaded.
final class SplashModelDownloader: ObservableObject {
    enum State: Equatable {
        case idle
        case downloading(progress: Float)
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

    private var process: Process?
    private var statusTimer: Timer?
    private var partialLine = Data()
    private var requestedModelId = ""

    /// Port for the temporary server — distinct from the main server (8000/8001)
    /// and the local-model preparer (8002).
    var port: Int = 8003

    /// Full path to the Python interpreter running Splash's launcher.
    var executablePath: String = "splash-m1"
    /// Optional launcher script: `executablePath -u launcherPath serve …`.
    var launcherPath: String? = nil

    var isBusy: Bool {
        if case .downloading = state { return true }
        return false
    }

    /// Runs `serve --model <modelId>` so Splash downloads and prepares it.
    /// The outputHandler callback receives each line of Splash's output.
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

        var args: [String]
        if let launcherPath {
            args = ["-u", launcherPath, "serve",
                    "--model", trimmed,
                    "--port", String(port),
                    "--no-webui"]
        } else {
            args = ["serve", "--model", trimmed,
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
        state = .downloading(progress: 0)

        self.process = process

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async {
                self?.processPipeData(data, outputHandler: outputHandler)
            }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                self?.handleExit()
            }
        }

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

    func processPipeData(_ data: Data, outputHandler: ((String) -> Void)?) {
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
        // Download progress, best effort: any "NN%" on a transfer line.
        if line.contains("Downloading") || line.contains("Receiving objects") || line.contains("Progress") {
            if let range = line.range(of: #"\d+%"#), case .downloading = state {
                let text = String(line[range]).dropLast()
                if let percent = Int(text), percent > 0 {
                    state = .downloading(progress: min(Float(percent) / 100.0, 1.0))
                }
            }
        }
        // Fatal errors: fail fast instead of waiting for the process to exit.
        if case .downloading = state, line.contains("Error:") || line.contains("error:") {
            let message = line.trimmingCharacters(in: .whitespaces)
            fail(message: message.isEmpty ? "Splash reported an error." : message)
        }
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

    private func fail(message: String) {
        stopStatusPolling()
        state = .failed(message: message)
        process?.terminate()
    }

    private func handleExit() {
        process = nil
        stopStatusPolling()
        if case .downloading = state {
            state = .failed(message: "Splash exited before the model was ready. Check the output for details.")
        }
    }

    private func stopStatusPolling() {
        statusTimer?.invalidate()
        statusTimer = nil
    }

    func reset() {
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