import SwiftUI

/// The main page. Answers three questions at a glance: how much can I get back, where do I click,
/// and will I lose anything?
struct CleanView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var ex: ExplorerStore
    @State private var confirm = false
    @State private var open: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                PageHeader(section: .clean) {
                    if ex.hasScan {
                        IconButton(symbol: "arrow.clockwise", help: "Quét lại toàn ổ", tint: .purple) { ex.start(fullDisk: app.hasFullDisk) }
                            .disabled(ex.scanning || ex.deleting)
                    }
                }
                if !app.hasFullDisk { FullDiskBanner() }

                if !ex.hasScan { startCard }
                else if ex.scanning || (ex.picks.isEmpty && ex.picking) { scanningCard }
                else {
                    hero
                    if !ex.safePicks.isEmpty { list("Nên xóa", .green, "checkmark.circle.fill", ex.safePicks) }
                    if !ex.askPicks.isEmpty { list("Cân nhắc", .orange, "hand.point.up.left.fill", ex.askPicks) }
                    swapTip
                }
            }
            .pagePadding()
        }
        .overlay(alignment: .top) { freedToast }
        // Without Full Disk Access a scan can trigger privacy prompts, so wait for the user
        .onAppear { if app.hasFullDisk, !ex.hasScan { ex.start(fullDisk: true) } }
        .alert("Xóa \(Fmt.bytes(selectedSize))?", isPresented: $confirm) {
            Button("Hủy", role: .cancel) {}
            Button("Xóa", role: .destructive) { ex.delete(ex.selectedItems, app: app) }
        } message: { Text(confirmText) }
        .alert("Chưa xóa được", isPresented: Binding(get: { ex.error != nil }, set: { if !$0 { ex.error = nil } })) {
            Button("OK") {}
        } message: { Text(ex.error ?? "") }
    }

    private var selectedSize: Int64 { ex.selectedSize }

    private var confirmText: String {
        let trash = ex.selectedItems.filter { $0.removal == .trash }.reduce(Int64(0)) { $0 + $1.size }
        var lines: [String] = []
        if selectedSize > trash { lines.append("🗑 Xóa vĩnh viễn: \(Fmt.bytes(selectedSize - trash))") }
        if trash > 0 { lines.append("↩︎ Vào Thùng rác: \(Fmt.bytes(trash))") }
        let asked = ex.askPicks.filter { p in p.items.contains { ex.selected.contains($0.id) } }.map(\.title)
        if !asked.isEmpty { lines.append("⚠️ \(asked.joined(separator: ", "))") }
        return lines.joined(separator: "\n")
    }

    // MARK: Before and during the scan

    private var startCard: some View {
        VStack(spacing: 18) {
            ScanButton(busy: false) { ex.start(fullDisk: app.hasFullDisk) }
            Text("Trống \(Fmt.bytes(app.disk.free))").font(.title3.weight(.semibold))
        }
        .frame(maxWidth: .infinity, minHeight: 400)
        .card()
    }

    private var scanningCard: some View {
        HStack(spacing: 32) {
            Ring(progress: ex.scanning ? ex.progress : 1, colors: [.purple, .pink]) {
                VStack(spacing: 2) {
                    Text("\(Int((ex.scanning ? ex.progress : 1) * 100))%").font(.system(size: 34, weight: .bold, design: .rounded)).contentTransition(.numericText())
                    Text(ex.scanning ? "\(Int(ex.seconds)) giây" : "Đang phân tích").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 170, height: 170)
            VStack(alignment: .leading, spacing: 12) {
                Text("Chiếm nhiều dung lượng nhất").font(.headline)
                let top = ex.stack.last?.place == .heavy ? Array(ex.entries.filter { $0.id.hasPrefix("g") }.prefix(5)) : []
                ForEach(top) { e in
                    HStack(spacing: 10) {
                        IconTile(symbol: e.icon ?? "folder.fill", colors: e.colors, size: 24)
                        Text(e.title)
                        Spacer()
                        Text(Fmt.bytes(e.size)).monospacedDigit().fontWeight(.semibold)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 220)
        .card(padding: 28)
    }

    // MARK: Result

    private var hero: some View {
        VStack(spacing: 18) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ex.picks.isEmpty ? "Không có gì cần dọn" : "Giải phóng").font(.headline).foregroundStyle(.secondary)
                    Text(Fmt.bytes(selectedSize)).font(.system(size: 52, weight: .heavy, design: .rounded))
                        .foregroundStyle(LinearGradient(colors: [.green, .mint], startPoint: .leading, endPoint: .trailing))
                        .contentTransition(.numericText())
                }
                Spacer()
                Button { confirm = true } label: {
                    HStack(spacing: 8) {
                        if ex.deleting { ProgressView().controlSize(.small).tint(.white) } else { Image(systemName: "sparkles") }
                        Text(ex.deleting ? "Đang xóa…" : "Dọn dẹp")
                    }
                    .font(.title3.bold()).padding(.horizontal, 10).padding(.vertical, 4)
                }
                .buttonStyle(GradientButtonStyle(colors: [.green, .teal]))
                .disabled(selectedSize == 0 || ex.deleting || ex.rescanning)
            }
            DiskBar(total: app.disk.total, free: app.disk.free, safe: ex.safeSize, ask: ex.askSize)
        }
        .animation(.snappy, value: selectedSize)
        .card(padding: 26)
    }

    private func list(_ title: String, _ color: Color, _ icon: String, _ picks: [Pick]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(color)
                Text(title).font(.title3.bold())
                Spacer()
                Text(Fmt.bytes(picks.reduce(0) { $0 + $1.size })).font(.title3.bold().monospacedDigit()).foregroundStyle(color)
            }
            VStack(spacing: 0) {
                ForEach(Array(picks.enumerated()), id: \.element.id) { i, p in
                    if i > 0 { Divider().padding(.leading, 56) }
                    PickRow(pick: p, tint: color, expanded: open.contains(p.id)) {
                        withAnimation(.snappy) { if open.contains(p.id) { open.remove(p.id) } else { open.insert(p.id) } }
                    }
                }
            }
            .card(padding: 6)
        }
    }

    @ViewBuilder private var swapTip: some View {
        let swap = ex.entries.first { $0.id == "swap" }?.size ?? 0
        if swap > 8_000_000_000 {
            HStack(spacing: 12) {
                IconTile(symbol: "arrow.counterclockwise", colors: [.pink, .red], size: 32)
                Text("Khởi động lại máy")
                Spacer()
                Text("+\(Fmt.bytes(swap))").font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(.green)
            }
            .card(padding: 14)
        }
    }

    @ViewBuilder private var freedToast: some View {
        if let freed = ex.freed {
            Label(freed > 0 ? "Đã giải phóng \(Fmt.bytes(freed))" : "Đã xóa", systemImage: "checkmark.seal.fill")
                .font(.headline).foregroundStyle(.white)
                .padding(.horizontal, 20).padding(.vertical, 12)
                .background(Capsule().fill(LinearGradient(colors: [.green, .mint], startPoint: .leading, endPoint: .trailing)))
                .shadow(color: .green.opacity(0.4), radius: 12, y: 4)
                .padding(.top, Metrics.top)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task {
                    try? await Task.sleep(for: .seconds(4))
                    withAnimation(.spring) { ex.freed = nil }
                }
        }
    }
}

