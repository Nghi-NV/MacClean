import SwiftUI
import Darwin
import IOKit

struct DiskInfo {
    var name = "Macintosh HD"
    var total: Int64 = 0
    var free: Int64 = 0
    var used: Int64 { total - free }
    var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

struct MemInfo {
    var total: Int64 = 0
    var app: Int64 = 0
    var wired: Int64 = 0
    var compressed: Int64 = 0
    var cached: Int64 = 0
    var swap: Int64 = 0       // pushed out to the disk because RAM ran out
    var pressure: Int32 = 1   // 1 normal, 2 warn, 4 critical
    var used: Int64 { app + wired + compressed }
    var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

/// An app with all its helpers, or one background process.
struct MemItem: Identifiable {
    let id: String
    let name: String
    var detail: String?
    var folder: String?         // project it works in
    var app: NSRunningApplication?
    var pids: [pid_t]
    var bytes: Int64 = 0        // everything it holds: RAM, compressed and swapped (Activity Monitor's "Memory")
    var resident: Int64 = 0     // the part actually in RAM now
    var started: Date?
    var advice: Advice?
    var asleep: Double { bytes > 0 ? max(0, 1 - Double(resident) / Double(bytes)) : 0 }
}

extension MemInfo {
    /// Everything in use: what is in RAM plus what had to go to the disk.
    var demand: Int64 { used + swap }

    /// What it means for the user, not what the kernel calls it.
    var verdict: (text: String, icon: String, color: Color) {
        if pressure == 4 { return ("Hết RAM", "exclamationmark.triangle.fill", .red) }
        if swap > total / 2 { return ("Thiếu RAM", "exclamationmark.triangle.fill", .red) }
        if pressure == 2 { return ("Sắp hết RAM", "exclamationmark.circle.fill", .orange) }
        return ("Đủ RAM", "checkmark.circle.fill", .green)
    }
}

enum SystemInfo {
    static func disk() -> DiskInfo {
        let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        return DiskInfo(name: v?.volumeName ?? "Macintosh HD", total: Int64(v?.volumeTotalCapacity ?? 0), free: v?.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    /// TCC-protected folder readable ⇒ Full Disk Access granted.
    static func hasFullDiskAccess() -> Bool {
        let fm = FileManager.default
        let probes = ["Library/Safari", "Library/Messages", "Library/Mail"].map { Scanner.home.appendingPathComponent($0).path }
        guard let probe = probes.first(where: { fm.fileExists(atPath: $0) }) else { return true }
        return (try? fm.contentsOfDirectory(atPath: probe)) != nil
    }

    static func memory() -> MemInfo {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        var info = MemInfo(total: Int64(ProcessInfo.processInfo.physicalMemory))
        guard r == KERN_SUCCESS else { return info }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let ps = Int64(pageSize)
        // Same formula as Activity Monitor's "Memory Used"
        info.app = (Int64(stats.internal_page_count) - Int64(stats.purgeable_count)) * ps
        info.wired = Int64(stats.wire_count) * ps
        info.compressed = Int64(stats.compressor_page_count) * ps
        info.cached = (Int64(stats.external_page_count) + Int64(stats.purgeable_count)) * ps

        var sw = xsw_usage()
        var swSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &sw, &swSize, nil, 0) == 0 { info.swap = Int64(sw.xsu_used) }

        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 { info.pressure = level }
        return info
    }

    struct Running { let app: NSRunningApplication; let prefix, name: String; let pid: pid_t }

    /// Main thread: NSWorkspace's list is only kept up to date there.
    static func runningApps() -> [Running] {
        NSWorkspace.shared.runningApplications.compactMap { a in
            guard a.activationPolicy != .prohibited, let b = a.bundleURL, a.processIdentifier != getpid() else { return nil }
            return Running(app: a, prefix: b.path + "/", name: a.localizedName ?? "?", pid: a.processIdentifier)
        }
    }

    /// Memory of apps (helpers included) and of this user's background processes, heaviest first.
    static func usage(_ apps: [Running]) -> [MemItem] {
        var items: [pid_t: MemItem] = [:]
        var loose: [MemItem] = []
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(n) + 64)
        let cnt = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var pathBuf = [CChar](repeating: 0, count: 4096)

        for pid in pids.prefix(Int(max(0, cnt))) where pid > 0 && pid != getpid() {
            guard let m = memory(of: pid), proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count)) > 0 else { continue }
            let path = String(cString: pathBuf)
            var owner = apps.first { path.hasPrefix($0.prefix) }
            // Safari's pages and other system services run on behalf of an app
            if owner == nil, path.hasPrefix("/System/"), let r = responsible(pid), r != pid { owner = apps.first { $0.pid == r } }
            if let owner {
                var it = items[owner.pid] ?? MemItem(id: "a\(owner.pid)", name: owner.name, app: owner.app, pids: [])
                it.pids.append(pid); it.bytes += m.footprint; it.resident += m.resident
                items[owner.pid] = it
            } else if m.footprint > 100_000_000 {
                loose.append(background(pid, path, m))
            }
        }
        return (items.values.filter { $0.bytes > 30_000_000 } + loose).sorted { $0.bytes > $1.bytes }
    }

