import SwiftUI
import CScan

/// One line on the "Dọn dẹp" page: things of one kind that share the same verdict.
struct Pick: Identifiable {
    let kind: String
    let title, hint, icon: String
    let colors: [Color]
    let safe: Bool              // "Nên xóa" (ticked) or "Bạn quyết định"
    var items: [ExplorerStore.Entry]
    var id: String { kind + (safe ? "+" : "?") }
    var size: Int64 { items.reduce(0) { $0 + $1.size } }
}

extension ExplorerStore {
    var safePicks: [Pick] { picks.filter(\.safe) }
    var askPicks: [Pick] { picks.filter { !$0.safe } }
    var safeSize: Int64 { safePicks.reduce(0) { $0 + $1.size } }
    var askSize: Int64 { askPicks.reduce(0) { $0 + $1.size } }
    var selectedItems: [Entry] { picks.flatMap(\.items).filter { selected.contains($0.id) } }

    func toggle(_ p: Pick) {
        let ids = p.items.map(\.id)
        if ids.allSatisfy(selected.contains) { selected.subtract(ids) } else { selected.formUnion(ids) }
    }
    func toggle(_ e: Entry) {
        if selected.contains(e.id) { selected.remove(e.id) } else { selected.insert(e.id) }
    }

    /// Works out what can go. New safe items get ticked; what the user unticked stays unticked.
    func findPicks(resetSelection: Bool) {
        guard let scan else { return }
        picking = true
        let sims = simulators, large = largeFiles
        simulators = nil        // may have changed by the next call
        Task {
            let machines = await sims?.value, files = await large?.value ?? []
            let found = await offPool { Self.collect(scan, machines, files) }
            guard scan === self.scan, !scanning else { return }
            let known = Set(picks.flatMap(\.items).map(\.id))
            let safe = Set(found.filter(\.safe).flatMap(\.items).map(\.id))
            let all = Set(found.flatMap(\.items).map(\.id))
            withAnimation(.spring) {
                selected = resetSelection ? safe : selected.intersection(all).union(safe.subtracting(known))
                picks = found
            }
            picking = false
        }
    }

    // MARK: Collecting

    private struct Kind {
        let id, title, safeHint, askHint, icon: String
        let colors: [Color]
    }

