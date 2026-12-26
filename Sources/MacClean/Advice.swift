import SwiftUI

/// Should this be deleted? Always comes with the reason, so the user can judge for themselves.
struct Advice {
    enum Level { case delete, consider, keep }
    let level: Level
    let reason: String

    static func delete(_ r: String) -> Advice { .init(level: .delete, reason: r) }
    static func consider(_ r: String) -> Advice { .init(level: .consider, reason: r) }
    static func keep(_ r: String) -> Advice { .init(level: .keep, reason: r) }

    var title: String {
        switch level { case .delete: "Nên xóa"; case .consider: "Cân nhắc"; case .keep: "Nên giữ" }
    }
    var icon: String {
        switch level { case .delete: "checkmark.circle.fill"; case .consider: "questionmark.circle.fill"; case .keep: "hand.raised.fill" }
    }
    var color: Color {
        switch level { case .delete: .green; case .consider: .orange; case .keep: .secondary }
    }
}

/// How an entry can be removed.
enum Removal: Hashable {
    case trash              // recoverable
    case permanent          // regenerable data, frees space right away
    case simDevice(String)  // simctl keeps its own registry, so never delete these by hand
    case simRuntime(String)

    var note: String {
        switch self {
        case .trash: "↩︎ Chuyển vào Thùng rác"
        case .permanent: "🗑 Xóa vĩnh viễn"
        case .simDevice: "🗑 Xóa vĩnh viễn, cùng ứng dụng bên trong"
        case .simRuntime: "🗑 Gỡ bỏ. Tải lại: Xcode ▸ Settings ▸ Components"
        }
    }
}

enum Advisor {
    // MARK: Groups on the first page

    static func group(_ id: UInt8) -> Advice? {
        switch id {
        case 1: .consider("Mở để chọn mục cũ")
        case 2: .delete("Tự tạo lại")
        case 3: .keep("Tự mất khi mở lại Chrome")
        case 4: .consider("Mở để chọn từng mục")
        case 5: .consider("Tải lại được")
        case 6: .consider("Mở để chọn từng máy")
        case 7: .delete("Phần lớn tự tạo lại")
        case 8: .consider("Mở để chọn bản cũ")
        case 9: .delete("Tự tạo lại")
        case 10: .consider("Mở để chọn từng mục")
        case 11: .consider("Tải lại bằng npm install")
        case 12: .delete("Tự tạo lại khi build")
        case 13: .delete("Trong Thùng rác")
        case 14: .consider("Xem trước khi xóa")
        case 15: .consider("Cần có bản sao lưu khác")
        case 16, 17: .keep("Dữ liệu của ứng dụng")
        case 18: .consider("Gỡ ứng dụng ít dùng")
        default: nil
        }
    }

    // MARK: Folders and files

    private static let day: TimeInterval = 86_400

    /// Regenerable data that may be deleted outright. Re-checked right before deleting.
    static func regenerable(_ url: URL) -> String? {
        let fm = FileManager.default
        let path = url.path, name = url.lastPathComponent, home = Scanner.home.path
        let parent = url.deletingLastPathComponent()
        func sibling(_ n: String) -> Bool { fm.fileExists(atPath: parent.appendingPathComponent(n).path) }

        if Scanner.isStaleBrowserTemp(url) { return "Không còn dùng" }
        guard path.hasPrefix(home + "/") else { return nil }
        let rel = String(path.dropFirst(home.count + 1))

        for (dir, why) in regenerableChildren where parent.path == "\(home)/\(dir)" && !Scanner.neverTouch.contains(name) { return why }
        if let why = regenerableFolders[rel] { return why }
        if Scanner.isRustTarget(url) { return "Tệp build Rust" }
        // Inside app data or tool folders these names mean an installed app, not a project
        guard !rel.hasPrefix("Library/"), !rel.hasPrefix(".") else { return nil }
        if name == "node_modules", sibling("package.json") { return "Tải lại bằng npm install" }
        if name == ".next", sibling("package.json") { return "Tệp build Next.js" }
        if name == ".dart_tool", sibling("pubspec.yaml") { return "Tệp build Flutter" }
        if name == ".build", sibling("Package.swift") { return "Tệp build Swift" }
        return nil
    }