/// The whole disk in one bar: what can go, what might go, what stays, what is free.
struct DiskBar: View {
    let total, free, safe, ask: Int64

    var body: some View {
        let parts: [(String, Int64, AnyShapeStyle)] = [
            ("Nên xóa", safe, AnyShapeStyle(Color.green.gradient)),
            ("Cân nhắc", ask, AnyShapeStyle(Color.orange.gradient)),
            ("Đang dùng", max(0, total - free - safe - ask), AnyShapeStyle(Color.gray.opacity(0.55))),
            ("Trống", free, AnyShapeStyle(Color.primary.opacity(0.08))),
        ]
        VStack(spacing: 10) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.0) { p in
                        Rectangle().fill(p.2).frame(width: max(0, (g.size.width - 6) * Double(p.1) / Double(max(1, total))))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 18)
            HStack(spacing: 18) {
                ForEach(parts, id: \.0) { p in
                    HStack(spacing: 6) {
                        Circle().fill(p.2).frame(width: 9, height: 9)
                        Text(p.0).foregroundStyle(.secondary)
                        Text(Fmt.bytes(p.1)).fontWeight(.semibold).monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
            }
            .font(.callout)
        }
    }
}

struct PickRow: View {
    let pick: Pick
    let tint: Color
    let expanded: Bool
    let onExpand: () -> Void
    @EnvironmentObject var ex: ExplorerStore
    @State private var hover = false
    private static let shown = 60

