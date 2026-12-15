import Foundation

public enum BinaryLocator {
    private enum CacheEntry {
        case found(String)
        case notFound
    }

    private static let lock = NSLock()
    private static var cachedResults: [String: CacheEntry] = [:]

    public static func locateAdb(customPath: String = "") -> String? {
        locateFast(name: "adb", customPath: customPath, extraCandidates: androidSDKPlatformToolsCandidates(binary: "adb"))
    }

    public static func locateScrcpy(customPath: String = "") -> String? {
        locateFast(name: "scrcpy", customPath: customPath, extraCandidates: [])
    }

    public static func locateAdbAsync(customPath: String = "") async -> String? {
        await locateAsync(
            name: "adb",
            customPath: customPath,
            extraCandidates: androidSDKPlatformToolsCandidates(binary: "adb")
        )
    }

    public static func locateScrcpyAsync(customPath: String = "") async -> String? {
        await locateAsync(
            name: "scrcpy",
            customPath: customPath,
            extraCandidates: []
        )
    }

    public static func invalidateCache() {
        lock.withLock {
            cachedResults.removeAll()
        }
    }

    public static func environmentWithBinaryPaths(adbPath: String?, scrcpyPath: String?) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        var extraDirs: [String] = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            NSHomeDirectory() + "/Library/Android/sdk/platform-tools"
        ]
        if let adbPath, !adbPath.isEmpty {
            env["ADB"] = adbPath
            extraDirs.insert((adbPath as NSString).deletingLastPathComponent, at: 0)
        }
        if let scrcpyPath, !scrcpyPath.isEmpty {
            extraDirs.insert((scrcpyPath as NSString).deletingLastPathComponent, at: 0)
        }
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let merged = (extraDirs + existingPath.split(separator: ":").map(String.init))
        var seen = Set<String>()
        let unique = merged.filter { seen.insert($0).inserted }
        env["PATH"] = unique.joined(separator: ":")
        return env
    }

    // MARK: - 内部探测逻辑

    private static func locateFast(name: String, customPath: String, extraCandidates: [String]) -> String? {
        if let custom = resolveCustomPath(customPath) {
            return custom
        }

        if let cached = readCache(for: name) {
            switch cached {
            case .found(let path):
                return path
            case .notFound:
                return nil
            }
        }

        if let found = findInStandardCandidates(name: name, extraCandidates: extraCandidates) {
            writeCache(.found(found), for: name)
            return found
        }

        // WHY: 同步调用绝不在主线程启动 `/bin/zsh -lc`；未命中时返回 nil，交由异步方法执行 login shell 探测。
        return nil
    }

    private static func locateAsync(name: String, customPath: String, extraCandidates: [String]) async -> String? {
        if let custom = resolveCustomPath(customPath) {
            return custom
        }

        if let cached = readCache(for: name) {
            switch cached {
            case .found(let path):
                return path
            case .notFound:
                return nil
            }
        }

        if let found = findInStandardCandidates(name: name, extraCandidates: extraCandidates) {
            writeCache(.found(found), for: name)
            return found
        }

        // WHY: 从 Finder / LaunchAgent 启动的 GUI 应用不会继承用户的 ~/.zshrc PATH，
        // 仅当常规路径全未命中时才通过带超时的异步 login shell 兜底探测一次，并缓存未命中结果避免重复卡顿。
        if let shellFound = await probeViaLoginShell(name: name), isExecutable(at: shellFound) {
            writeCache(.found(shellFound), for: name)
            return shellFound
        }

        writeCache(.notFound, for: name)
        return nil
    }

    private static func resolveCustomPath(_ customPath: String) -> String? {
        let trimmedCustom = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCustom.isEmpty else { return nil }
        let expanded = (trimmedCustom as NSString).expandingTildeInPath
        return isExecutable(at: expanded) ? expanded : nil
    }

    private static func readCache(for name: String) -> CacheEntry? {
        let entry: CacheEntry? = lock.withLock {
            cachedResults[name]
        }
        guard let entry else { return nil }
        if case .found(let path) = entry, !isExecutable(at: path) {
            _ = lock.withLock {
                cachedResults.removeValue(forKey: name)
            }
            return nil
        }
        return entry
    }

    private static func writeCache(_ entry: CacheEntry, for name: String) {
        lock.withLock {
            cachedResults[name] = entry
        }
    }

    private static func findInStandardCandidates(name: String, extraCandidates: [String]) -> String? {
        var candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ]
        candidates.append(contentsOf: extraCandidates)

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                candidates.append("\(dir)/\(name)")
            }
        }

        return candidates.first { isExecutable(at: $0) }
    }

    private static func androidSDKPlatformToolsCandidates(binary: String) -> [String] {
        var dirs: [String] = []
        let env = ProcessInfo.processInfo.environment
        if let home = env["ANDROID_HOME"], !home.isEmpty {
            dirs.append("\(home)/platform-tools/\(binary)")
        }
        if let root = env["ANDROID_SDK_ROOT"], !root.isEmpty {
            dirs.append("\(root)/platform-tools/\(binary)")
        }
        dirs.append(NSHomeDirectory() + "/Library/Android/sdk/platform-tools/\(binary)")
        return dirs
    }

    private static func isExecutable(at path: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: path)
    }

    private static func probeViaLoginShell(name: String) async -> String? {
        let result = try? await ProcessRunner.run(
            executablePath: "/bin/zsh",
            arguments: ["-lc", "command -v \(name) 2>/dev/null"],
            timeout: 3
        )
        guard let result, result.isSuccess else { return nil }
        let output = result.stdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .last { !$0.isEmpty }
        return output
    }

    #if DEBUG
    internal static func setCachedNotFoundForTesting(name: String) {
        writeCache(.notFound, for: name)
    }

    internal static func hasCachedEntryForTesting(name: String) -> Bool {
        lock.withLock { cachedResults[name] != nil }
    }
    #endif
}