    private static let regenerableChildren: [(String, String)] = [
        ("Library/Caches", "Tự tạo lại"),
        ("Library/Logs", "Nhật ký cũ"),
        ("Library/Developer/Xcode/DerivedData", "Tệp build Xcode"),
        ("Library/Developer/Xcode/iOS DeviceSupport", "Tự tạo lại khi cắm máy"),
        ("Library/Developer/Xcode/watchOS DeviceSupport", "Tự tạo lại khi cắm máy"),
        (".Trash", "Trong Thùng rác"),
    ]
    private static let regenerableFolders: [String: String] = [
        ".npm/_cacache": "Tự tải lại", ".gradle/caches": "Tự tải lại",
        ".cache/uv": "Tự tải lại", ".pub-cache/hosted": "Tự tải lại", ".pub-cache/git": "Tự tải lại",
        ".bun/install/cache": "Tự tải lại", "Library/pnpm/store": "Tự tải lại", ".cocoapods/repos": "Tự tải lại",
        ".cache/puppeteer": "Tự tải lại", ".cache/ms-playwright": "Tự tải lại",
        ".cache/selenium": "Tự tải lại", ".agent-browser/tmp": "Ảnh chụp khi test",
        "Library/Developer/Xcode/DerivedData": "Tệp build Xcode",
    ]

    /// Path relative to ~ → advice, longest match wins; children of a match inherit it.
    private static let rules: [(String, Advice)] = [
        (".claude/projects", .consider("Lịch sử trò chuyện")),
        (".claude", .keep("Cài đặt Claude Code")),
        (".codex/sessions", .consider("Lịch sử trò chuyện")),
        (".codex", .keep("Cài đặt Codex")),
        (".gemini/antigravity-cli/brain", .consider("Lịch sử trò chuyện")),
        (".gemini/antigravity-backup", .consider("Bản sao lưu cũ")),
        (".gemini/antigravity-browser-profile", .consider("Đăng nhập đã lưu sẽ bị xóa")),
        (".gemini", .keep("Cài đặt Gemini, Antigravity")),
        (".agent-browser", .keep("Công cụ agent-browser")),
        (".ollama", .consider("Tải lại được")),
        (".lmstudio", .consider("Tải lại được")),
        (".cache/huggingface", .consider("Tải lại được")),
        (".cache", .consider("Tải lại được")),
        ("Library/Android/sdk/ndk", .consider("Giữ bản dự án đang dùng")),
        ("Library/Android/sdk/system-images", .consider("Tải lại được")),
        ("Library/Android", .keep("Bộ công cụ Android")),
        (".android/avd", .consider("Ứng dụng bên trong sẽ bị xóa")),
        (".android", .keep("Khóa ký ứng dụng")),
        (".gradle", .keep("Cần để build")),
        (".rustup", .keep("Bộ công cụ Rust")),
        (".rustup/toolchains", .consider("Giữ bản đang dùng")),
        ("fvm/versions", .consider("Giữ bản dự án đang dùng")),
        ("Library/Developer/XcodeBuildMCP", .consider("Tệp build")),
        ("Library/Developer/Xcode/Archives", .consider("Bản đã phát hành")),
        ("Library/Developer", .keep("Dữ liệu Xcode")),
        ("Library/Application Support/MobileSync/Backup", .consider("Cần có bản sao lưu khác")),
        ("Library/Application Support", .keep("Dữ liệu của ứng dụng")),
        ("Library/Containers", .keep("Dữ liệu của ứng dụng")),
        ("Library/Group Containers", .keep("Dữ liệu của ứng dụng")),
        ("Library", .keep("Dữ liệu của ứng dụng")),
        ("Downloads", .consider("Xem trước khi xóa")),
    ]

    static func advise(_ url: URL, isFolder: Bool, inUse: InUse) -> (advice: Advice?, removal: Removal?) {
        let path = url.path, home = Scanner.home.path
        if let why = regenerable(url) {
            if inUse.contains(path) { return (.keep("Đang dùng"), nil) }
            if url.lastPathComponent == "node_modules" { return (.consider(why), .permanent) }
            let isBuild = why.hasPrefix("Tệp build")
            if isBuild, Date().timeIntervalSince(newest(path, depth: 1)) < day { return (.consider("Mới build hôm nay"), .permanent) }
            return (.delete(why), .permanent)
        }
        if Scanner.tempDirs.contains(where: { path.hasPrefix($0 + "/") }) { return temp(url, inUse) }
        if path == "/Applications" || path == home || path == "/Users" { return (nil, nil) }
        if url.pathExtension == "app", url.deletingLastPathComponent().path == "/Applications" {
            let used = NSMetadataItem(url: url)?.value(forAttribute: "kMDItemLastUsedDate") as? Date
            guard let used else { return (.keep("Không rõ lần mở cuối"), .trash) }
            let idle = Date().timeIntervalSince(used)
            return (idle > 90 * day ? .consider("Mở lần cuối \(ago(used))") : .keep("Mở lần cuối \(ago(used))"), .trash)
        }
        guard path.hasPrefix(home + "/") else { return (.keep("Hệ thống"), nil) }

        let rel = String(path.dropFirst(home.count + 1))
        let hit = rules.filter { rel == $0.0 || rel.hasPrefix($0.0 + "/") }.max { $0.0.count < $1.0.count }
        // `keep` roots are never one click away from the bin
        let removable = Cleaner.canTrash(url) && hit?.1.level != .keep && !rules.contains { $0.0.hasPrefix(rel + "/") }
        if removable, inUse.contains(path) { return (.keep("Đang dùng"), nil) }
        let removal: Removal? = removable ? .trash : nil
        if let hit { return (hit.1, removal) }
        if isFolder, FileManager.default.fileExists(atPath: path + "/.git") { return (.keep("Mã nguồn"), removal) }
        if rel.hasPrefix("."), removal == nil { return (.keep("Cài đặt"), nil) }
        return (nil, removal)      // personal files: no opinion
    }

