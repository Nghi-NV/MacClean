import SwiftUI

struct MemoryView: View {
    @EnvironmentObject var memory: MemoryStore
    @State private var pending: [MemItem] = []
    @State private var services: [String: String] = [:]
    @State private var all = false

    private var suggested: [MemItem] { memory.items.filter { $0.advice?.level == .delete } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                PageHeader(section: .memory) {
                    let v = memory.info.verdict
                    Label(v.text, systemImage: v.icon)
                        .font(.callout.weight(.semibold)).foregroundStyle(v.color)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(v.color.opacity(0.14)))
                }
                tanks
                list
            }
            .pagePadding()
        }
        .onAppear { memory.start() }
        .onDisappear { memory.stop() }
        .alert(pending.count == 1 ? "Thoát \(pending[0].name)?" : "Thoát \(pending.count) mục?",
               isPresented: Binding(get: { !pending.isEmpty }, set: { if !$0 { pending = [] } })) {
            Button("Hủy", role: .cancel) {}
            Button("Thoát", role: .destructive) { pending.forEach { memory.quit($0) } }
        } message: { Text(confirmMessage) }
        .alert("\(memory.stuck?.name ?? "") chưa thoát", isPresented: Binding(get: { memory.stuck != nil }, set: { if !$0 { memory.stuck = nil } })) {
            Button("Để sau", role: .cancel) {}
            Button("Buộc thoát", role: .destructive) { if let m = memory.stuck { memory.quit(m, force: true) } }
        } message: { Text("Có thể ứng dụng đang chờ bạn lưu dữ liệu.") }
    }

    private var confirmMessage: String {
        var lines: [String] = []
        if pending.count > 1 {
            lines += pending.prefix(6).map { "• \($0.name) (\(Fmt.mem($0.bytes)))" }
        }
        lines.append("Dữ liệu chưa lưu sẽ bị mất.")
        if !services.isEmpty {
            let names = services.values.sorted().joined(separator: ", ")
            lines.append("Dịch vụ nền: \(names). Tự chạy lại khi đăng nhập lần sau.")
        }
        return lines.joined(separator: "\n")
    }

    private func ask(_ list: [MemItem]) {
        Task {
            services = await memory.services(list)
            pending = list
        }
    }

    private var tanks: some View {
        let i = memory.info, spills = i.swap > 1_000_000_000
        return VStack(spacing: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Tổng đang dùng").font(.headline).foregroundStyle(.secondary)
                Text(Fmt.mem(i.demand)).font(.system(size: 34, weight: .heavy, design: .rounded)).monospacedDigit()
                    .foregroundStyle(i.verdict.color)
                Text("/ \(Fmt.mem(i.total)) RAM").font(.title3).foregroundStyle(.secondary)
                Spacer()
                Text("\(Int((Double(i.demand) / Double(max(1, i.total)) * 100).rounded()))%")
                    .font(.system(size: 22, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(i.verdict.color)
            }
            .help("Trong RAM \(Fmt.mem(i.used)) + trên ổ đĩa \(Fmt.mem(i.swap))")
            vessels(i, spills)
        }
        .card(padding: 22)
    }

    private func vessels(_ i: MemInfo, _ spills: Bool) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Tank(level: i.fraction, color: i.verdict.color == .green ? .green : .orange, icon: "memorychip.fill",
                 value: Fmt.mem(i.used), caption: "Trong RAM")
                .help("Ứng dụng \(Fmt.mem(i.app)) · Hệ thống \(Fmt.mem(i.wired)) · Nén \(Fmt.mem(i.compressed)) · Bộ nhớ đệm \(Fmt.mem(i.cached))")
            if spills {
                Overflow()
                Tank(level: Double(i.swap) / Double(max(i.total * 2, i.swap * 5 / 4)), color: .red, icon: "internaldrive.fill",
                     value: Fmt.mem(i.swap), caption: "Phần thiếu, đang dùng tạm ổ đĩa")
                    .help("Swap. Ổ đĩa chậm hơn RAM nhiều lần nên máy sẽ chậm.")
            }
        }
    }

    private var list: some View {
        let top = max(1, memory.items.first?.bytes ?? 1)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Text("Đang dùng nhiều RAM").font(.title3.bold())
                legend("Trong RAM", 1)
                legend("Nén hoặc trên ổ đĩa", 0.35)
                Spacer()
                if !suggested.isEmpty {
                    Button { ask(suggested) } label: {
                        Label("Thoát \(suggested.count) mục · \(Fmt.mem(suggested.reduce(0) { $0 + $1.bytes }))", systemImage: "bolt.fill")
                            .font(.callout.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 14).padding(.vertical, 7).background(Capsule().fill(.green.gradient))
                    }
                    .buttonStyle(.plain)
                }
            }
            VStack(spacing: 2) {
                ForEach(memory.items.prefix(all ? 60 : 10)) { m in
                    MemRow(item: m, top: top, busy: memory.quitting.contains(m.id), onQuit: { ask([m]) }, onForce: { memory.quit(m, force: true) })
                }
                if memory.items.count > 10 {
                    Button { withAnimation(.snappy) { all.toggle() } } label: {
                        Image(systemName: all ? "chevron.up" : "chevron.down").frame(maxWidth: .infinity).padding(.vertical, 8).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .card(padding: 6)
        }
    }

    private func legend(_ t: String, _ o: Double) -> some View {
        HStack(spacing: 5) {
            Circle().fill(Color.orange.opacity(o)).frame(width: 9, height: 9)
            Text(t).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct MemRow: View {
    let item: MemItem
    let top: Int64
    var busy = false
    let onQuit: () -> Void
    let onForce: () -> Void
    @State private var hover = false

    private var asleep: Bool { item.app == nil && item.asleep > 0.9 }
    private var canQuit: Bool { item.app != nil || item.advice?.level != .keep }

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let icon = item.app?.icon { Image(nsImage: icon).resizable() }
                else { IconTile(symbol: "terminal.fill", colors: [.gray, .black], size: 30) }
            }
            .frame(width: 34, height: 34)
            .overlay(alignment: .bottomTrailing) {
                if asleep {
                    Image(systemName: "moon.zzz.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .padding(4).background(Circle().fill(.indigo)).offset(x: 5, y: 5)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(item.name).fontWeight(.medium).lineLimit(1)
                    if let f = item.folder {
                        Label(f, systemImage: "folder").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if item.advice?.level == .delete {
                        Label("Nên thoát", systemImage: "checkmark").font(.caption2.weight(.bold)).foregroundStyle(.green)
                            .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(Color.green.opacity(0.15)))
                    }
                }
                GeometryReader { g in
                    let w = g.size.width * Double(item.bytes) / Double(top), inRAM = w * (1 - item.asleep)
                    HStack(spacing: 0) {
                        Rectangle().fill(Color.orange).frame(width: max(2, inRAM))
                        Rectangle().fill(Color.orange.opacity(0.35)).frame(width: max(0, w - inRAM))
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 8)
            }
            Text(Fmt.mem(item.bytes)).font(.system(size: 14, weight: .bold, design: .rounded)).monospacedDigit()
                .frame(width: 84, alignment: .trailing)
            IconButton(symbol: "xmark", help: "Thoát", tint: .red, action: onQuit)
                .opacity(canQuit && !busy ? 1 : 0).disabled(!canQuit || busy)
                .overlay { if busy { ProgressView().controlSize(.small) } }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10).fill(hover ? Color.primary.opacity(0.05) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .help([item.detail, item.advice?.reason].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
        .contextMenu {
            if canQuit { Button("Thoát", action: onQuit); Button("Buộc thoát", role: .destructive, action: onForce) }
        }
    }
}
