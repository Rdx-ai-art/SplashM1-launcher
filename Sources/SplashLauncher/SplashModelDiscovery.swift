import Foundation

struct SplashModelDiscovery {
    /// Reasoning capabilities declared by a model's model.json (Splash 1.5+ assemblies).
    struct Reasoning: Equatable {
        let thinks: Bool
        let efforts: [String]
        let defaultEffort: String
    }

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Splash/models", isDirectory: true)
    }

    /// Maps local model IDs (local/<family>) to their original source directory path.
    /// Used by SplashServeArguments to pass --model-dir for assembled local models.
    static var resolvedDirectories: [String: String] = [:]

    /// Maps local model IDs to their draft model directory path.
    /// Used by SplashServeArguments to pass --draft-model.
    static var resolvedDraftDirectories: [String: String] = [:]

    /// Builds a stable local model ID from a source directory path and the model's family.
    /// Splash names every same-family assembly `local/<family>`, which collides when several
    /// variants (different quants, abliterated vs original) share one family. This derives a
    /// unique ID from the source's owner/repo/variant while keeping a single-repo family on the
    /// clean `local/<family>` ID.
    static func localID(source: String, family: String, fallback: String = "model") -> String {
        let baseFamily = family.isEmpty ? fallback : family
        // Anchor to the models root so the fixed prefix (e.g. ".omlx/models") never leaks into
        // the ID. Splash stores sources under "<root>/models/<owner>/<repo>[/variant]".
        let roots = ["/.omlx/models/", "/models/"]
        var relative = source
        for root in roots {
            if let range = source.range(of: root, options: .backwards) {
                relative = String(source[range.upperBound...])
                break
            }
        }
        var components = relative
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty }
        // A source may name a weight file rather than its directory; use the parent directory so
        // the ID matches the directory-based assembly of the same model.
        if let last = components.last, last.hasSuffix(".gguf") {
            components.removeLast()
        }
        // With a known owner/repo prefix ("<owner>/<repo>[/variant]"), drop owner and repo and
        // keep only the disambiguating tail (quant, "-abliterated", etc.).
        if components.count >= 3 {
            let tail = components[2...].joined(separator: "-")
            return "local/\(baseFamily)-\(tail)"
        }
        // owner/<repo> only, or an unanchored path: if the repo (last component) carries the
        // family name, trim it so a single-repo family stays local/<family>; otherwise append the
        // repo so different repos of one family stay distinct.
        let repo = components.last ?? baseFamily
        if repo == baseFamily {
            return "local/\(baseFamily)"
        }
        if repo.hasPrefix(baseFamily) {
            let suffix = String(repo.dropFirst(baseFamily.count)).replacingOccurrences(of: "-", with: "")
            return suffix.isEmpty ? "local/\(baseFamily)" : "local/\(baseFamily)-\(suffix)"
        }
        return "local/\(baseFamily)-\(repo)"
    }

    /// Maps model IDs to the reasoning efforts their model.json declares. Models without
    /// a "reasoning" field fall back to SplashConfiguration's built-in guesses.
    static var reasoningMetadata: [String: Reasoning] = [:]

    /// Splash registers packages and 1.1 assemblies as owner/repository[:variant] links.
    static func installedModels(in root: URL = directory) -> [String] {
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
                    // Path-based model: use local/<family> format, point --model-dir to original source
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
                }
            }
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
