import SwiftUI
import CScan

@MainActor
final class AppState: ObservableObject {
    /// `MacClean -section explorer` opens straight on a tab.
    @Published var section: Section? = Section(rawValue: UserDefaults.standard.string(forKey: "section") ?? "") ?? .clean
    @Published var disk = DiskInfo()
    @Published var hasFullDisk = true

    init() { refreshDisk() }

    func refreshDisk() {
        disk = SystemInfo.disk()
        hasFullDisk = SystemInfo.hasFullDiskAccess()
    }
}

// MARK: - Explorer

@MainActor
final class ExplorerStore: ObservableObject {
    enum Place: Hashable {
        case heavy              // ranked suspects, adds up to the whole disk
        case group(UInt8)
        case folder(UInt32)
    }
    struct Crumb: Identifiable {
        let place: Place
        let title: String
        var id: Place { place }
    }
    struct Entry: Identifiable {
        let id: String
        let title: String
        var subtitle: String?
        let size: Int64
        var url: URL?
        var icon: String?           // tile instead of the Finder icon
        var colors: [Color] = []
        var open: Crumb?
        var node: UInt32?           // folder in the scan tree
        var parent: UInt32?         // containing folder, for files
        var locked = false
        var busy = false
        var advice: Advice?
        var removal: Removal?
    }

    @Published private(set) var stack = [Crumb(place: .heavy, title: "Tổng quan")]
    @Published private(set) var entries: [Entry] = [] { didSet { updateQuick() } }
    /// Row id → what can be deleted inside it, for rows that cannot be deleted whole. Same items as "Dọn dẹp".
    @Published private(set) var quick: [String: [Entry]] = [:]
    @Published private(set) var pageQuick: [Entry] = []
    @Published var marked: Set<String> = []     // ticked rows of this page
    @Published private(set) var scanning = false
    @Published private(set) var rescanning = false
    @Published private(set) var deleting = false
    @Published var error: String?
    // "Dọn dẹp" page, see Picks.swift
    @Published var picks: [Pick] = [] { didSet { updateSelection(); updateQuick() } }
    @Published var picking = false
    @Published var selected: Set<String> = [] { didSet { updateSelection() } }
    @Published private(set) var selectedSize: Int64 = 0   // kept, not recomputed on every redraw of thousands of items
    @Published var freed: Int64?
    @Published private(set) var toastID = 0
    @Published private(set) var trashed: Int64 = 0       // part of the last deletion that still sits in the Trash
    @Published private(set) var measuring = false      // administrator pass
    @Published private(set) var stats = cs_stats()
    @Published private(set) var seconds: Double = 0
    @Published private(set) var dataUsed: Int64 = 0
    @Published private(set) var swapUsed: Int64 = 0
    private(set) var scan: DiskScan?
    private var started = Date()
    var simulators: Task<(devices: [Simulators.Device], runtimes: [Simulators.Runtime]), Never>?
    var largeFiles: Task<[URL], Never>?
    private var ticker: Task<Void, Never>?
    private var generation = 0      // drops results of a view the user already left
    private var refreshing = false
    private var finished = false
    private var unlocked = false

    nonisolated private static let maxRows = 400
    nonisolated private static let spotMin: Int64 = 1_000_000_000

    var total: Int64 { entries.reduce(0) { $0 + $1.size } }
    var maxSize: Int64 { max(1, entries.first?.size ?? 1) }
    /// Share of the used space traced to real files or system volumes, and bytes counted beyond what
    /// macOS reports as used (should be ~0: anything else means the numbers cannot be trusted).
    var coverage: (known: Double, excess: Int64)? {
        guard !scanning, stack.count == 1, stack[0].place == .heavy, total > 0 else { return nil }
        let unknown = entries.first { $0.id == "unknown" }?.size ?? 0
        return (Double(total - unknown) / Double(total), max(0, stats.bytes - dataUsed))
    }
    var progress: Double { dataUsed > 0 ? min(1, Double(stats.bytes) / Double(dataUsed)) : 0 }
    var hasScan: Bool { scan != nil }

    private func updateSelection() {
        let n = selectedItems.reduce(Int64(0)) { $0 + $1.size }
        if n != selectedSize { selectedSize = n }
    }

