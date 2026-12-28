import AppKit

/// Thread-safe accumulator for concurrentPerform results.
final class Collector<T>: @unchecked Sendable {
    private var items: [T] = []
    private let lock = NSLock()
    func add(_ x: T) { lock.lock(); items.append(x); lock.unlock() }
    var all: [T] { lock.lock(); defer { lock.unlock() }; return items }
}

/// Runs blocking I/O on GCD so it never starves Swift's cooperative thread pool.
func offPool<T>(_ work: @escaping () -> T) async -> T {
    await withCheckedContinuation { c in
        DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: work()) }
    }
}

enum Scanner {
    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// Entries inside cache folders that are live system state (iCloud sync, in-flight downloads).
    static let neverTouch: Set<String> = [
        ".DS_Store", ".localized", "com.apple.bird", "CloudKit", "com.apple.nsurlsessiond",
        "com.apple.iCloudNotificationAgent", "com.apple.icloudwebd", "com.apple.akd",
        "com.apple.containermanagerd", "FamilyCircle",
    ]

    /// A Cargo build dir: named `target`, tagged by Cargo with CACHEDIR.TAG, next to a Cargo.toml.
    static func isRustTarget(_ url: URL) -> Bool {
        let fm = FileManager.default
        return url.lastPathComponent == "target"
            && fm.fileExists(atPath: url.appendingPathComponent("CACHEDIR.TAG").path)
            && fm.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent("Cargo.toml").path)
    }

    /// Per-user temp folder and /tmp, symlinks resolved.
    static let tempDirs: [String] = [FileManager.default.temporaryDirectory.path, "/tmp"].compactMap {
        guard let r = realpath($0, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }

    /// A throw-away browser profile or artifact folder left in a temp dir by an automated test:
    /// ours, idle for a day, and not locked by a running browser.
    static func isStaleBrowserTemp(_ url: URL) -> Bool {
        let path = url.path, name = url.lastPathComponent
        guard tempDirs.contains(url.deletingLastPathComponent().path) else { return false }
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_uid == getuid() else { return false }
        let known = ["playwright", "puppeteer", "com.google.Chrome.", "org.chromium."].contains { name.hasPrefix($0) }
        guard known || access(path + "/Local State", F_OK) == 0 else { return false }

        // Chrome's lock is a symlink "host-pid"
        if let lock = try? FileManager.default.destinationOfSymbolicLink(atPath: path + "/SingletonLock"),
           let pid = lock.split(separator: "-").last.flatMap({ pid_t($0) }), kill(pid, 0) == 0 || errno == EPERM { return false }

        var newest = st.st_mtimespec.tv_sec
        for sub in ["Default", "Local State", "Default/Preferences", "Default/History"] where lstat(path + "/" + sub, &st) == 0 {
            newest = max(newest, st.st_mtimespec.tv_sec)
        }
        return time(nil) - newest > 86_400
    }

    static func spotlightLargeFiles(_ min: Int64) -> [URL] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["-onlyin", home.path, "kMDItemFSSize > \(min)"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .map { URL(fileURLWithPath: String($0)) }
            .filter { u in
                let path = u.path
                // Skip app internals, Library (owned by apps) and Trash (own category)
                guard !path.contains(".app/"), !path.contains("/Library/"), !path.contains("/.Trash/") else { return false }
                return (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }
            .prefix(200).map { $0 }
    }

    private static let friendly: [String: String] = [
        ".npm/_cacache": "npm", ".gradle/caches": "Gradle", ".pub-cache/hosted": "Flutter pub", ".pub-cache/git": "Flutter pub (git)",
        "Library/pnpm/store": "pnpm", ".bun/install/cache": "Bun", ".cocoapods/repos": "CocoaPods",
        "Library/Caches/Homebrew": "Homebrew",
        "Library/Containers/com.apple.mail/Data/Library/Mail Downloads": "Mail Downloads",
    ]

    /// Human-friendly name: app name for bundle-id folders, device name for backups, etc.
    static func label(for url: URL) -> String? {
        let rel = url.path.replacingOccurrences(of: home.path + "/", with: "")
        if let f = friendly[rel] { return f }
        let name = url.lastPathComponent
        if url.path.contains("MobileSync/Backup"),
           let d = NSDictionary(contentsOf: url.appendingPathComponent("Info.plist")),
           let n = d["Device Name"] as? String { return n }
        if name.split(separator: ".").count >= 3, !name.contains(" "),
           let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) {
            return app.deletingPathExtension().lastPathComponent
        }
        if isRustTarget(url) { return url.deletingLastPathComponent().lastPathComponent }
        if url.path.contains("/DerivedData/"), let r = name.range(of: "-", options: .backwards) {
            return String(name[..<r.lowerBound])
        }
        return nil
    }
}

enum Cleaner {
    /// Explorer deletes: only inside ~ (not standard top-level folders) or apps in /Applications.
    static func canTrash(_ url: URL) -> Bool {
        let home = Scanner.home.standardizedFileURL.path
        let p = url.standardizedFileURL.path
        if url.pathExtension == "app", url.deletingLastPathComponent().path == "/Applications" { return true }
        guard p.hasPrefix(home + "/") else { return false }
        // A verified Cargo build dir is regenerable wherever it lives (even under ~/.config)
        if Scanner.isRustTarget(url) { return true }
        let rel = String(p.dropFirst(home.count + 1))
        let comps = rel.split(separator: "/")
        let protected = ["Library", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Applications",
                         // keys, credentials, shell & tool config
                         ".Trash", ".ssh", ".gnupg", ".aws", ".azure", ".kube", ".docker", ".config", ".local", ".gitconfig",
                         ".zshrc", ".zprofile", ".zshenv", ".bashrc", ".bash_profile", ".profile", ".netrc", ".npmrc"]
        if let top = comps.first, protected.contains(String(top)), comps.count == 1 || top.hasPrefix(".") { return false }
        if comps.count <= 2 && comps.first == "Library" { return false }
        return true
    }
}
