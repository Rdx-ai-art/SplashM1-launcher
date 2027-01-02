import Foundation

struct SplashConfiguration: Codable, Equatable {
    var model: String = "incoai/Qwen3.8-27B-Splash"
    var host: String = "127.0.0.1"
    var port: Int = 8000
    var servedModelNames: [String] = []
    var defaultReasoningEffort: String = ""
    var kvFormat: String = "int8"
    var maxMemory: String = ""
    var maxContext: String = ""
    var allowedHosts: [String] = []
    var maxRequestSize: String = ""
    var maxImagePixels: String = ""
    // Engine 1.9.x additions — Optional so JSON saved by older builds (which
    // lack these keys) still decodes; nil means "Splash default".
    var loraAdapter: String? = nil
    var loraDirectory: String? = nil
    var maxConcurrentRequests: String? = nil
    var queueSize: String? = nil
    var gpuShare: String? = nil
    var decodeGap: String? = nil
    var offline: Bool? = nil
    var noWebUI: Bool = false
    var customFlags: [String] = []
    var selectedEngineVersion: String? = nil
    /// Check GitHub for newer engine releases on every app launch. nil = default (on).
    /// Must stay optional: a non-optional field with a default breaks decoding of
    /// settings saved by older builds (keyNotFound → full settings reset).
    var autoCheckEngineUpdates: Bool? = nil

    /// Effective auto-check setting; treats nil (old saved settings) as enabled.
    var engineUpdatesAutoCheckEnabled: Bool { autoCheckEngineUpdates ?? true }

    // Server performance flags
    var idleRelease: String = ""
    var maxCacheDisk: String = ""
    var persistentCache: Bool = false
    var thinkingTokenBudget: String = ""
    var requestTimeout: String = ""

    // Default sampling parameters (Splash 1.7.8+ --sampling-default, repeatable).
    // Must stay optional: a new non-optional field breaks decoding of settings
    // saved by older builds (keyNotFound → full settings reset).
    var samplingTemperature: String? = nil
    var samplingTopP: String? = nil
    var samplingTopK: String? = nil
    var samplingPresencePenalty: String? = nil
    var samplingFrequencyPenalty: String? = nil
    var samplingRepetitionPenalty: String? = nil
    var samplingMinP: String? = nil
    // Named sampling combinations, selectable from the Default sampling
    // preset picker. Optional like the fields above: a new non-optional
    // field breaks decoding of settings saved by older builds.
    var samplingPresets: [SamplingPreset]? = nil
    // Explicitly selected preset tag ("none", "" = Custom, or a preset name).
    // Optional like the fields above: a new non-optional field breaks decoding
    // of settings saved by older builds.
    var samplingPresetSelection: String? = nil

    // Local model settings (Splash 1.5.0+)
    var localModelId: String = ""
    var localModelDir: String = ""
    var localDraftModel: String = ""
    var localMmproj: String = ""

    // Based on the tokenizer templates bundled with these two Splash packages.
    // Qwen3.6 ignores effort intensity; Splash maps any non-none effort to thinking on.
    // Models whose model.json declares a "reasoning" field use those real levels instead.
    var reasoningEfforts: [String] {
        if let reasoning = SplashModelDiscovery.reasoningMetadata[model] {
            var efforts = reasoning.efforts
            if reasoning.thinks && !efforts.contains("none") { efforts.insert("none", at: 0) }
            return efforts
        }
        switch model {
        case "incoai/Qwen3.8-27B-Splash": return ["none", "low", "medium", "xhigh"]
        case "incoai/Qwen3.6-35B-A3B-Splash": return ["none", "high"]
        default: return ["none", "minimal", "low", "medium", "high", "xhigh", "max"]
        }
    }

    var reasoningGuide: String? {
        if let reasoning = SplashModelDiscovery.reasoningMetadata[model] {
            let names = reasoningEfforts.map { $0 == "none" ? "thinking off" : Self.reasoningDisplayName($0) }
            guard !names.isEmpty else { return nil }
            let choices = names.count <= 1 ? names.joined()
                : names.count == 2 ? "\(names[0]) or \(names[1])"
                : names.dropLast().joined(separator: ", ") + ", or \(names.last!)"
            var guide = "Choose \(choices)."
            if !reasoning.defaultEffort.isEmpty {
                guide = "Model default: \(Self.reasoningDisplayName(reasoning.defaultEffort)). " + guide
            }
            return guide
        }
        switch model {
        case "incoai/Qwen3.8-27B-Splash":
            return "Model default: Extra high. Choose thinking off, Low, Medium, or Extra high."
        case "incoai/Qwen3.6-35B-A3B-Splash":
            return "Model default: Thinking on. This model supports on/off, with no separate effort levels."
        default: return nil
        }
    }