    private func updateQuick() {
        guard let scan, !scanning, !picks.isEmpty else {
            if !quick.isEmpty { quick = [:] }
            if !pageQuick.isEmpty { pageQuick = [] }
            return
        }
        let items = picks.flatMap(\.items).map { e in (e, e.url?.path ?? "", Self.group(of: e, scan)) }
        let overview = stack.last?.place == .heavy
        func inside(_ place: Place) -> [Entry] {
            switch place {
            case .heavy: return []
            case .group(let id): return items.filter { $0.2 == id }.map(\.0)
            case .folder(let n):
                let path = scan.url(n).path, prefix = path == "/" ? path : path + "/"
                // On the overview, folders inside a group are listed (and counted) by that group's row
                return items.filter { $0.1.hasPrefix(prefix) && (!overview || $0.2 == 0) }.map(\.0)
            }
        }
        var out: [String: [Entry]] = [:]
        for e in entries where e.removal == nil {
            if let place = e.open?.place { let found = inside(place); if !found.isEmpty { out[e.id] = found } }
        }
        quick = out
        pageQuick = stack.last.map { inside($0.place) } ?? []
    }

    nonisolated static func group(of e: Entry, _ s: DiskScan) -> UInt8 {
        switch e.removal {
        case .simDevice?, .simRuntime?: simulatorGroup
        default: (e.node ?? e.parent).map(s.group) ?? 0
        }
    }

    var markedItems: [Entry] { entries.filter { marked.contains($0.id) && canDelete($0) } }
    func mark(_ e: Entry) { if marked.contains(e.id) { marked.remove(e.id) } else { marked.insert(e.id) } }

    /// What really disappears: a row may show less, because folders of other groups inside it are listed there.
    func fullSize(_ e: Entry) -> Int64 {
        guard let scan, let n = e.node else { return e.size }
        return max(e.size, scan.size(n))
    }

    // MARK: Scanning

