import Foundation

struct SplashModelDiscovery {
    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Splash/models", isDirectory: true)
    }

    /// Reasoning capabilities declared by a model's model.json (Splash 1.5+ assemblies).
    struct Reasoning: Equatable {
        let thinks: Bool
        let efforts: [String]
        let defaultEffort: String
    }

    /// Maps local model IDs to their original source directory path.
    /// Used by SplashServeArguments to pass --model-dir for assembled local models.
    static var resolvedDirectories: [String: String] = [:]

    /// Maps local model IDs to their draft model directory path.
    /// Used by SplashServeArguments to pass --draft-model.
    static var resolvedDraftDirectories: [String: String] = [:]

    /// Maps model IDs to the reasoning efforts their model.json declares. Models without
    /// a "reasoning" field fall back to SplashConfiguration's built-in guesses.
    static var reasoningMetadata: [String: Reasoning] = [:]

    /// True when a local model source is a GGUF file or a directory containing
    /// GGUF weights. MLX checkpoints keep their vision tower in the checkpoint
    /// and cannot be launched with a separate GGUF mmproj file.
    static func isGGUFModel(at path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        if url.pathExtension.lowercased() == "gguf" { return true }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return false
        }
        // Bounded recursive scan (top level plus two levels down): GGUF repos
        // commonly nest weights in quant subdirectories
        // (…/Qwen4-35B-A3B-GGUF/UD-Q4_K_XL/model.gguf). The vision/ subtree is
        // skipped — prepared MLX assemblies carry their own vision/mmproj.gguf,
        // and finding it would re-trigger the stale-projector failure this gate
        // exists to prevent.
        let fm = FileManager.default
        var queue: [(path: String, depth: Int)] = [(path, 0)]
        while let (dir, depth) = queue.popLast() {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries {
                let full = (dir as NSString).appendingPathComponent(entry)
                if (entry as NSString).pathExtension.lowercased() == "gguf" { return true }
                if depth < 2 {
                    var subIsDirectory: ObjCBool = false
                    if fm.fileExists(atPath: full, isDirectory: &subIsDirectory),
                       subIsDirectory.boolValue, entry != "vision" {
                        queue.append((full, depth + 1))
                    }
                }
            }
        }
        return false
    }

    /// Builds a stable local model ID from a source directory path and the model's family.
    /// Splash names every same-family assembly `local/<family>`, which collides when several
    /// variants (different quants, abliterated vs original) share one family. This derives a
    /// unique ID from the source's repo/variant while keeping a single-repo family on the
    /// clean `local/<family>` ID.
    ///
    /// Anchored sources (under "<root>/models/<owner>/<repo>[/variant]") keep the variant
    /// tail. Unanchored user paths locate the component carrying the family name — that is
    /// the repo — and treat everything after it as the variant tail, so paths like
    /// "/Users/me/Models/Qwen4-35B-A3B-abliterated/UD-IQ4_XS" stay readable instead of
    /// leaking leading path components into the ID.
    static func localID(source: String, family: String, fallback: String = "model") -> String {
        let baseFamily = family.isEmpty ? fallback : family
        // Anchor to the models root so the fixed prefix (e.g. ".omlx/models") never leaks
        // into the ID.
        let roots = ["/.omlx/models/", "/models/"]
        var anchored = false
        var relative = source
        for root in roots {
            if let range = source.range(of: root, options: .backwards) {
                relative = String(source[range.upperBound...])
                anchored = true
                break
            }
        }
        var components = relative
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty }
        // A source may name a weight file rather than its directory; use the parent
        // directory so the ID matches the directory-based assembly of the same model.
        if let last = components.last, last.hasSuffix(".gguf") {
            components.removeLast()
        }
        guard !components.isEmpty else { return "local/\(baseFamily)" }

        if anchored, components.count >= 3 {
            // Anchored "<owner>/<repo>/<variant…>": keep the disambiguating tail.
            let tail = components[2...].joined(separator: "-")
            return "local/\(baseFamily)-\(tail)"
        }

        // Owner/repo layout (anchored or a plain user path): find the last component
        // that carries the family name — that is the repo — and treat everything
        // after it as the variant tail.
        if let repoIndex = components.lastIndex(where: { $0 == baseFamily || $0.hasPrefix(baseFamily) }) {
            let tail = components[(repoIndex + 1)...].joined(separator: "-")
            if !tail.isEmpty {
                return "local/\(baseFamily)-\(tail)"
            }
            let repo = components[repoIndex]
            if repo == baseFamily { return "local/\(baseFamily)" }
            let suffix = String(repo.dropFirst(baseFamily.count)).replacingOccurrences(of: "-", with: "")
            return suffix.isEmpty ? "local/\(baseFamily)" : "local/\(baseFamily)-\(suffix)"
        }

        // No component mentions the family: keep the last path component so
        // different sources of one family stay distinct.
        return "local/\(baseFamily)-\(components.last!)"
    }

    /// Splash registers packages and 1.1 assemblies as owner/repository[:variant] links.
    /// `localModelId`/`localModelDir` label a prepared local model with the Model ID
    /// the user typed (see the alias block at the end).
    static func installedModels(in root: URL = directory,
                                localModelId: String = "",
                                localModelDir: String = "") -> [String] {
        var models: Set<String> = []
        resolvedDirectories = [:]
        resolvedDraftDirectories = [:]
        reasoningMetadata = [:]

        let files = FileManager.default
        // Include hidden dirs (.selections, .resolved)
        let allEntries = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []

        // 1. Scan .selections (hash symlinks → model.json → model IDs)
        for entry in allEntries {
            guard entry.lastPathComponent == ".selections" else { continue }
            let selections = (try? files.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil,
                                                             options: .skipsHiddenFiles)) ?? []
            for selection in selections {
                guard let resolvedURL = try? selection.resolvingSymlinksInPath() else { continue }
                let modelJSON = resolvedURL.appendingPathComponent("model.json")
                guard let data = try? String(contentsOf: modelJSON, encoding: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data.data(using: .utf8)!, options: []),
                      let dict = json as? [String: Any] else { continue }

                let modelValue = dict["model"] as? String ?? ""
                let family = dict["family"] as? String ?? ""

                if modelValue.hasPrefix("/") {
                    // Path-based model: derive a unique local ID from the source path
                    // (same-family variants must not collide), point --model-dir at the
                    // original source
                    let localID = localID(source: modelValue, family: family)
                    models.insert(localID)
                    resolvedDirectories[localID] = modelValue
                    if let reasoning = parseReasoning(dict) { reasoningMetadata[localID] = reasoning }
                    let draftPath = resolvedURL.appendingPathComponent("draft").path
                    if FileManager.default.fileExists(atPath: draftPath) {
                        resolvedDraftDirectories[localID] = draftPath
                    }
                } else if isValidModel(modelID: modelValue) {
                    // owner/repo format: use directly
                    models.insert(modelValue)
                    if let reasoning = parseReasoning(dict) { reasoningMetadata[modelValue] = reasoning }
                }
            }
        }

        // 2. Scan .resolved for unselected models
        for entry in allEntries {
            guard entry.lastPathComponent == ".resolved" else { continue }
            let resolved = (try? files.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil,
                                                           options: .skipsHiddenFiles)) ?? []
            for resolvedDir in resolved {
                let modelJSON = resolvedDir.appendingPathComponent("model.json")
                guard let data = try? String(contentsOf: modelJSON, encoding: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data.data(using: .utf8)!, options: []),
                      let dict = json as? [String: Any] else { continue }

                let modelValue = dict["model"] as? String ?? ""
                let family = dict["family"] as? String ?? ""

                // Only create local/<family> entries for path-based models.
                // Owner/repo models are already discovered via .selections or owner/repo dirs.
                guard modelValue.hasPrefix("/") else { continue }

                let localID = localID(source: modelValue, family: family, fallback: resolvedDir.lastPathComponent)
                if let reasoning = parseReasoning(dict) { reasoningMetadata[localID] = reasoning }

                // Skip if already discovered via .selections
                guard !models.contains(localID) else { continue }
                models.insert(localID)
                resolvedDirectories[localID] = modelValue
                let draftPath = resolvedDir.appendingPathComponent("draft").path
                if FileManager.default.fileExists(atPath: draftPath) {
                    resolvedDraftDirectories[localID] = draftPath
                }
            }
        }

        // 3. Scan traditional owner/repo directories
        for owner in allEntries {
            guard !owner.lastPathComponent.hasPrefix(".") else { continue }
            let repos = (try? files.contentsOfDirectory(at: owner, includingPropertiesForKeys: nil,
                                                       options: .skipsHiddenFiles)) ?? []
            for repo in repos {
                guard [ "manifest.json", "model.json" ].contains(where: {
                    files.fileExists(atPath: repo.appendingPathComponent($0).path)
                }) else { continue }
                let id = "\(owner.lastPathComponent)/\(repo.lastPathComponent)"
                if isValidModel(modelID: id) {
                    models.insert(id)
                    // Hub packages carry their own model.json (through the
                    // symlink) — parse the declared reasoning levels so the
                    // dropdown matches the model instead of the generic list.
                    let modelJSON = repo.appendingPathComponent("model.json")
                    if let data = try? String(contentsOf: modelJSON, encoding: .utf8),
                       let json = try? JSONSerialization.jsonObject(with: data.data(using: .utf8)!, options: []),
                       let dict = json as? [String: Any],
                       let reasoning = parseReasoning(dict) {
                        reasoningMetadata[id] = reasoning
                    }
                }
            }
        }

        // The Model ID typed in Local Model Preparation labels the model in
        // the launcher. Splash's registry only knows the family the engine
        // detected (model.json "family" — from the engine's hardcoded FAMILIES
        // list), so rename the entry whose source directory is the configured
        // local model directory to the typed ID. The engine keeps its family
        // identity underneath; only the launcher's label changes.
        let typedId = localModelId.trimmingCharacters(in: .whitespaces)
        // "local/default" is the preparer's old placeholder, not a name the
        // user chose — configs saved by older builds still carry it, and
        // renaming their model to it would be a regression, not a feature.
        if !typedId.isEmpty, typedId != "local/default", typedId.hasPrefix("local/"),
           !localModelDir.isEmpty,
           let familyId = resolvedDirectories.first(where: { $0.value == localModelDir })?.key,
           familyId != typedId {
            resolvedDirectories[typedId] = resolvedDirectories[familyId]
            if let draft = resolvedDraftDirectories[familyId] {
                resolvedDraftDirectories[typedId] = draft
            }
            if let reasoning = reasoningMetadata[familyId] {
                reasoningMetadata[typedId] = reasoning
            }
            models.remove(familyId)
            models.insert(typedId)
        }

        return models.sorted()
    }

    /// Reads the optional "reasoning" field of a parsed model.json, keeping only effort
    /// levels the server understands. Returns nil when the field is absent.
    private static func parseReasoning(_ dict: [String: Any]) -> Reasoning? {
        guard let reasoning = dict["reasoning"] as? [String: Any] else { return nil }
        let known: Set<String> = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]
        let efforts = ((reasoning["efforts"] as? [String]) ?? [])
            .map { $0.lowercased() }
            .filter { known.contains($0) }
        let defaultEffort = (reasoning["default"] as? String)?.lowercased() ?? ""
        return Reasoning(thinks: reasoning["thinks"] as? Bool ?? true,
                         efforts: efforts,
                         defaultEffort: known.contains(defaultEffort) ? defaultEffort : "")
    }

    private static func isValidModel(modelID: String) -> Bool {
        var configuration = SplashConfiguration()
        configuration.model = modelID
        return configuration.validationError == nil
    }
}