    static func reasoningDisplayName(_ effort: String) -> String {
        if effort == "none" { return "Thinking off" }
        if effort == "xhigh" { return "Extra high" }
        return effort.capitalized
    }

    func reasoningLabel(_ effort: String) -> String {
        if reasoningGuide != nil && effort == "none" { return "Thinking off" }
        if model == "incoai/Qwen3.6-35B-A3B-Splash" && effort == "high" { return "Thinking on" }
        if effort == "xhigh" { return "Extra high" }
        return effort.capitalized
    }

    /// Generic effort names clients sometimes save; Splash's Qwen templates map these
    /// onto real levels, so keep the user's intent instead of dropping it. Only applied
    /// to models whose model.json declares real reasoning levels.
    private static let reasoningEffortAliases: [String: String] = [
        "minimal": "low", "medium": "high", "max": "xhigh",
    ]

    mutating func normalizeReasoningEffort() {
        guard !defaultReasoningEffort.isEmpty, !reasoningEfforts.contains(defaultReasoningEffort) else { return }
        if SplashModelDiscovery.reasoningMetadata[model] != nil,
           let alias = Self.reasoningEffortAliases[defaultReasoningEffort],
           reasoningEfforts.contains(alias) {
            defaultReasoningEffort = alias
            return
        }
        defaultReasoningEffort = ""
    }