    func start(fullDisk: Bool) {
        ticker?.cancel()
        scan?.cancel()
        guard let s = DiskScan(fullDisk: fullDisk) else { return }
        scan = s
        scanning = true
        rescanning = false
        finished = false
        unlocked = false
        started = Date()
        // Slow outside helpers run alongside the scan instead of after it
        simulators = Task.detached { Simulators.load() }
        largeFiles = Task.detached { Scanner.spotlightLargeFiles(1_000_000_000) }
        dataUsed = DiskScan.volumeUsed(DiskScan.root)
        swapUsed = DiskScan.volumeUsed("/System/Volumes/VM")
        stack = [stack[0].place == .heavy ? stack[0] : Crumb(place: .heavy, title: "Tổng quan")]
        entries = []
        marked = []
        picks = []
        selected = []
        refresh()
        ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                if !refreshing { refresh() }
            }
        }
        Task {
            await s.run()
            guard scan === s else { return }   // superseded by a newer scan
            ticker?.cancel()
            seconds = Date().timeIntervalSince(started)
            scanning = false
            finished = true
            dataUsed = DiskScan.volumeUsed(DiskScan.root)
            swapUsed = DiskScan.volumeUsed("/System/Volumes/VM")
            findPicks(resetSelection: true)
            refresh()
        }
    }

    var canRescan: Bool { finished && !scanning && !rescanning && !deleting && !measuring }

    /// Reads again only what this page (or one row) shows, after changes made outside the app.
    func rescan(_ e: Entry? = nil, app: AppState) {
        guard let scan, canRescan else { return }
        let place = e == nil ? stack.last?.place : e?.open?.place
        if case .heavy? = place { return start(fullDisk: app.hasFullDisk) }
        rescanning = true
        Task {
            await offPool {
                switch place {
                case .folder(let n)?: scan.rescan(n)
                case .group(let id)?: for r in scan.groupRoots(id) { scan.rescan(r.node) }
                default: break
                }
            }
            guard scan === self.scan else { return }
            rescanning = false
            changed(app)
        }
    }

    /// Drops rows whose file or folder was deleted elsewhere. Cheap enough to run whenever the app is activated.
    func forgetMissing(app: AppState) {
        guard let scan, canRescan else { return }
        let rows = entries + picks.flatMap(\.items)
        Task {
            let gone = await offPool { rows.filter { e in
                guard let u = e.url, e.node != nil || e.parent != nil else { return false }
                var st = stat()
                return lstat(u.path, &st) != 0 && errno == ENOENT
            } }
            guard !gone.isEmpty, canRescan, scan === self.scan else { return }
            var seen = Set<String>()
            for e in gone where seen.insert(e.url!.path).inserted { forget(e, scan) }
            changed(app)
        }
    }

    private func forget(_ e: Entry, _ scan: DiskScan, toTrash: Bool = false) {
        guard let n = e.node ?? e.parent else { return }
        if toTrash { scan.movedToTrash(folder: e.node, parent: n, bytes: e.node.map(scan.size) ?? e.size) }
        else { scan.removed(folder: e.node, parent: n, bytes: e.size) }
    }

    private func changed(_ app: AppState) {
        dataUsed = DiskScan.volumeUsed(DiskScan.root)
        swapUsed = DiskScan.volumeUsed("/System/Volumes/VM")
        // The folder being shown may be gone
        while stack.count > 1, case .folder(let n) = stack.last!.place, let u = scan?.url(n), access(u.path, F_OK) != 0 { stack.removeLast() }
        refresh()
        findPicks(resetSelection: false)
        app.refreshDisk()
    }

    // MARK: Navigation

    func showHeavy() { go([Crumb(place: .heavy, title: "Tổng quan")]) }
    func showFolder(_ path: String, title: String) {
        guard let n = scan?.find(path) else { return }
        go([Crumb(place: .folder(n), title: title)])
    }
    func open(_ c: Crumb) { go(stack + [c]) }
    func pop(to index: Int) { go(Array(stack.prefix(index + 1))) }
    func back() { if stack.count > 1 { go(stack.dropLast()) } }

    private func go(_ s: [Crumb]) {
        stack = s
        marked = []
        entries = []
        refresh()
    }

    // MARK: Rows

    func refresh() {
        guard let scan, let place = stack.last?.place else { return }
        stats = scan.stats
        if scanning { seconds = Date().timeIntervalSince(started) }
        generation += 1
        refreshing = true
        let gen = generation, live = scanning, used = dataUsed
        Task {
            let rows = await offPool { Self.rows(scan, place, live: live, dataUsed: used) }
            // Live ticks may overtake each other; only the newest request wins
            guard gen == generation else { return }
            refreshing = false
            if live { entries = rows } else { withAnimation(.snappy) { entries = rows } }
        }
    }

    nonisolated private static func rows(_ s: DiskScan, _ place: Place, live: Bool, dataUsed: Int64) -> [Entry] {
        var out: [Entry]
        switch place {
        case .heavy: out = heavyRows(s, live: live, dataUsed: dataUsed)
        case .group(let id): out = id == simulatorGroup && !live ? simulatorRows(s) : s.groupRoots(id).map { spotRow(s, $0) }
        case .folder(let n):
            out = s.children(n).map { k in
                let url = s.url(k), name = s.name(k)
                return Entry(id: "d\(k)", title: name, size: s.size(k), url: url, open: Crumb(place: .folder(k), title: name),
                             node: k, locked: s.denied(k))
            }
            if !live {
                let dir = s.url(n)
                out += s.files(n).filter { $0.name != ".DS_Store" }.map { f in
                    Entry(id: "f" + f.name, title: f.name,
                          subtitle: f.size < f.alloc ? "Dùng chung dữ liệu" : nil,
                          size: f.size, url: dir.appendingPathComponent(f.name), parent: n)
                }
            }
        }
        out.sort { ($0.size, $1.title) > ($1.size, $0.title) }
        if !live { advise(&out) }
        if out.count > maxRows {
            let rest = out[maxRows...].reduce(Int64(0)) { $0 + $1.size }
            let n = out.count - maxRows
            out = Array(out.prefix(maxRows))
            out.append(Entry(id: "rest", title: "\(n) mục khác", size: rest, icon: "ellipsis", colors: [.gray, .secondary]))
        }
        return out
    }

    nonisolated private static let simulatorGroup: UInt8 = 6

    /// Fills in advice and the way to delete for rows that do not know theirs yet.
    nonisolated private static func advise(_ rows: inout [Entry]) {
        let inUse = InUse()
        let todo = rows.indices.prefix(maxRows).filter {
            rows[$0].removal == nil && rows[$0].advice == nil && rows[$0].url != nil && (rows[$0].node != nil || rows[$0].parent != nil)
        }
        let found = Collector<(Int, Advice?, Removal?)>()
        let input = rows
        DispatchQueue.concurrentPerform(iterations: todo.count) { j in
            let e = input[todo[j]]
            let r = Advisor.advise(e.url!, isFolder: e.node != nil, inUse: inUse)
            found.add((todo[j], r.advice, r.removal))
        }
        for (i, advice, removal) in found.all {
            rows[i].advice = advice
            rows[i].removal = removal
            if let url = rows[i].url, url.path.contains("DeviceSupport/"), let real = Simulators.realDevice(url.lastPathComponent) {
                rows[i].subtitle = real
            }
        }
    }

    /// Simulator runtimes and virtual devices by their real names instead of UUID folders.
    nonisolated static func simulatorRows(_ s: DiskScan, _ known: (devices: [Simulators.Device], runtimes: [Simulators.Runtime])? = nil) -> [Entry] {
        let (devices, runtimes) = known ?? Simulators.load()
        guard !devices.isEmpty || !runtimes.isEmpty else { return s.groupRoots(simulatorGroup).map { spotRow(s, $0) } }
        var out: [Entry] = []
        var counted: Int64 = 0
        func size(_ d: Simulators.Device) -> Int64 { s.find(d.path).map(s.size) ?? 0 }
        let tiny: Int64 = 100_000_000

        for r in runtimes {
            let node = r.asset.flatMap(s.find)
            let bytes = node.map(s.size) ?? r.size
            counted += bytes
            let mine = devices.filter { $0.runtimeID == r.runtimeID }
            let used = mine.filter { size($0) >= tiny }
            let last = ([r.lastUsed] + used.map(\.lastUsed)).compactMap { $0 }.max()
            let advice: Advice
            if mine.contains(where: \.booted) { advice = .keep("Đang chạy") }
            else if used.isEmpty && r.lastUsed == nil { advice = .delete("Chưa từng dùng") }
            else if let last, Date().timeIntervalSince(last) < 60 * 86_400 { advice = .keep("\(used.count) máy giả lập đang dùng") }
            else { advice = .consider("\(used.count) máy giả lập đang dùng") }
            out.append(Entry(id: "rt" + r.id, title: r.name, subtitle: "Hệ điều hành", size: bytes,
                             url: r.asset.map { URL(fileURLWithPath: $0) }, icon: "gearshape.fill", colors: [.gray, .blue], node: node,
                             advice: advice, removal: mine.contains(where: \.booted) ? nil : .simRuntime(r.id)))
        }
        for d in devices where size(d) >= tiny {
            guard let node = s.find(d.path) else { continue }
            counted += s.size(node)
            let days = d.lastUsed.map { Date().timeIntervalSince($0) / 86_400 }
            let when = d.lastUsed.map { "Dùng lần cuối \(Advisor.ago($0))" } ?? "Không rõ lần dùng cuối"
            let advice: Advice = d.booted ? .keep("Đang chạy")
                : (days ?? 999) > 60 ? .delete(when)
                : .consider(when)
            let apps = d.apps.isEmpty ? "Chưa cài ứng dụng" : d.apps.prefix(4).joined(separator: ", ") + (d.apps.count > 4 ? "…" : "")
            out.append(Entry(id: "sim" + d.udid, title: "\(d.name) · \(d.runtime)", subtitle: apps, size: s.size(node),
                             url: URL(fileURLWithPath: d.path), icon: d.name.hasPrefix("iPad") ? "ipad" : "iphone.gen3", colors: [.blue, .indigo],
                             open: Crumb(place: .folder(node), title: d.name), node: node,
                             advice: advice, removal: d.booted ? nil : .simDevice(d.udid)))
        }
        let cache = s.find("/Library/Developer/CoreSimulator/Caches").map(s.size) ?? 0
        if cache > tiny {
            counted += cache
            out.append(Entry(id: "simcache", title: "Cache máy giả lập", size: cache, icon: "bolt.fill", colors: [.orange, .yellow],
                             advice: .keep("macOS tự quản lý")))
        }
        let empty = devices.filter { size($0) < tiny }.count
        out.append(Entry(id: "simrest", title: "\(empty) máy giả lập chưa có dữ liệu", size: max(0, s.groupSize(simulatorGroup) - counted),
                         icon: "ellipsis", colors: [.gray, .secondary], advice: .keep("Không đáng kể")))
        return out
    }

    nonisolated private static func spotRow(_ s: DiskScan, _ spot: cs_spot) -> Entry {
        let url = s.url(spot.node)
        let parent = url.deletingLastPathComponent().path.replacingOccurrences(of: Scanner.home.path, with: "~")
        return Entry(id: "d\(spot.node)", title: url.lastPathComponent, subtitle: parent,
                     size: spot.own, url: url, open: Crumb(place: .folder(spot.node), title: url.lastPathComponent),
                     node: spot.node, locked: s.denied(spot.node))
    }

    /// Groups + big folders outside them + system volumes + what could not be read = all used space.
    nonisolated private static func heavyRows(_ s: DiskScan, live: Bool, dataUsed: Int64) -> [Entry] {
        var out = HeavyGroup.all.compactMap { g -> Entry? in
            let size = s.groupSize(g.id)
            guard size > 0 else { return nil }
            return Entry(id: "g\(g.id)", title: g.title, subtitle: g.subtitle, size: size, icon: g.icon, colors: g.colors,
                         open: Crumb(place: .group(g.id), title: g.title), busy: live && !s.groupDone(g.id),
                         advice: Advisor.group(g.id))
        }
        var rest = s.groupSize(0)
        if !live {
            let spots = s.hotspots(min: spotMin)
            out += spots.map { spotRow(s, $0) }
            rest -= spots.reduce(0) { $0 + $1.own }
        }
        out.append(Entry(id: "other", title: live ? "Thư mục khác" : "Các thư mục nhỏ", subtitle: nil,
                         size: rest, icon: "folder.fill", colors: [.gray, .secondary], busy: live))

        let swap = DiskScan.volumeUsed("/System/Volumes/VM")
        out.append(Entry(id: "swap", title: "Dùng tạm thay RAM (swap)", size: swap, icon: "memorychip.fill", colors: [.pink, .red],
                         advice: .consider("Khởi động lại máy")))
        out.append(Entry(id: "macos", title: "macOS", subtitle: nil,
                         size: max(0, DiskScan.containerUsed() - DiskScan.volumeUsed(DiskScan.root) - swap),
                         icon: "apple.logo", colors: [.gray, .black], advice: .keep("Hệ thống")))
        if !live {
            let st = s.stats
            out.append(Entry(id: "unknown", title: "Không có quyền đọc", subtitle: s.fullDisk ? nil
                                                     : "Cần Full Disk Access",
                             size: max(0, dataUsed - st.bytes), icon: "lock.fill", colors: [.gray, .secondary]))
        }
        return out.filter { $0.size > 0 }
    }

    func canUnlock(_ e: Entry) -> Bool { e.id == "unknown" && finished && !measuring && !unlocked && stats.denied > 0 }

    func unlock() {
        guard let scan, !measuring else { return }
        measuring = true
        Task {
            let ok = await offPool { scan.measureDenied() }
            measuring = false
            guard scan === self.scan else { return }
            unlocked = ok
            refresh()
        }
    }

    // MARK: Deleting


    /// Rows on this page that are both advised and possible to delete.
    var suggested: [Entry] { scanning ? [] : entries.filter { $0.advice?.level == .delete && $0.removal != nil } }

    func canDelete(_ e: Entry) -> Bool { !scanning && !deleting && e.removal != nil }

    func delete(_ wanted: [Entry], app: AppState) {
        guard let scan, !deleting, !scanning, !rescanning, !wanted.isEmpty else { return }
        // Something inside another item goes with it
        let paths = Set(wanted.compactMap { $0.url?.path })
        let items = wanted.filter { e in
            var u = e.url?.deletingLastPathComponent()
            while let p = u, p.path != "/" { if paths.contains(p.path) { return false }; u = p.deletingLastPathComponent() }
            return true
        }
        deleting = true
        let before = DiskScan.containerUsed()
        Task {
            let result = await offPool { () -> [(Entry, String?)] in
                var inUse = InUse(), taken = Date()
                return items.map { e in
                    if Date().timeIntervalSince(taken) > 2 { inUse = InUse(); taken = Date() }
                    return (e, Self.perform(e, inUse))
                }
            }
            let done = result.filter { $0.1 == nil }.map(\.0)
            trashed = done.filter { $0.removal == .trash }.reduce(0) { $0 + fullSize($1) }
            for e in done { forget(e, scan, toTrash: e.removal == .trash) }
            let ids = Set(done.map(\.id))
            withAnimation(.spring) {
                entries.removeAll { ids.contains($0.id) }
                for i in picks.indices { picks[i].items.removeAll { ids.contains($0.id) } }
                picks.removeAll { $0.items.isEmpty }
                selected.subtract(ids)
                marked.subtract(ids)
                toastID += 1
                freed = max(0, before - DiskScan.containerUsed())   // measured, not estimated
            }
            let failed = result.compactMap { r in r.1.map { "\(r.0.title): \($0)" } }
            if !failed.isEmpty { error = failed.prefix(4).joined(separator: "\n") + (failed.count > 4 ? "\n… và \(failed.count - 4) mục khác" : "") }
            deleting = false
            changed(app)
        }
    }

    /// Everything is checked again here: the page may be minutes old. Returns why it was not deleted.
    nonisolated private static func perform(_ e: Entry, _ inUse: InUse) -> String? {
        guard let how = e.removal else { return "không xóa được" }
        switch how {
        case .simDevice(let id): return Simulators.delete(device: id)
        case .simRuntime(let id): return Simulators.delete(runtime: id)
        case .trash, .permanent:
            guard let url = e.url else { return "không tìm thấy" }
            guard Advisor.advise(url, isFolder: e.node != nil, inUse: inUse).removal == how else { return "đang dùng" }
            do {
                if how == .permanent { try FileManager.default.removeItem(at: url) }
                else { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
                return nil
            } catch { return error.localizedDescription }
        }
    }
}

