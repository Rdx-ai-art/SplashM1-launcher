import Foundation

/// A discovered Splash engine version.
struct SplashEngineVersion: Identifiable, Equatable {
    /// The version directory name (e.g. "1.6.1-m1.1").
    let name: String
    /// The absolute path to the version directory.
    let path: String
    /// The Python binary path for this version.
    let pythonPath: String
    /// The launcher script path for this version.
    let launcherPath: String

    var id: String { name }

    /// Display label for the UI.
    var label: String {
        name
    }

    /// Whether the required files exist for this version.
    var isValid: Bool {
        FileManager.default.fileExists(atPath: pythonPath) &&
        FileManager.default.fileExists(atPath: launcherPath)
    }
}

/// Discovers installed Splash engine versions from the application support directory.
struct SplashVersionDiscovery {
    /// The base directory where Splash-M1 versions are installed.
    static var baseDirectory: String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Application Support/Splash-M1").path
    }

    /// Resolves the `current` symlink target (e.g. "1.6.1-m1.1").
    static func currentVersionName() -> String? {
        let currentPath = baseDirectory + "/current"
        guard let resolved = try? FileManager.default.destinationOfSymbolicLink(atPath: currentPath) else {
            return nil
        }
        return resolved
    }

    /// Lists all installed engine versions, sorted by name (newest last).
    static func installedVersions() -> [SplashEngineVersion] {
        let fm = FileManager.default
        let base = baseDirectory
        guard let entries = try? fm.contentsOfDirectory(atPath: base) else {
            return []
        }

        var versions: [SplashEngineVersion] = []
        for entry in entries {
            // Skip hidden files, the symlink, and non-version entries
            guard !entry.hasPrefix("."), entry != "current" else { continue }

            let dirPath = base + "/" + entry
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dirPath, isDirectory: &isDir), isDir.boolValue else { continue }

            let pythonPath = dirPath + "/python/bin/python3"
            let launcherPath = dirPath + "/install/launcher.py"

            let version = SplashEngineVersion(
                name: entry,
                path: dirPath,
                pythonPath: pythonPath,
                launcherPath: launcherPath
            )
            if version.isValid {
                versions.append(version)
            }
        }

        // Sort by name (semantic version sort — simple string sort works for these)
        return versions.sorted { $0.name < $1.name }
    }

    /// The full command to launch a specific version.
    static func launchCommand(for version: SplashEngineVersion, arguments: [String]) -> (executable: String, args: [String]) {
        let args = ["-u", version.launcherPath] + arguments
        return (executable: version.pythonPath, args: args)
    }

    /// Removes an installed engine version from disk.
    ///
    /// Safety net: refuses to delete whatever the `current` symlink points at, so
    /// a mistaken delete can never break the "Latest (current)" fallback. The UI
    /// is responsible for also protecting the selected/running version.
    static func deleteVersion(_ version: SplashEngineVersion) throws {
        if currentVersionName() == version.name {
            throw NSError(
                domain: "SplashVersionDiscovery",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Version \(version.name) is the current engine and cannot be deleted."]
            )
        }
        try FileManager.default.removeItem(atPath: version.path)
    }

    /// Total on-disk size of a version directory in bytes (0 if unreadable).
    /// Walks every file, so it can take a moment for large engines — call it off
    /// the main thread.
    static func versionSize(_ version: SplashEngineVersion) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(atPath: version.path) else { return 0 }
        var total: Int64 = 0
        for case let relative as String in enumerator {
            if let attrs = try? fm.attributesOfItem(atPath: version.path + "/" + relative),
               let size = attrs[.size] as? Int64 {
                total += size
            }
        }
        return total
    }
}
