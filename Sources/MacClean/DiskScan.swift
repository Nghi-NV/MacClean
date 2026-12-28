import SwiftUI
import CScan

/// A usual suspect: folders that tend to eat the disk. Scanned first and reported as one line.
/// Groups never overlap: every byte belongs to its innermost group.
struct HeavyGroup: Identifiable {
    let id: UInt8
    let title: String
    let subtitle: String
    let icon: String
    let colors: [Color]
    var home: [String] = []              // relative to ~
    var system: [String] = []            // absolute
    var names: [(glob: String, marker: String?)] = []   // matched anywhere outside other groups
    var tempNames: [String] = []         // globs matched inside the temp group
    var priority: UInt8 = 0              // 0 first, 1 later, 2 only on demand

    static let temp: UInt8 = 1

    static let all: [HeavyGroup] = [
        .init(id: temp, title: "Tệp tạm", subtitle: "/tmp, /var/folders", icon: "clock.arrow.circlepath", colors: [.red, .orange],
              system: ["/private/tmp", "/private/var/folders", "/private/var/tmp"]),
        .init(id: 2, title: "Dữ liệu test trình duyệt", subtitle: "Playwright, Puppeteer, Chrome", icon: "globe", colors: [.cyan, .blue],
              home: [".agent-browser", ".cache/puppeteer", ".cache/ms-playwright", ".cache/selenium", ".cache/camoufox",
                     "Library/Caches/ms-playwright", "Library/Caches/ms-playwright-go", "Library/Caches/org.webkit.Playwright",
                     "Library/Caches/Cypress", "Library/Application Support/Chromium"],
              tempNames: ["*playwright*", "*puppeteer*", "com.google.Chrome.*", "org.chromium.*", "*chrome-*", "*-cdp-*"]),
        // Thousands of APFS clones of Chrome.app: as long to walk as the rest of the disk, for ~0.4% of it.
        // Left out of the main scan (counted as unread); its rescan button measures it.
        .init(id: 3, title: "Bản sao Chrome", subtitle: "code_sign_clone", icon: "square.on.square.dashed", colors: [.gray, .secondary],
              system: chromeClone, priority: 2),
        .init(id: 4, title: "Công cụ AI", subtitle: "Claude, Gemini, Antigravity, Codex, Cursor…", icon: "brain.head.profile", colors: [.purple, .pink],
              home: [".claude", ".gemini", ".codex", ".antigravity", ".antigravity-ide", ".agy", ".cursor", ".windsurf", ".codeium",
                     ".copilot", ".continue", ".opencode", ".local/share/claude", ".local/share/opencode", ".cache/claude", ".cache/codex",
                     ".cache/antigravity", ".cache/opencode",
                     "Library/Application Support/Claude", "Library/Application Support/Codex", "Library/Application Support/Cursor",
                     "Library/Application Support/Antigravity", "Library/Application Support/Antigravity IDE",
                     "Library/Application Support/Windsurf", "Library/Application Support/orca", "Library/Application Support/OpenAI",
                     "Library/Application Support/com.openai.chat", "Library/Application Support/com.openai.codex",
                     "Library/Application Support/com.openai.atlas", "Library/Caches/claude-cli-nodejs", "Library/Caches/antigravity"],
              tempNames: ["claude-*", "codex-*", "gemini-*", "antigravity*"]),
        .init(id: 5, title: "Mô hình AI", subtitle: "Ollama, LM Studio, Hugging Face", icon: "cube.transparent.fill", colors: [.indigo, .purple],
              home: [".ollama", ".lmstudio", ".cache/lm-studio", ".cache/huggingface", ".cache/torch", ".cache/whisper"]),
        .init(id: 6, title: "iPhone, iPad giả lập", subtitle: "Xcode Simulator", icon: "iphone.gen3", colors: [.blue, .indigo],
              home: ["Library/Developer/CoreSimulator"],
              system: ["/Library/Developer/CoreSimulator"] + simulatorRuntimes),
        .init(id: 7, title: "Xcode", subtitle: "DerivedData, DeviceSupport", icon: "hammer.fill", colors: [.blue, .cyan],
              home: ["Library/Developer"]),
        .init(id: 8, title: "Android", subtitle: "SDK, NDK, máy giả lập, Gradle", icon: "apps.iphone", colors: [.green, .mint],
              home: ["Library/Android", ".android", ".gradle"]),
        .init(id: 9, title: "Cache ứng dụng", subtitle: "~/Library/Caches, Logs", icon: "archivebox.fill", colors: [.orange, .yellow],
              home: ["Library/Caches", "Library/Logs"], system: ["/Library/Caches", "/Library/Logs"]),
        .init(id: 10, title: "Công cụ lập trình", subtitle: "npm, uv, Rust, Flutter, Python, Homebrew…", icon: "shippingbox.fill", colors: [.brown, .orange],
              home: [".npm", ".cache", ".pub-cache", ".cargo", ".rustup", ".nvm", ".pyenv", ".bun", ".cocoapods", ".m2", ".pnpm-store",
                     ".conda", ".dartServer", ".local/share/uv", ".local/share/pnpm", "Library/pnpm", "fvm", "go/pkg", "miniconda3", "anaconda3"],
              system: ["/opt/homebrew", "/usr/local"]),
        .init(id: 11, title: "Thư viện JavaScript", subtitle: "node_modules", icon: "folder.fill.badge.gearshape", colors: [.green, .yellow],
              names: [("node_modules", nil)]),
        .init(id: 12, title: "Tệp build", subtitle: "Rust target/, Swift .build, .next, .dart_tool", icon: "gearshape.2.fill", colors: [.orange, .red],
              names: [("target", "CACHEDIR.TAG"), (".build", nil), (".next", nil), (".dart_tool", nil)]),
        .init(id: 13, title: "Thùng rác", subtitle: "~/.Trash", icon: "trash.fill", colors: [.red, .pink], home: [".Trash"]),
        .init(id: 14, title: "Tải về", subtitle: "~/Downloads", icon: "arrow.down.circle.fill", colors: [.mint, .green], home: ["Downloads"]),
        .init(id: 15, title: "Sao lưu iPhone", subtitle: "MobileSync", icon: "externaldrive.fill.badge.timemachine", colors: [.teal, .mint],
              home: ["Library/Application Support/MobileSync"]),
        .init(id: 16, title: "Docker và dữ liệu ứng dụng", subtitle: "Library/Containers, Group Containers", icon: "square.stack.3d.down.right.fill", colors: [.blue, .teal],
              home: ["Library/Containers", "Library/Group Containers", ".docker", ".orbstack", ".colima"], priority: 1),
        .init(id: 17, title: "Dữ liệu ứng dụng", subtitle: "Library/Application Support", icon: "tray.full.fill", colors: [.indigo, .blue],
              home: ["Library/Application Support"], priority: 1),
        .init(id: 18, title: "Ứng dụng", subtitle: "/Applications", icon: "square.grid.2x2.fill", colors: [.blue, .purple],
              system: ["/Applications"], priority: 1),
    ]