    private static func background(_ pid: pid_t, _ path: String, _ m: (footprint: Int64, resident: Int64)) -> MemItem {
        var name = (path as NSString).lastPathComponent
        let system = path.hasPrefix("/System/") || path.hasPrefix("/usr/libexec/")
        // Updaters rename the running binary ("agy.1798….old", "versions/2.1.332")
        if path.contains("/claude/versions/") || name == "claude" { name = "Claude Code" }
        if name == "agy" || name.hasPrefix("agy.") { name = "Antigravity CLI" }
        let agent = ["Claude Code", "Antigravity CLI", "codex", "gemini"].contains(name)
        let started = started(pid)
        var v = proc_vnodepathinfo()
        let vs = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        var folder: String?
        if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, vs) == vs {
            let cwd = withUnsafeBytes(of: &v.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if cwd.count > 1 { folder = cwd.replacingOccurrences(of: Scanner.home.path, with: "~") }
        }
        var item = MemItem(id: "p\(pid)", name: name, pids: [pid], bytes: m.footprint, resident: m.resident, started: started)
        item.detail = [started.map { "Mở \(Advisor.ago($0))" }, system ? nil : folder].compactMap { $0 }.joined(separator: " · ")
        if !system, let folder, folder != "~" { item.folder = (folder as NSString).lastPathComponent }
        let old = started.map { Date().timeIntervalSince($0) > 86_400 } ?? false
        if system { item.advice = .keep("macOS") }
        else if agent { item.advice = .consider(old && item.asleep > 0.8 ? "Phiên AI không hoạt động" : "Phiên AI đang chạy") }
        else if m.footprint > 3_000_000_000, item.asleep > 0.95 { item.advice = .delete("Dùng RAM bất thường") }
        else if old, item.asleep > 0.8, m.footprint > 300_000_000 { item.advice = .delete("Không hoạt động") }
        else { item.advice = .consider("Chạy nền") }
        return item
    }

