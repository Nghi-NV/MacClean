import SwiftUI

/// What the trash button of a big row offers: its deletable contents, the safe ones already ticked.
struct QuickDelete: Identifiable {
    let title: String
    let items: [ExplorerStore.Entry]
    var id: String { title }
}

struct QuickDeleteSheet: View {
    let quick: QuickDelete
    let onDelete: ([ExplorerStore.Entry]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var on: Set<String>
    private let safe, ask: [ExplorerStore.Entry]

    init(quick: QuickDelete, onDelete: @escaping ([ExplorerStore.Entry]) -> Void) {
        self.quick = quick
        self.onDelete = onDelete
        let sorted = quick.items.sorted { $0.size > $1.size }
        safe = sorted.filter { $0.advice?.level == .delete }
        ask = sorted.filter { $0.advice?.level != .delete }
        _on = State(initialValue: Set(safe.map(\.id)))
    }

    var body: some View {
        let chosen = quick.items.filter { on.contains($0.id) }
        let total = chosen.reduce(Int64(0)) { $0 + $1.size }
        let trash = chosen.filter { $0.removal == .trash }.reduce(Int64(0)) { $0 + $1.size }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(quick.title).font(.title2.bold())
                Spacer()
                Text(Fmt.bytes(total)).font(.system(size: 24, weight: .bold, design: .rounded)).foregroundStyle(.green)
                    .contentTransition(.numericText())
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    group("Nên xóa", .green, safe)
                    group("Cân nhắc", .orange, ask)
                }
            }
            .frame(height: min(400, CGFloat(quick.items.count) * 38 + (safe.isEmpty || ask.isEmpty ? 44 : 88)))
            HStack(spacing: 14) {
                if total > trash { Label("Xóa vĩnh viễn \(Fmt.bytes(total - trash))", systemImage: "trash.fill") }
                if trash > 0 { Label("Vào Thùng rác \(Fmt.bytes(trash))", systemImage: "arrow.uturn.backward") }
                Spacer()
                Button("Hủy", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Xóa \(chosen.count) mục", role: .destructive) { dismiss(); onDelete(chosen) }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(chosen.isEmpty)
            }
            .font(.callout).foregroundStyle(.secondary)
        }
        .padding(22)
        .frame(width: 600)
        .animation(.snappy, value: total)
    }

    @ViewBuilder private func group(_ title: String, _ tint: Color, _ items: [ExplorerStore.Entry]) -> some View {
        if !items.isEmpty {
            let ids = Set(items.map(\.id)), n = ids.intersection(on).count
            Button { if n == ids.count { on.subtract(ids) } else { on.formUnion(ids) } } label: {
                HStack(spacing: 10) {
                    Check(state: n == 0 ? .off : n == ids.count ? .on : .some, tint: tint)
                    Text(title).font(.headline)
                    Spacer()
                    Text(Fmt.bytes(items.reduce(0) { $0 + $1.size })).font(.headline.monospacedDigit()).foregroundStyle(tint)
                }
                .padding(.horizontal, 10).frame(height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ForEach(items) { e in
                PickItemRow(entry: e, tint: tint, on: on.contains(e.id)) {
                    if on.contains(e.id) { on.remove(e.id) } else { on.insert(e.id) }
                }
                .padding(.leading, 20)
            }
        }
    }
}

/// Result of the last deletion, on whichever page it was started.
struct FreedToast: View {
    @EnvironmentObject var ex: ExplorerStore

    var body: some View {
        if let freed = ex.freed {
            Label(ex.trashed > freed ? "Đã chuyển \(Fmt.bytes(ex.trashed)) vào Thùng rác"
                    : freed > 0 ? "Đã giải phóng \(Fmt.bytes(freed))" : "Đã xóa",
                  systemImage: ex.trashed > freed ? "trash.fill" : "checkmark.seal.fill")
                .font(.headline).foregroundStyle(.white)
                .padding(.horizontal, 20).padding(.vertical, 12)
                .background(Capsule().fill(LinearGradient(colors: [.green, .mint], startPoint: .leading, endPoint: .trailing)))
                .shadow(color: .green.opacity(0.4), radius: 12, y: 4)
                .padding(.top, Metrics.top)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: ex.toastID) {
                    try? await Task.sleep(for: .seconds(4))
                    withAnimation(.spring) { ex.freed = nil }
                }
        }
    }
}
