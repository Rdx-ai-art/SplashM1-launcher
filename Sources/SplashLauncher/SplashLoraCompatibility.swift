import Foundation

/// Pre-flight compatibility check for PEFT LoRA adapters.
///
/// Splash's engine refuses adapters that target routed MoE experts
/// (`mlp.experts.*`) — it applies LoRA to attention, dense MLP, shared
/// expert, linear_attn and lm_head projections only. An adapter targeting
/// routed experts dies at load with a wall of engine errors; this check
/// spots the explicit-target case early so the UI can warn instead.
///
/// Deliberately conservative: only exact module/parameter names are judged.
/// Regex `target_modules` (PEFT allows them) are skipped — they can't be
/// evaluated safely, and well-written ones exclude experts anyway (e.g. a
/// `(?!.*\.experts\.\d)` lookahead).
enum SplashLoraCompatibility {
    /// Explicit target entries in `adapterDirectory`'s adapter_config.json
    /// that name routed MoE experts. Nil when the config is missing or
    /// unreadable; empty when every explicit target is expert-free.
    static func routedExpertTargets(in adapterDirectory: String) -> [String]? {
        let configURL = URL(fileURLWithPath: adapterDirectory)
            .appendingPathComponent("adapter_config.json")
        guard let data = try? Data(contentsOf: configURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        var hits: [String] = []
        for key in ("target_modules", "target_parameters") {
            guard let raw = json[key] else { continue }
            for entry in expanded(raw) where !looksLikeRegex(entry) && entry.contains(".experts.") {
                hits.append(entry)
            }
        }
        return hits
    }

    /// PEFT target fields arrive as a string, a comma-separated string, or a
    /// list; normalise to individual entries. A regex string stays one entry
    /// (splitting on commas would shred `{1,}` quantifiers).
    private static func expanded(_ raw: Any) -> [String] {
        if let list = raw as? [String] { return list }
        if let string = raw as? String {
            if looksLikeRegex(string) { return [string] }
            return string.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        return []
    }

    /// True for regex patterns; module names contain only letters, digits,
    /// dots, underscores and hyphens, so any of these metacharacters means
    /// the entry is a pattern, not an exact name.
    private static func looksLikeRegex(_ entry: String) -> Bool {
        entry.range(of: #"[()\[\]{}?*+\\^$|]"#, options: .regularExpression) != nil
    }
}