    /// The user's launchd service behind a process, or behind the one it works for (a virtual machine's host).
    /// launchd restarts such a process when it is merely killed.
    static func service(of pid: pid_t) -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["list"]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        let wanted = Set([pid, responsible(pid)].compactMap { $0 }.map(String.init))
        for line in text.split(separator: "\n") {
            let f = line.split(separator: "\t")
            guard f.count == 3, wanted.contains(String(f[0])) else { continue }
            let label = String(f[2])
            // "application.…" is just how launchd names ordinary apps
            if !label.hasPrefix("application."), !label.hasPrefix("com.apple.") { return label }
        }
        return nil
    }

    /// Stops a service until the next login.
    static func stop(service label: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["bootout", "gui/\(getuid())/\(label)"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil { p.waitUntilExit() }
    }

    static func started(_ pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
    }

    static func uptime() -> TimeInterval {
        var t = timeval(), size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &t, &size, nil, 0) == 0 else { return 0 }
        return Date().timeIntervalSince1970 - TimeInterval(t.tv_sec)
    }

    /// Busy and idle ticks of each core. 32-bit counters that wrap: compare with `&-`.
    static func coreTicks() -> [(busy: UInt32, idle: UInt32)] {
        var n: natural_t = 0, info: processor_info_array_t?, len: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &n, &info, &len) == KERN_SUCCESS, let info else { return [] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(len) * vm_size_t(MemoryLayout<integer_t>.stride)) }
        return (0..<Int(n)).map { c in
            func t(_ s: Int32) -> UInt32 { UInt32(bitPattern: info[c * Int(CPU_STATE_MAX) + Int(s)]) }
            return (t(CPU_STATE_USER) &+ t(CPU_STATE_SYSTEM) &+ t(CPU_STATE_NICE), t(CPU_STATE_IDLE))
        }
    }

    private static let tickSeconds: Double = {
        var t = mach_timebase_info()
        mach_timebase_info(&t)
        return Double(t.numer) / Double(t.denom) / 1e9
    }()

    struct Use { let name: String; let read, written: UInt64; let cpu: Double }   // cpu: seconds
    /// Disk traffic and CPU time so far of each of this user's processes, by app or process name.
    /// `names` remembers what each process is called between calls.
    static func processUse(_ apps: [Running], _ names: inout [pid_t: (start: UInt64, name: String)]) -> [pid_t: Use] {
        var seen: [pid_t: (start: UInt64, name: String)] = [:]
        defer { names = seen }
        var out: [pid_t: Use] = [:]
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [:] }
        var pids = [pid_t](repeating: 0, count: Int(n) + 64)
        let cnt = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var buf = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(Int(max(0, cnt))) where pid > 0 {
            var i = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &i) { p in
                p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard ok == 0 else { continue }
            let name: String
            if let known = names[pid], known.start == i.ri_proc_start_abstime { name = known.name } else {
                guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { continue }
                let path = String(cString: buf)
                name = apps.first { path.hasPrefix($0.prefix) }?.name
                    ?? (path.contains("/claude/versions/") ? "Claude Code" : (path as NSString).lastPathComponent)
            }
            seen[pid] = (i.ri_proc_start_abstime, name)
            out[pid] = Use(name: name, read: i.ri_diskio_bytesread, written: i.ri_diskio_byteswritten, cpu: Double(i.ri_user_time + i.ri_system_time) * tickSeconds)
        }
        return out
    }

    struct Battery { let health: Double; let cycles: Int; let charging: Bool }
    /// nil on desktops.
    static func battery() -> Battery? {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        func value(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(s, k as CFString, nil, 0)?.takeRetainedValue() }
        guard value("BatteryInstalled") as? Bool == true, let design = value("DesignCapacity") as? Double, design > 0,
              let full = (value("NominalChargeCapacity") ?? value("AppleRawMaxCapacity")) as? Double else { return nil }
        return Battery(health: min(1, full / design), cycles: value("CycleCount") as? Int ?? 0, charging: value("IsCharging") as? Bool ?? false)
    }

    /// nil for processes of other users.
    private static func memory(of pid: pid_t) -> (footprint: Int64, resident: Int64)? {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return ok == 0 ? (Int64(info.ri_phys_footprint), Int64(info.ri_resident_size)) : nil
    }

    private static let responsibleFn: (@convention(c) (pid_t) -> pid_t)? =
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid").map { unsafeBitCast($0, to: (@convention(c) (pid_t) -> pid_t).self) }
    private static func responsible(_ pid: pid_t) -> pid_t? {
        guard let r = responsibleFn?(pid), r > 0 else { return nil }
        return r
    }
}
