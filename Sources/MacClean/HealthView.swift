import SwiftUI
import CScan

@MainActor
final class HealthStore: ObservableObject {
    struct Sample: Identifiable { let id: Int; let read, write: Double }   // bytes/s
    struct Talker: Identifiable { let name: String; let read, write: Double; var id: String { name } }

    @Published var samples: [Sample] = []
    @Published var talkers: [Talker] = []
    struct Eater: Identifiable { let name: String; let cores: Double; var id: String { name } }
    @Published var cores: [Double] = []       // load of each core, 0...1
    @Published var eaters: [Eater] = []
    var cpu: Double { cores.isEmpty ? 0 : cores.reduce(0, +) / Double(cores.count) }
    @Published var ssd: ch_ssd?
    @Published var battery: SystemInfo.Battery?
    @Published var thermal = ProcessInfo.ThermalState.nominal
    @Published var uptime: TimeInterval = 0
    @Published var writtenSinceBoot: Double = 0
    @Published var testing = false
    @Published var speed: (write: Double, read: Double)?

    static let window = 30
    private var loop: Task<Void, Never>?
    private var slowRead = Date.distantPast
    private var names: [pid_t: (start: UInt64, name: String)] = [:]

    static let step = 3.0       // seconds
    /// Samples only while the page is on screen.
    func start() {
        guard loop == nil else { return }
        loop = Task {
            var tick = samples.last.map { $0.id + 1 } ?? 0
            var last = await probe(), at = Date(), ticks = SystemInfo.coreTicks()
            while !Task.isCancelled {
                // Wear, battery and uptime change slowly and cost more to read
                if Date().timeIntervalSince(slowRead) > 60 { slowRead = Date(); await slow() }
                try? await Task.sleep(for: .seconds(samples.isEmpty ? 1 : Self.step), tolerance: .milliseconds(300))
                guard !Task.isCancelled else { return }
                // Covered or hidden: keep what is shown, do nothing until it can be seen again
                if !NSApp.isOnScreen, !samples.isEmpty { continue }
                let now = await probe(), t = Date(), c = SystemInfo.coreTicks()
                let dt = max(0.2, t.timeIntervalSince(at))
                // Kernel counters occasionally step backwards and wrap around; no drive does 100 GB/s
                func rate(_ a: UInt64, _ b: UInt64) -> Double {
                    let r = b > a ? Double(b - a) / dt : 0
                    return r < 100e9 ? r : 0
                }

                let s = Sample(id: tick, read: rate(last.read, now.read), write: rate(last.written, now.written))
                samples = (samples + [s]).suffix(Self.window)
                var by: [String: (Double, Double)] = [:], work: [String: Double] = [:]
                for (pid, p) in now.processes {
                    guard let o = last.processes[pid], o.name == p.name else { continue }
                    let r = rate(o.read, p.read), w = rate(o.written, p.written)
                    let used = (p.cpu - o.cpu) / dt
                    if used > 0.01 { work[p.name, default: 0] += used }
                    if r + w > 0 { by[p.name, default: (0, 0)].0 += r; by[p.name, default: (0, 0)].1 += w }
                }
                var list = by.map { Talker(name: $0.key, read: $0.value.0, write: $0.value.1) }
                // The rest is the system: mostly swapping when RAM runs short
                let rest = (max(0, s.read - list.reduce(0) { $0 + $1.read }), max(0, s.write - list.reduce(0) { $0 + $1.write }))
                list.append(Talker(name: "macOS", read: rest.0, write: rest.1))
                talkers = Array(list.filter { $0.read + $0.write > 50_000 }.sorted { $0.read + $0.write > $1.read + $1.write }.prefix(5))
                if c.count == ticks.count {
                    cores = zip(c, ticks).map { n, o in
                        let busy = Double(n.busy &- o.busy), idle = Double(n.idle &- o.idle)
                        return busy + idle > 0 ? busy / (busy + idle) : 0
                    }
                }
                // Processes that already ended, and other users', are part of the system's share
                let known = work.values.reduce(0, +), all = cores.reduce(0, +)
                if all - known > 0.1 { work["macOS", default: 0] += all - known }
                eaters = Array(work.map { Eater(name: $0.key, cores: $0.value) }.filter { $0.cores >= 0.05 }.sorted { $0.cores > $1.cores }.prefix(5))
                thermal = ProcessInfo.processInfo.thermalState
                writtenSinceBoot = Double(now.written)
                (last, at, ticks) = (now, t, c)
                tick += 1
            }
        }
    }
    func stop() { loop?.cancel(); loop = nil }