// MARK: - Memory

@MainActor
final class MemoryStore: ObservableObject {
    @Published var info = MemInfo()
    @Published var items: [MemItem] = []
    private var timer: Timer?
    private var busy = false
    private var listing = true

    /// Runs only while a page that shows it is on screen.
    /// `list`: also the per-process list, which only the RAM page shows.
    func start(list: Bool = true) {
        listing = list
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            Task { @MainActor in if NSApp.isOnScreen { self?.refresh() } }
        }
        timer?.tolerance = 1
    }
    func stop() { timer?.invalidate(); timer = nil }

    func refresh() {
        info = SystemInfo.memory()
        guard listing, !busy else { return }
        busy = true
        let apps = SystemInfo.runningApps()
        Task {
            items = await offPool { SystemInfo.usage(apps) }
            busy = false
        }
    }

    @Published private(set) var quitting: Set<String> = []
    @Published var stuck: MemItem?      // did not quit when asked

    /// Service names of the given items, for the confirmation.
    func services(_ list: [MemItem]) async -> [String: String] {
        let pids = list.compactMap { m in (m.app?.processIdentifier ?? m.pids.first).map { (m.id, $0) } }
        return await offPool {
            Dictionary(uniqueKeysWithValues: pids.compactMap { id, pid in SystemInfo.service(of: pid).map { (id, $0) } })
        }
    }

    func quit(_ m: MemItem, force: Bool = false) {
        guard let pid = m.app?.processIdentifier ?? m.pids.first, let start = SystemInfo.started(pid),
              m.started == nil || m.started == start else { return refresh() }   // gone, or the pid was reused
        let isApp = m.app?.activationPolicy == .regular
        quitting.insert(m.id)
        if isApp, let app = m.app { _ = force ? app.forceTerminate() : app.terminate() }
        Task {
            let gone = await offPool { () -> Bool in
                var patience = 8.0
                if !isApp {
                    let service = SystemInfo.service(of: pid)
                    if let service {
                        SystemInfo.stop(service: service)
                        patience = 25   // it may be shutting down a virtual machine with databases inside
                    }
                    // Helpers without a user interface ignore the polite request apps get
                    if force || service == nil, SystemInfo.started(pid) == start { kill(pid, force ? SIGKILL : SIGTERM) }
                }
                for _ in 0..<Int(patience * 4) {
                    if SystemInfo.started(pid) != start { return true }
                    usleep(250_000)
                }
                return false
            }
            quitting.remove(m.id)
            if !gone { stuck = m }
            refresh()
        }
    }
}

extension NSApplication {
    /// False when hidden, minimised or fully covered: nothing needs refreshing then.
    var isOnScreen: Bool { occlusionState.contains(.visible) && windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) } }
}