    static func by(_ id: UInt8) -> HeavyGroup? { all.first { $0.id == id } }

    private static let simulatorRuntimes = ["iOS", "watchOS", "appleTVOS", "xrOS"]
        .map { "/System/Library/AssetsV2/com_apple_MobileAsset_\($0)SimulatorRuntime" }

    private static let chromeClone: [String] = {
        var buf = [CChar](repeating: 0, count: 1024)
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count) > 0,
              let real = realpath(buf, nil) else { return [] }
        defer { free(real) }
        let base = URL(fileURLWithPath: String(cString: real)).deletingLastPathComponent().path
        let absolute = base.hasPrefix("/var/") ? "/private" + base : base
        return ["\(absolute)/X/com.google.Chrome.code_sign_clone"]
    }()
}

/// One scan of the whole Data volume, kept in memory so navigation never touches the disk again.
/// Main-thread edits only happen once the scan has finished.
final class DiskScan: @unchecked Sendable {
    static let root = "/System/Volumes/Data"
    private let p: OpaquePointer
    let fullDisk: Bool

    init?(fullDisk: Bool) {
        guard let p = cs_new(Self.root, !fullDisk) else { return nil }
        self.p = p
        self.fullDisk = fullDisk
        let home = Scanner.home.path
        for g in HeavyGroup.all {
            for path in g.home.map({ "\(home)/\($0)" }) + g.system { cs_add_path_group(p, g.id, Self.root + path, g.priority) }
            for n in g.names { cs_add_name_group(p, g.id, 0, n.glob, n.marker) }
            for n in g.tempNames { cs_add_name_group(p, g.id, HeavyGroup.temp, n, nil) }
        }
    }
    deinit { cs_free(p) }

    func run() async {
        // Keeps App Nap from throttling the scan while the window is covered
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Disk scan")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        await offPool { cs_run(self.p, Int32(max(8, ProcessInfo.processInfo.activeProcessorCount))) }
    }
    var ready: Bool { cs_ready(p) }
    /// Reads one folder again; a folder that is gone is dropped from the totals.
    func rescan(_ n: UInt32) { _ = cs_rescan(p, n, 8) }
    func cancel() { cs_cancel(p) }

    var stats: cs_stats { cs_get_stats(p) }
    func groupSize(_ id: UInt8) -> Int64 { cs_group_size(p, id) }
    func groupDone(_ id: UInt8) -> Bool { cs_group_done(p, id) }
    func size(_ n: UInt32) -> Int64 { cs_size(p, n) }
    func group(_ n: UInt32) -> UInt8 { cs_group(p, n) }
    func name(_ n: UInt32) -> String { String(cString: cs_name(p, n)) }
    func denied(_ n: UInt32) -> Bool { cs_flags(p, n) != 0 }