    private typealias Probe = (read: UInt64, written: UInt64, processes: [pid_t: SystemInfo.Use])
    private func probe() async -> Probe {
        let apps = SystemInfo.runningApps()
        var known = names
        let (result, updated) = await offPool { () -> (Probe, [pid_t: (start: UInt64, name: String)]) in
            var r: UInt64 = 0, w: UInt64 = 0
            _ = ch_disk_counters(&r, &w)
            let use = SystemInfo.processUse(apps, &known)
            return ((r, w, use), known)
        }
        names = updated
        return result
    }

    private func slow() async {
        let (s, b) = await offPool { () -> (ch_ssd?, SystemInfo.Battery?) in
            var s = ch_ssd()
            return (ch_read_ssd(&s) ? s : nil, SystemInfo.battery())
        }
        ssd = s; battery = b
        uptime = SystemInfo.uptime()
    }

    func testSpeed() {
        guard !testing else { return }
        testing = true
        Task {
            let r = await offPool { () -> (Double, Double) in
                var w = 0.0, r = 0.0
                ch_disk_speed(FileManager.default.temporaryDirectory.path, 1 << 30, &w, &r)
                return (w, r)
            }
            withAnimation(.spring) { speed = r.0 > 0 && r.1 > 0 ? (r.0, r.1) : nil }
            testing = false
        }
    }
}