    /// Temp folders: only ours, idle for a day and not referenced by any running process.
    private static func temp(_ url: URL, _ inUse: InUse) -> (Advice?, Removal?) {
        let path = url.path, name = url.lastPathComponent
        let agentRoot = name.hasPrefix("claude-") && Scanner.tempDirs.contains(url.deletingLastPathComponent().path)
        let parent = url.deletingLastPathComponent().lastPathComponent
        if agentRoot || (name == "s" && parent.hasPrefix("claude-")) {
            return (.consider("Mở để chọn phiên cũ"), nil)
        }
        var st = stat()
        guard lstat(path, &st) == 0, st.st_uid == getuid() else { return (.keep("Hệ thống"), nil) }
        if inUse.contains(path) { return (.keep("Đang dùng"), nil) }
        let last = newest(path)
        guard Date().timeIntervalSince(last) > day else { return (.keep("Dùng lần cuối \(ago(last))"), nil) }
        return (.consider("Dùng lần cuối \(ago(last))"), .trash)
    }

    /// Newest change among the folder and two levels below it.
    private static func newest(_ path: String, depth: Int = 2) -> Date {
        var st = stat()
        guard lstat(path, &st) == 0 else { return Date() }
        var t = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
        guard depth > 0, st.st_mode & S_IFMT == S_IFDIR else { return t }
        for kid in ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).prefix(300) {
            t = max(t, newest(path + "/" + kid, depth: depth - 1))
        }
        return t
    }

    static func ago(_ d: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "vi")
        return f.localizedString(for: d, relativeTo: Date())
    }
}

/// Working folders, arguments and environment of this user's running processes.
struct InUse {
    private let text: [UInt8]

    init() {
        var all: [UInt8] = [10]
        let n = proc_listallpids(nil, 0)
        var pids = [pid_t](repeating: 0, count: Int(max(0, n)) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        for pid in pids.prefix(Int(max(0, got))) where pid > 0 && pid != getpid() {
            var v = proc_vnodepathinfo()
            let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, size) == size {
                all += withUnsafeBytes(of: &v.pvi_cdir.vip_path) { Array($0.prefix { $0 != 0 }) } + [10]
            }
            var mib = [CTL_KERN, KERN_PROCARGS2, pid], len = 0
            guard sysctl(&mib, 3, nil, &len, nil, 0) == 0, len > 0 else { continue }
            var buf = [UInt8](repeating: 0, count: len)
            guard sysctl(&mib, 3, &buf, &len, nil, 0) == 0 else { continue }
            all += buf.prefix(len)
            all.append(0)
        }
        text = all
    }

    func contains(_ path: String) -> Bool {
        // /private/tmp/x is usually written /tmp/x, which is also a suffix of the full form
        let needle = Array((path.hasPrefix("/private/") ? String(path.dropFirst(8)) : path).utf8)
        return text.withUnsafeBytes { hay in
            var from = hay.baseAddress!, left = hay.count
            while let hit = memmem(from, left, needle, needle.count) {
                let end = UnsafeRawPointer(hit) + needle.count
                // "/tmp/ab" must not match "/tmp/abc"
                let next = end < hay.baseAddress! + hay.count ? end.load(as: UInt8.self) : 10
                let isWord = next >= 128 || isalnum(Int32(next)) != 0 || "-_.".utf8.contains(next)
                if !isWord { return true }
                left -= end - from
                from = end
            }
            return false
        }
    }
}