    var body: some View {
        let on = pick.items.reduce(0) { $0 + (ex.selected.contains($1.id) ? 1 : 0) }
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { ex.toggle(pick) } label: { Check(state: on == 0 ? .off : on == pick.items.count ? .on : .some, tint: tint) }
                    .buttonStyle(.plain)
                HStack(spacing: 12) {
                    IconTile(symbol: pick.icon, colors: pick.colors, size: 32)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(pick.title).font(.system(size: 14, weight: .semibold))
                        SizeBar(fraction: Double(pick.size) / Double(max(1, ex.picks.map(\.size).max() ?? 1)), colors: [tint, tint.opacity(0.6)]).frame(width: 180)
                    }
                    Spacer()
                    Text(pick.hint).font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(Color.primary.opacity(0.06)))
                    Text(Fmt.bytes(pick.size)).font(.system(size: 15, weight: .bold, design: .rounded)).monospacedDigit().frame(width: 90, alignment: .trailing)
                    Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary).rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onExpand)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12).fill(hover ? Color.primary.opacity(0.04) : .clear))
            .onHover { hover = $0 }

            if expanded {
                LazyVStack(spacing: 0) {
                    ForEach(pick.items.prefix(Self.shown)) { e in PickItemRow(entry: e, tint: tint, on: ex.selected.contains(e.id)) { ex.toggle(e) } }
                    if pick.items.count > Self.shown {
                        Text("+\(pick.items.count - Self.shown) mục").font(.caption).foregroundStyle(.secondary).padding(8)
                    }
                }
                .padding(.leading, 44).padding(.bottom, 8)
            }
        }
    }
}

struct PickItemRow: View {
    let entry: ExplorerStore.Entry
    let tint: Color
    let on: Bool
    let onToggle: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            Check(state: on ? .on : .off, tint: tint, size: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title).lineLimit(1)
                Text([entry.subtitle, entry.advice?.reason].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if hover, let url = entry.url {
                IconButton(symbol: "magnifyingglass", help: "Hiện trong Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Text(Fmt.bytes(entry.size)).font(.callout.monospacedDigit()).frame(width: 90, alignment: .trailing)
        }
        .frame(height: 38)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 8).fill(hover ? Color.primary.opacity(0.05) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: onToggle)
        .help(entry.url?.path ?? entry.title)
    }
}

struct Check: View {
    enum State { case on, some, off }
    let state: State
    let tint: Color
    var size: CGFloat = 20

    var body: some View {
        Image(systemName: state == .on ? "checkmark.circle.fill" : state == .some ? "minus.circle.fill" : "circle")
            .font(.system(size: size))
            .foregroundStyle(state == .off ? Color.secondary.opacity(0.5) : tint)
            .contentTransition(.symbolEffect(.replace))
    }
}