struct HealthView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var memory: MemoryStore
    @EnvironmentObject var health: HealthStore

    private enum Level: Int { case good, warn, bad
        var color: Color { switch self { case .good: .green; case .warn: .orange; case .bad: .red } }
        var icon: String { switch self { case .good: "checkmark.circle.fill"; case .warn: "exclamationmark.circle.fill"; case .bad: "exclamationmark.triangle.fill" } }
    }
    private struct Item: Identifiable {
        let title, icon, value, note: String
        var fill: Double
        let level: Level
        var go: Section?
        var id: String { title }
    }

    private var items: [Item] {
        var out: [Item] = []
        let freePart = app.disk.total > 0 ? Double(app.disk.free) / Double(app.disk.total) : 1
        out.append(Item(title: "Ổ đĩa còn trống", icon: "internaldrive.fill", value: Fmt.bytes(app.disk.free),
                        note: freePart < 0.1 ? "Nên trống ít nhất 10%" : "Đủ dùng", fill: 1 - freePart, level: freePart < 0.04 ? .bad : freePart < 0.1 ? .warn : .good,
                        go: freePart < 0.1 ? .clean : nil))
        let m = memory.info, v = m.verdict
        out.append(Item(title: "RAM", icon: "memorychip.fill", value: v.text.replacingOccurrences(of: " RAM", with: ""), note: "\(Fmt.mem(m.used)) / \(Fmt.mem(m.total)) · dùng tạm ổ đĩa \(Fmt.mem(m.swap))",
                        fill: m.fraction, level: v.color == .red ? .bad : v.color == .orange ? .warn : .good, go: v.color == .green ? nil : .memory))
        if let s = health.ssd {
            let left = max(0, 100 - Int(s.percent_used)), fault = s.warning != 0 || s.media_errors > 0
            out.append(Item(title: "Tuổi thọ SSD còn lại", icon: "externaldrive.fill", value: fault ? "Lỗi" : "\(left)%",
                            note: fault ? "Sao lưu dữ liệu ngay" : "Đã ghi \(Fmt.bytes(s.bytes_written))",
                            fill: Double(left) / 100, level: fault || left < 10 ? .bad : left < 30 ? .warn : .good))
            let t = Int(s.temperature)
            out.append(Item(title: "Nhiệt độ SSD", icon: "thermometer.medium", value: "\(t)°C", note: t < 60 ? "Bình thường" : "Cao",
                            fill: Double(t) / 100, level: t >= 75 ? .bad : t >= 60 ? .warn : .good))
        }
        let hot: (String, String, Double, Level) = switch health.thermal {
        case .nominal: ("Bình thường", "Không giảm hiệu năng", 0.25, .good)
        case .fair: ("Hơi cao", "Không giảm hiệu năng", 0.5, .good)
        case .serious: ("Cao", "macOS đang giảm hiệu năng", 0.8, .warn)
        default: ("Rất cao", "Nên dừng các tác vụ nặng", 1, .bad)
        }
        out.append(Item(title: "Nhiệt độ máy", icon: "fanblades.fill", value: hot.0, note: hot.1, fill: hot.2, level: hot.3))
        if let b = health.battery {
            out.append(Item(title: "Dung lượng pin so với lúc mới", icon: "battery.75percent", value: "\(Int(b.health * 100))%", note: "\(b.cycles) lần sạc",
                            fill: b.health, level: b.health < 0.7 ? .bad : b.health < 0.8 ? .warn : .good))
        }
        let days = Int(health.uptime / 86_400)
        out.append(Item(title: "Chưa khởi động lại", icon: "power", value: days == 0 ? "Dưới 1 ngày" : "\(days) ngày",
                        note: days > 14 ? "Nên khởi động lại" : "Bình thường", fill: min(1, Double(days) / 30), level: days > 14 ? .warn : .good))
        return out
    }

    var body: some View {
        let items = items, bad = items.filter { $0.level != .good }
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                PageHeader(section: .health) {
                    let worst = Level(rawValue: items.map(\.level.rawValue).max() ?? 0) ?? .good
                    Label(bad.isEmpty ? "Tình trạng tốt" : "\(bad.count) cảnh báo", systemImage: worst.icon)
                        .font(.callout.weight(.semibold)).foregroundStyle(worst.color)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(worst.color.opacity(0.14)))
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 14) {
                    ForEach(items) { tile($0) }
                }
                cpuCard
                diskCard
            }
            .pagePadding()
        }
        .onAppear { health.start(); memory.start(list: false) }
        .onDisappear { health.stop(); memory.stop() }
    }

    private func tile(_ i: Item) -> some View {
        Button { if let s = i.go { app.section = s } } label: {
            VStack(spacing: 10) {
                Ring(progress: (i.fill * 50).rounded() / 50,   // small drifts are not worth an animation
                      colors: [i.level.color, i.level.color.opacity(0.6)], lineWidth: 9) {
                    Image(systemName: i.icon).font(.system(size: 24, weight: .semibold)).foregroundStyle(i.level.color)
                }
                .frame(width: 78, height: 78)
                VStack(spacing: 2) {
                    Text(i.value).font(.system(size: 19, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7)
                    Text(i.title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .card(padding: 14)
            .overlay(alignment: .topTrailing) {
                if i.level != .good { Image(systemName: i.level.icon).foregroundStyle(i.level.color).padding(12) }
            }
            .help(i.note)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func rate(_ b: Double) -> String { b < 1000 ? "–" : Fmt.bytes(b) + "/s" }

    /// One bar per core, and who keeps them busy.
    private var cpuCard: some View {
        let n = health.cores.count
        return HStack(alignment: .top, spacing: 28) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("CPU").font(.title3.bold())
                    Text("\(Int((health.cpu * 100).rounded()))%").font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(health.cpu > 0.85 ? .orange : .primary)
                    Text("\(n) nhân").foregroundStyle(.secondary)
                }
                HStack(alignment: .bottom, spacing: 6) {
                    ForEach(Array(health.cores.enumerated()), id: \.offset) { i, v in
                        GeometryReader { g in
                            VStack(spacing: 0) {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: 4).fill((v > 0.85 ? Color.orange : .green).gradient).frame(height: max(3, g.size.height * v))
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.06)))
                        .help("Nhân \(i + 1): \(Int((v * 100).rounded()))%")
                    }
                }
                .frame(height: 90)
            }
            .frame(maxWidth: .infinity)
            VStack(spacing: 9) {
                ForEach(health.eaters) { e in
                    HStack {
                        Text(e.name).lineLimit(1)
                        Spacer()
                        SizeBar(fraction: e.cores / Double(max(1, n)), colors: [.orange, .orange.opacity(0.6)]).frame(width: 90)
                        Text("\(Int((e.cores / Double(max(1, n)) * 100).rounded()))%").monospacedDigit().fontWeight(.semibold).frame(width: 46, alignment: .trailing)
                    }
                    .help(String(format: "Tương đương %.1f nhân", e.cores))
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, minHeight: 124, alignment: .top)
        }
        .overlay { if health.cores.isEmpty { ProgressView() } }
        .card(padding: 22)
    }

    private var diskCard: some View {
        let now = health.samples.last
        let peak = max(1_000_000, health.samples.flatMap { [$0.read, $0.write] }.max() ?? 0)
        return VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Tốc độ ổ đĩa").font(.title3.bold())
                Spacer()
                if let s = health.speed {
                    HStack(spacing: 12) {
                        Image(systemName: "trophy.fill").foregroundStyle(.yellow)
                        Label(Self.rate(s.read), systemImage: "arrow.down").foregroundStyle(.blue)
                        Label(Self.rate(s.write), systemImage: "arrow.up").foregroundStyle(.orange)
                    }
                    .font(.callout.bold().monospacedDigit())
                }
                Button { health.testSpeed() } label: {
                    HStack(spacing: 6) {
                        if health.testing { ProgressView().controlSize(.small) } else { Image(systemName: "gauge.with.dots.needle.67percent") }
                        Text(health.testing ? "Đang đo…" : "Đo tốc độ")
                    }
                }
                .disabled(health.testing || app.disk.free < 5_000_000_000)
                .help("Dùng tệp tạm 1 GB, tự xóa")
            }
            HStack(spacing: 20) {
                meter("Đọc", "arrow.down.circle.fill", .blue, now?.read ?? 0, health.samples.map(\.read), peak)
                meter("Ghi", "arrow.up.circle.fill", .orange, now?.write ?? 0, health.samples.map(\.write), peak)
            }
            Divider()
            VStack(spacing: 8) {
                ForEach(health.talkers) { t in
                    HStack {
                        Text(t.name).lineLimit(1)
                        Spacer()
                        Label(Self.rate(t.read), systemImage: "arrow.down").foregroundStyle(.blue).frame(width: 110, alignment: .trailing)
                        Label(Self.rate(t.write), systemImage: "arrow.up").foregroundStyle(.orange).frame(width: 110, alignment: .trailing)
                    }
                    .font(.callout.monospacedDigit())
                }
                if health.talkers.isEmpty { Text("Không có hoạt động").foregroundStyle(.secondary).frame(maxWidth: .infinity) }
            }
            .frame(minHeight: 130, alignment: .top)
            if health.uptime > 86_400, health.writtenSinceBoot > 0 {
                Label("\(Fmt.bytes(health.writtenSinceBoot / (health.uptime / 86_400))) ghi mỗi ngày", systemImage: "pencil.line")
                    .font(.callout).foregroundStyle(.secondary).help("Lượng ghi trung bình từ lần khởi động gần nhất")
            }
        }
        .card(padding: 22)
    }

    private func meter(_ title: String, _ icon: String, _ color: Color, _ value: Double, _ history: [Double], _ peak: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label(title, systemImage: icon).foregroundStyle(color)
                Spacer()
                Text(Self.rate(value)).font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit()
            }
            Spark(values: history, peak: peak, color: color).frame(height: 56)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Newest value on the right; both charts share one scale so they can be compared.
struct Spark: View {
    let values: [Double]
    let peak: Double
    let color: Color

    var body: some View {
        GeometryReader { g in
            let step = g.size.width / CGFloat(HealthStore.window - 1)
            let pts = values.enumerated().map { i, v in
                CGPoint(x: g.size.width - CGFloat(values.count - 1 - i) * step, y: g.size.height * (1 - min(1, v / peak)))
            }
            if let first = pts.first, let last = pts.last, pts.count > 1 {
                Path { p in
                    p.move(to: CGPoint(x: first.x, y: g.size.height))
                    pts.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: last.x, y: g.size.height))
                }
                .fill(color.opacity(0.18))
                Path { p in p.addLines(pts) }.stroke(color, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