    /// (engine parameter name, trimmed value) pairs for --sampling-default,
    /// skipping blank fields; order follows the engine's parameter list.
    var samplingDefaults: [(name: String, value: String)] {
        let candidates: [(name: String, value: String?)] = [
            (name: "temperature", value: samplingTemperature),
            (name: "top_p", value: samplingTopP),
            (name: "top_k", value: samplingTopK),
            (name: "presence_penalty", value: samplingPresencePenalty),
            (name: "frequency_penalty", value: samplingFrequencyPenalty),
            (name: "repetition_penalty", value: samplingRepetitionPenalty),
            (name: "min_p", value: samplingMinP),
        ]
        var result: [(name: String, value: String)] = []
        for candidate in candidates {
            guard let value = candidate.value else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                result.append((name: candidate.name, value: trimmed))
            }
        }
        return result
    }

    /// A named snapshot of the sampling fields, selectable from the
    /// Default sampling preset picker. `values` holds only non-blank
    /// parameters (engine parameter name → value).
    struct SamplingPreset: Codable, Equatable {
        var name: String
        var values: [String: String]
    }

    /// Current sampling values as engine-name → trimmed-value pairs, blanks skipped.
    var currentSamplingValues: [String: String] {
        var values: [String: String] = [:]
        for pair in samplingDefaults {
            values[pair.name] = pair.value
        }
        return values
    }

    /// Applies a preset's values to the sampling fields; parameters absent
    /// from the preset are cleared so the combination applies exactly.
    mutating func applySamplingPreset(_ preset: SamplingPreset) {
        samplingTemperature = preset.values["temperature"]
        samplingTopP = preset.values["top_p"]
        samplingTopK = preset.values["top_k"]
        samplingPresencePenalty = preset.values["presence_penalty"]
        samplingFrequencyPenalty = preset.values["frequency_penalty"]
        samplingRepetitionPenalty = preset.values["repetition_penalty"]
        samplingMinP = preset.values["min_p"]
    }

    /// Clears every sampling field so the model family's published defaults apply.
    mutating func clearSampling() {
        samplingTemperature = nil
        samplingTopP = nil
        samplingTopK = nil
        samplingPresencePenalty = nil
        samplingFrequencyPenalty = nil
        samplingRepetitionPenalty = nil
        samplingMinP = nil
    }

    var validationError: String? {
        let modelPattern = #"^[A-Za-z0-9_](?:[A-Za-z0-9._-]*[A-Za-z0-9_])?/[A-Za-z0-9_](?:[A-Za-z0-9._-]{0,94}[A-Za-z0-9_])?$"#
        let pathPattern = #"/[A-Za-z0-9._/-]+"#
        // Match owner/repo[:variant], local paths (e.g. from Splash .resolved), or hash-based IDs
        let parts = model.split(separator: ":", omittingEmptySubsequences: false)
        let repository = String(parts[0])
        let isPath = repository.hasPrefix("/")
        let isLocalHash = repository.hasPrefix("local/")
        if !isPath && !isLocalHash && repository.range(of: modelPattern, options: .regularExpression) == nil {
            return "Model must be a valid owner/repo ID, local path, or Splash-registered model."
        }
        if isPath && repository.range(of: pathPattern, options: .regularExpression) == nil {
            return "Model path must start with / and contain valid characters."
        }
        if !isPath && (repository.contains("--") || repository.contains("..") || repository.hasSuffix(".git")) {
            return "Model must be a full Hugging Face owner/repo ID."
        }
        if parts.count > 1 {
            let variant = String(parts[1])
            let pattern = #"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"#
            if parts.count != 2 || variant.range(of: pattern, options: .regularExpression) == nil || variant.contains("..") || variant.contains(where: { $0.isWhitespace }) {
                return "Model variant must be a short name such as UD-Q4_K_M (owner/repo:VARIANT)."
            }
        }
        if model.contains(where: { $0.isWhitespace }) { return "Model ID cannot contain whitespace." }
        if host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a host." }
        if !(1...65535).contains(port) { return "Port must be between 1 and 65535." }
        if !["int8", "bf16", "nvfp4"].contains(kvFormat) { return "KV format must be int8, bf16 or nvfp4." }
        if !defaultReasoningEffort.isEmpty && !reasoningEfforts.contains(defaultReasoningEffort) {
            return "Choose a supported reasoning effort."
        }
        if !maxImagePixels.isEmpty {
            guard let pixels = Int(maxImagePixels), (65_536...4_194_304).contains(pixels) else {
                return "Maximum image pixels must be between 65,536 and 4,194,304."
            }
        }
        if !maxContext.isEmpty {
            let value = maxContext.uppercased()
            let number: Int?
            if value.hasSuffix("K"), let thousands = Int(value.dropLast()) {
                let (product, overflow) = thousands.multipliedReportingOverflow(by: 1024)
                number = overflow ? nil : product
            } else {
                number = Int(value)
            }
            if value != "AUTO" && (number == nil || !(1...1_048_576).contains(number!)) {
                return "Maximum context must be 1–1048576 or a value such as 128K."
            }
        }
        for (name, value) in [("Maximum memory", maxMemory), ("Maximum request size", maxRequestSize)] where !value.isEmpty {
            let pattern = #"^[1-9][0-9]*(K|M|G|KB|MB|GB|KIB|MIB|GIB)?$"#
            if value.uppercased().range(of: pattern, options: .regularExpression) == nil && !(name == "Maximum memory" && value.uppercased() == "AUTO") {
                return "\(name) must be a positive size such as 28GB."
            }
        }
        if servedModelNames.contains(where: { name in
            name.isEmpty || name.contains(where: { $0.isWhitespace || "\\%?#".contains($0) }) ||
            name.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
        }) {
            return "Model aliases must be names without whitespace or URL delimiters."
        }
        if allowedHosts.contains(where: { $0.isEmpty || $0.rangeOfCharacter(from: .whitespacesAndNewlines) != nil }) {
            return "Allowed hosts cannot be empty or contain whitespace."
        }
        let samplingChecks: [(name: String, value: String?, integer: Bool)] = [
            (name: "Temperature", value: samplingTemperature, integer: false),
            (name: "Top p", value: samplingTopP, integer: false),
            (name: "Top k", value: samplingTopK, integer: true),
            (name: "Presence penalty", value: samplingPresencePenalty, integer: false),
            (name: "Frequency penalty", value: samplingFrequencyPenalty, integer: false),
            (name: "Repetition penalty", value: samplingRepetitionPenalty, integer: false),
            (name: "min p", value: samplingMinP, integer: false),
        ]
        for check in samplingChecks {
            guard let value = check.value else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parses = check.integer ? Int(trimmed) != nil : Double(trimmed) != nil
            if !parses {
                return check.integer
                    ? "\(check.name) must be a whole number such as 40."
                    : "\(check.name) must be a number such as 0.7."
            }
        }
        return nil
    }
}

final class SplashSettingsStore {
    private let defaults: UserDefaults
    private let configurationKey = "SplashLauncher.configuration"
    private let executablePathKey = "SplashLauncher.executablePath"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func loadConfiguration() -> SplashConfiguration {
        guard let data = defaults.data(forKey: configurationKey),
              let configuration = try? JSONDecoder().decode(SplashConfiguration.self, from: data)
        else { return SplashConfiguration() }
        return configuration
    }

    func saveConfiguration(_ configuration: SplashConfiguration) {
        guard let data = try? JSONEncoder().encode(configuration) else { return }
        defaults.set(data, forKey: configurationKey)
    }

    func loadExecutablePath() -> String? { defaults.string(forKey: executablePathKey) }
    func saveExecutablePath(_ path: String) { defaults.set(path, forKey: executablePathKey) }
}
