import Foundation

/// Downloads PEFT LoRA adapters from the Hugging Face Hub into a LoRA
/// directory via git clone — the same staging + LFS handling as the draft
/// downloader. Repositories are normalised to flat adapter folders: a repo
/// whose root holds adapter_config.json + adapter_model.safetensors becomes
/// one folder named <owner>-<repo>; a repo holding several adapters in
/// subfolders contributes one folder per subfolder (<owner>-<repo>-<sub>).
/// The picker only looks at direct children of the LoRA directory, so
/// flattening here keeps nested repos visible.
final class SplashLoraDownloader: ObservableObject {
    enum State: Equatable {
        case idle
        case downloading(progress: Float, message: String)
        case ready(folderNames: [String])
        case failed(message: String)
    }

    @Published private(set) var state: State = .idle

    private var stagingURL: URL?
    private var currentGit: Process?
    /// Incremented per download; a cancelled/superseded run's results are
    /// discarded instead of overwriting the user's reset.
    private var generation = 0

    var isBusy: Bool {
        if case .downloading = state { return true }
        return false
    }

    /// True when `url` holds a PEFT adapter — the engine's exact requirement
    /// (install/local.py `_lora_files`).
    static func isAdapterFolder(_ url: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: url.appendingPathComponent("adapter_config.json").path)
            && fm.fileExists(atPath: url.appendingPathComponent("adapter_model.safetensors").path)
    }

    /// Adapter folder names directly inside `directory` (dot-folders skipped), sorted.
    static func validAdapterFolders(in directory: String) -> [String] {
        let url = URL(fileURLWithPath: directory)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        return entries.compactMap { entry in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: entry.path, isDirectory: &isDirectory),
                  isDirectory.boolValue,
                  !entry.lastPathComponent.hasPrefix("."),
                  isAdapterFolder(entry) else { return nil }
            return entry.lastPathComponent
        }.sorted()
    }

    func download(repoId: String, destinationDirectory: String, outputHandler: ((String) -> Void)? = nil) {
        guard case .idle = state else { return }
        let trimmed = repoId.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              !trimmed.contains(where: { $0.isWhitespace }) else {
            state = .failed(message: "Enter a repository ID like mlx-community/Qwen4-LoRA (owner/repository).")
            return
        }
        let owner = String(parts[0])
        let repo = String(parts[1])
        let dest = URL(fileURLWithPath: destinationDirectory, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        } catch {
            state = .failed(message: "Cannot create the LoRA directory: \(error.localizedDescription)")
            return
        }
        let staging = dest.appendingPathComponent(
            ".lora-staging-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        stagingURL = staging
        generation += 1
        let runGeneration = generation

        state = .downloading(progress: 0, message: "Cloning \(owner)/\(repo)…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.runClone(generation: runGeneration, owner: owner, repo: repo,
                           staging: staging, dest: dest, outputHandler: outputHandler)
        }
    }

    private func runClone(generation: Int, owner: String, repo: String,
                          staging: URL, dest: URL, outputHandler: ((String) -> Void)?) {
        let fm = FileManager.default
        // GUI apps inherit launchd's minimal PATH — without Homebrew's bin
        // directories git cannot find git-lfs (same fix as the draft downloader).
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"

        func runGit(_ arguments: [String]) -> (status: Int32, output: String) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = arguments
            process.environment = env
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            var collected = Data()
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else { return }
                collected.append(data)
                let text = String(decoding: data, as: UTF8.self)
                DispatchQueue.main.async {
                    guard generation == self.generation else { return }
                    outputHandler?(text)
                    if case .downloading = self.state, let range = text.range(of: #"\d+%"#) {
                        let value = Int(String(text[range]).dropLast()) ?? 0
                        if value > 0 {
                            self.state = .downloading(
                                progress: min(Float(value) / 100, 1),
                                message: "Cloning \(owner)/\(repo)…")
                        }
                    }
                }
            }
            do {
                try process.run()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                return (-1, "Failed to start git: \(error.localizedDescription)")
            }
            DispatchQueue.main.async {
                if generation == self.generation { self.currentGit = process }
            }
            process.waitUntilExit()
            pipe.fileHandleForReading.readabilityHandler = nil
            collected.append(pipe.fileHandleForReading.readDataToEndOfFile())
            return (process.terminationStatus, String(decoding: collected, as: UTF8.self))
        }

        let clone = runGit(["clone", "--progress", "--depth", "1",
                            "https://huggingface.co/\(owner)/\(repo)", staging.path])
        guard generation == self.generation else { try? fm.removeItem(at: staging); return }
        guard clone.status == 0 else {
            try? fm.removeItem(at: staging)
            fail("Download failed — git clone exited \(clone.status). Check the repo ID and your connection to huggingface.co.\(clone.output.suffix(300))")
            return
        }
        // Pointer files mean the LFS weights never arrived; pull them now.
        if containsLFSPointers(staging) {
            DispatchQueue.main.async {
                guard generation == self.generation else { return }
                self.state = .downloading(progress: 0, message: "Downloading adapter weights (Git LFS)…")
            }
            let pull = runGit(["-C", staging.path, "lfs", "pull"])
            guard generation == self.generation else { try? fm.removeItem(at: staging); return }
            if pull.status != 0 || containsLFSPointers(staging) {
                try? fm.removeItem(at: staging)
                fail("Adapter weights did not download (Git LFS failed). Install Git LFS (brew install git-lfs, then git lfs install) and retry.\(pull.output.suffix(300))")
                return
            }
        }

        // Normalise: the root adapter becomes one folder, or each adapter
        // subfolder becomes its own folder. Existing names gain a -2/-3 suffix.
        var moved: [String] = []
        let baseName = "\(owner)-\(repo)"
        if Self.isAdapterFolder(staging) {
            if let name = uniqueName(baseName, in: dest),
               moveItem(staging, to: dest.appendingPathComponent(name, isDirectory: true)) {
                moved.append(name)
            }
        } else if let subdirs = try? fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: [.isDirectoryKey]) {
            for sub in subdirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: sub.path, isDirectory: &isDirectory),
                      isDirectory.boolValue, !sub.lastPathComponent.hasPrefix("."),
                      Self.isAdapterFolder(sub) else { continue }
                if let name = uniqueName("\(baseName)-\(sub.lastPathComponent)", in: dest),
                   moveItem(sub, to: dest.appendingPathComponent(name, isDirectory: true)) {
                    moved.append(name)
                }
            }
        }
        try? fm.removeItem(at: staging)

        guard generation == self.generation else { return }
        stagingURL = nil
        currentGit = nil
        if moved.isEmpty {
            fail("The clone finished but no PEFT adapter was found (adapter_config.json + adapter_model.safetensors). Is this really a LoRA repository?")
        } else {
            state = .ready(folderNames: moved)
        }
    }

    /// First free name under `base` (-2, -3, …) so re-downloads never clobber.
    private func uniqueName(_ base: String, in dest: URL) -> String? {
        let fm = FileManager.default
        var candidate = base
        var suffix = 2
        while fm.fileExists(atPath: dest.appendingPathComponent(candidate, isDirectory: true).path) {
            candidate = "\(base)-\(suffix)"
            suffix += 1
        }
        return candidate
    }

    private func moveItem(_ from: URL, to: URL) -> Bool {
        do {
            try FileManager.default.moveItem(at: from, to: to)
            return true
        } catch {
            return false
        }
    }

    /// True when any file in the tree is a Git LFS pointer (weights missing).
    private func containsLFSPointers(_ directory: URL) -> Bool {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return false }
        for case let file as URL in enumerator {
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            let head = (try? handle.read(upToCount: 128)) ?? Data()
            if String(decoding: head, as: UTF8.self).contains("version https://git-lfs.github.com/spec/v1") {
                return true
            }
        }
        return false
    }

    private func fail(_ message: String) {
        // Callers guard on the generation before failing; this only hops to main.
        DispatchQueue.main.async {
            self.state = .failed(message: message)
        }
    }

    func reset() {
        generation += 1
        currentGit?.terminate()
        currentGit = nil
        if let staging = stagingURL {
            try? FileManager.default.removeItem(at: staging)
        }
        stagingURL = nil
        state = .idle
    }

    deinit {
        currentGit?.terminate()
        if let staging = stagingURL {
            try? FileManager.default.removeItem(at: staging)
        }
    }
}