    func find(_ path: String) -> UInt32? {
        let n = cs_find(p, path == "/" ? Self.root : Self.root + path)
        return n == UInt32.max ? nil : n
    }

    func children(_ n: UInt32) -> [UInt32] {
        var out: [UInt32] = []
        var k = cs_first_child(p, n)
        while k != UInt32.max { out.append(k); k = cs_next(p, k) }
        return out
    }

    func groupRoots(_ id: UInt8, max: Int = 300) -> [cs_spot] { spots(max) { cs_group_roots(p, id, $0, $1) } }
    func hotspots(min: Int64) -> [cs_spot] { spots { cs_hotspots(p, min, $0, $1) } }
    private func spots(_ max: Int = 300, _ f: (UnsafeMutablePointer<cs_spot>, Int32) -> Int32) -> [cs_spot] {
        [cs_spot](unsafeUninitializedCapacity: max) { b, n in n = Int(f(b.baseAddress!, Int32(max))) }
    }

    struct File { let name: String; let size, alloc: Int64 }
    func files(_ n: UInt32) -> [File] {
        final class Box { var v: [File] = [] }
        let box = Box()
        cs_list_files(p, n, { ctx, name, size, alloc in
            Unmanaged<Box>.fromOpaque(ctx!).takeUnretainedValue().v.append(File(name: String(cString: name!), size: size, alloc: alloc))
        }, Unmanaged.passUnretained(box).toOpaque())
        return box.v
    }

    /// Path as the user knows it: firmlinks make /System/Volumes/Data/Users appear as /Users.
    func url(_ n: UInt32) -> URL {
        Self.visible(path(n))
    }
    static func visible(_ full: String) -> URL {
        let short = String(full.dropFirst(root.count))
        if short.isEmpty { return URL(fileURLWithPath: "/") }
        // A few folders (.Spotlight-V100…) exist only on the Data volume
        let shown = short.hasPrefix("/Users/") || access(short, F_OK) == 0
        return URL(fileURLWithPath: shown ? short : full)
    }

    /// Keeps totals right after something went to the Trash (its blocks are still in use there).
    func movedToTrash(folder: UInt32?, parent: UInt32, bytes: Int64) {
        removed(folder: folder, parent: parent, bytes: bytes)
        if let trash = find(Scanner.home.appendingPathComponent(".Trash").path) { cs_subtract(p, trash, -bytes) }
    }

    /// Sizes the folders this user may not open, via one administrator prompt (read-only `du`).
    /// Returns false if the user declined.
    func measureDenied() -> Bool {
        let nodes = spots { cs_denied(p, $0, $1) }.filter { $0.own == 0 }.map(\.node)
        guard !nodes.isEmpty else { return true }
        // Paths go through a file, never through the shell command line
        var byPath: [String: UInt32] = [:]
        for n in nodes { byPath[path(n)] = n }
        let list = FileManager.default.temporaryDirectory.appendingPathComponent("macclean-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: list) }
        guard (try? Data(byPath.keys.joined(separator: "\0").utf8).write(to: list, options: .atomic)) != nil else { return false }
        let out = Pipe(), osa = Process()
        osa.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        osa.arguments = [
            "-e", "on run argv",
            "-e", "do shell script \"/usr/bin/xargs -0 /usr/bin/du -skx -- < \" & quoted form of (item 1 of argv) & \" 2>/dev/null || true\" with prompt \"MacClean cần quyền quản trị để đọc thư mục hệ thống.\" with administrator privileges without altering line endings",
            "-e", "end run",
            list.path,
        ]
        osa.standardOutput = out
        osa.standardError = FileHandle.nullDevice
        guard (try? osa.run()) != nil else { return false }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        osa.waitUntilExit()
        guard osa.terminationStatus == 0 else { return false }
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let f = line.split(separator: "\t", maxSplits: 1)
            if f.count == 2, let kb = Int64(f[0]), kb > 0, let n = byPath[String(f[1])] { cs_subtract(p, n, -kb * 1024) }
        }
        return true
    }

    private func path(_ n: UInt32) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        return cs_path(p, n, &buf, Int32(buf.count)) > 0 ? String(cString: buf) : Self.root
    }

    func removed(folder: UInt32?, parent: UInt32, bytes: Int64) {
        if let folder { cs_remove(p, folder) } else { cs_subtract(p, parent, bytes) }
    }

    static func volumeUsed(_ mount: String) -> Int64 { max(0, cs_volume_used(mount)) }

    /// Everything allocated in the APFS container shared by all system volumes.
    static func containerUsed() -> Int64 {
        var s = statfs()
        guard statfs(root, &s) == 0 else { return 0 }
        return Int64(s.f_blocks - s.f_bfree) * Int64(s.f_bsize)
    }
}