    nonisolated private static func collect(_ s: DiskScan, _ sims: (devices: [Simulators.Device], runtimes: [Simulators.Runtime])?, _ large: [URL]) -> [Pick] {
        let home = Scanner.home.path, inUse = InUse()
        var out: [Pick] = []
        var claimed = Set<String>()

        func node(_ rel: String) -> UInt32? { s.find(home + "/" + rel) }
        func kids(_ path: String) -> [Entry] { s.find(path).map { s.children($0).map { entry($0) } } ?? [] }
        func entry(_ n: UInt32, _ title: String? = nil) -> Entry {
            let url = s.url(n)
            return Entry(id: url.path, title: title ?? url.lastPathComponent, size: s.size(n), url: url,
                         open: Crumb(place: .folder(n), title: url.lastPathComponent), node: n)
        }
        func files(_ path: String, min: Int64) -> [Entry] {
            guard let n = s.find(path) else { return [] }
            let dir = URL(fileURLWithPath: path)
            return s.files(n).filter { $0.size >= min && $0.name != ".DS_Store" }
                .map { let u = dir.appendingPathComponent($0.name); return Entry(id: u.path, title: $0.name, size: $0.size, url: u, parent: n) }
        }
        /// Part of something already listed?
        func taken(_ path: String) -> Bool {
            var p = path[...]
            while !p.isEmpty { if claimed.contains(String(p)) { return true }; p = p[..<(p.lastIndex(of: "/") ?? p.startIndex)] }
            return false
        }
        func add(_ k: Kind, _ candidates: [Entry], min: Int64 = 1_000_000, safeOnly: Bool = false) {
            let list = candidates.filter { $0.size >= min && !taken($0.url?.path ?? $0.id) }
            let judged = Collector<Entry>()
            DispatchQueue.concurrentPerform(iterations: list.count) { i in
                var e = list[i]
                if e.removal == nil, e.advice == nil, let url = e.url {
                    (e.advice, e.removal) = Advisor.advise(url, isFolder: e.node != nil, inUse: inUse)
                }
                if e.removal != nil, e.advice?.level != .keep, !safeOnly || e.advice?.level == .delete { judged.add(e) }
            }
            // The same folder may come from two sources, or lie inside another candidate: count it once
            var seen = Set<String>()
            let paths = Set(judged.all.compactMap { $0.url?.path })
            let good = judged.all.filter { e in
                guard seen.insert(e.id).inserted else { return false }
                var p = (e.url?.path ?? "")[...]
                while let cut = p.lastIndex(of: "/") { p = p[..<cut]; if paths.contains(String(p)) { return false } }
                return true
            }.sorted { ($0.size, $1.id) > ($1.size, $0.id) }
            claimed.formUnion(good.compactMap { $0.url?.path })
            for safe in [true, false] {
                let items = good.filter { ($0.advice?.level == .delete) == safe }
                if !items.isEmpty {
                    out.append(Pick(kind: k.id, title: k.title, hint: safe ? k.safeHint : k.askHint, icon: k.icon, colors: k.colors, safe: safe, items: items))
                }
            }
        }

        add(Kind(id: "trash", title: "Thùng rác", safeHint: "Trong Thùng rác", askHint: "", icon: "trash.fill", colors: [.red, .pink]),
            kids(home + "/.Trash") + files(home + "/.Trash", min: 0), min: 0)

        add(Kind(id: "sim", title: "iPhone, iPad giả lập", safeHint: "Ít dùng", askHint: "Dùng gần đây", icon: "iphone.gen3", colors: [.blue, .indigo]),
            simulatorRows(s, sims).filter { $0.removal != nil })

        // "…/my-app/target" is recognised by its project, not by "target"
        let builds = s.groupRoots(12, max: 2000).map { r in entry(r.node, s.url(r.node).deletingLastPathComponent().lastPathComponent) }
        let xcode = (kids(home + "/Library/Developer/Xcode/DerivedData") + kids(home + "/Library/Developer/XcodeBuildMCP/workspaces")).map { e -> Entry in
            guard let cut = e.title.lastIndex(of: "-"), let n = e.node else { return e }
            return entry(n, String(e.title[..<cut]))
        }
        add(Kind(id: "build", title: "Tệp build", safeHint: "Tự tạo lại", askHint: "Dự án đang làm", icon: "hammer.fill", colors: [.orange, .red]), builds + xcode)

        add(Kind(id: "support", title: "Dữ liệu gỡ lỗi iPhone", safeHint: "Tự tạo lại", askHint: "", icon: "cable.connector", colors: [.teal, .blue]),
            ["iOS", "watchOS"].flatMap { kids(home + "/Library/Developer/Xcode/\($0) DeviceSupport") }.map { e in
                e.node.map { entry($0, Simulators.realDevice(e.title)) } ?? e
            })

        add(Kind(id: "browser", title: "Dữ liệu test trình duyệt", safeHint: "Không còn dùng", askHint: "", icon: "globe", colors: [.cyan, .blue]),
            [(".agent-browser/tmp", "Ảnh chụp agent-browser"), (".cache/puppeteer", "Trình duyệt Puppeteer"),
             (".cache/ms-playwright", "Trình duyệt Playwright"), (".cache/selenium", "Trình duyệt Selenium")].compactMap { p in node(p.0).map { entry($0, p.1) } }
                + s.groupRoots(2, max: 20_000).map { entry($0.node) }, min: 0, safeOnly: true)

        add(Kind(id: "dev", title: "Thư viện đã tải", safeHint: "Tự tải lại", askHint: "", icon: "shippingbox.fill", colors: [.purple, .indigo]),
            [(".npm/_cacache", "npm"), (".gradle/caches", "Gradle"), (".cache/uv", "Python uv"), (".pub-cache/hosted", "Flutter"), (".pub-cache/git", "Flutter (git)"),
             (".bun/install/cache", "Bun"), ("Library/pnpm/store", "pnpm"), (".cocoapods/repos", "CocoaPods")]
                .compactMap { p in node(p.0).map { entry($0, p.1) } })

        add(Kind(id: "cache", title: "Cache ứng dụng", safeHint: "Tự tạo lại", askHint: "", icon: "archivebox.fill", colors: [.orange, .yellow]),
            (kids(home + "/Library/Caches") + kids(home + "/Library/Logs")).map { e in e.node.map { entry($0, Scanner.label(for: e.url!)) } ?? e })

        let temp = Scanner.tempDirs.flatMap { kids($0) }
        let agents = temp.filter { $0.title.hasPrefix("claude-") }.flatMap { kids($0.url!.path) + kids($0.url!.path + "/s") }
        add(Kind(id: "ai", title: "Phiên AI cũ", safeHint: "", askHint: "Claude, Antigravity", icon: "brain.head.profile", colors: [.purple, .pink]),
            agents.filter { $0.title.hasPrefix("-") || Int($0.title) != nil }.map { e in
                let id = e.title
                let project = id.hasPrefix("-") ? id.split(separator: "-").last.map(String.init) : nil
                return e.node.map { entry($0, "Phiên Claude " + (project ?? "#" + id.suffix(4))) } ?? e
            } + [".gemini/antigravity-backup"].compactMap(node).map { entry($0, "Sao lưu Antigravity") })

        add(Kind(id: "temp", title: "Tệp tạm", safeHint: "Không còn dùng", askHint: "Không còn dùng", icon: "clock.arrow.circlepath", colors: [.gray, .blue]), temp)

        add(Kind(id: "node", title: "Thư viện JavaScript", safeHint: "", askHint: "Tải lại được", icon: "folder.fill.badge.gearshape", colors: [.green, .yellow]),
            s.groupRoots(11, max: 2000).map { r in entry(r.node, s.url(r.node).deletingLastPathComponent().lastPathComponent) }, min: 10_000_000)

        add(Kind(id: "android", title: "Android", safeHint: "", askHint: "NDK, máy giả lập", icon: "apps.iphone", colors: [.green, .mint]),
            kids(home + "/Library/Android/sdk/ndk").map { e in e.node.map { entry($0, "NDK " + e.title) } ?? e }
                + kids(home + "/Library/Android/sdk/system-images").map { e in e.node.map { entry($0, "Android " + e.title.replacingOccurrences(of: "android-", with: "")) } ?? e }
                + kids(home + "/.android/avd").map { e in e.node.map { entry($0, "Máy giả lập " + e.title.replacingOccurrences(of: ".avd", with: "").replacingOccurrences(of: "_", with: " ")) } ?? e })

        add(Kind(id: "model", title: "Mô hình AI", safeHint: "", askHint: "Tải lại được", icon: "cube.transparent.fill", colors: [.indigo, .purple]),
            [(".ollama", "Ollama"), (".lmstudio", "LM Studio"), (".cache/huggingface", "Hugging Face")].compactMap { p in node(p.0).map { entry($0, p.1) } }, min: 50_000_000)

        add(Kind(id: "apps", title: "Ứng dụng ít dùng", safeHint: "", askHint: "Không mở trên 3 tháng", icon: "square.grid.2x2.fill", colors: [.blue, .purple]),
            kids("/Applications").filter { $0.title.hasSuffix(".app") }.map { e in e.node.map { entry($0, String(e.title.dropLast(4))) } ?? e }, min: 50_000_000)

        add(Kind(id: "backup", title: "Sao lưu iPhone", safeHint: "", askHint: "Cần có bản sao lưu khác", icon: "externaldrive.fill", colors: [.teal, .mint]),
            kids(home + "/Library/Application Support/MobileSync/Backup").map { e in e.node.map { entry($0, Scanner.label(for: e.url!)) } ?? e })

        add(Kind(id: "downloads", title: "Tải về", safeHint: "", askHint: "Trên 50 MB", icon: "arrow.down.circle.fill", colors: [.mint, .green]),
            kids(home + "/Downloads") + files(home + "/Downloads", min: 0), min: 50_000_000)

        add(Kind(id: "large", title: "Tệp lớn", safeHint: "", askHint: "Trên 1 GB", icon: "doc.zipper", colors: [.pink, .purple]),
            large.compactMap { u in
                guard let dir = s.find(u.deletingLastPathComponent().path),
                      let size = try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize else { return nil }
                return Entry(id: u.path, title: u.lastPathComponent, size: Int64(size), url: u, parent: dir)
            }, min: 1_000_000_000)

        return out.sorted { $0.size > $1.size }
    }
}
