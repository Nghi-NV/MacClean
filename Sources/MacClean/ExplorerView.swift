import SwiftUI

struct ExplorerView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var ex: ExplorerStore
    @State private var pending: [ExplorerStore.Entry] = []
    @State private var quick: QuickDelete?

    private struct Root { let icon, help: String; let path: String? }
    private let roots = [
        Root(icon: "flame.fill", help: "Tổng quan", path: nil),
        Root(icon: "internaldrive.fill", help: "Ổ đĩa", path: "/"),
        Root(icon: "house.fill", help: "Thư mục chính", path: Scanner.home.path),
        Root(icon: "square.grid.2x2.fill", help: "Ứng dụng", path: "/Applications"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.gap) {
            PageHeader(section: .explorer) {
                HStack(spacing: 6) {
                    ForEach(roots, id: \.icon) { r in
                        let active = ex.stack.first?.title == r.help
                        Button {
                            if let p = r.path { ex.showFolder(p, title: r.help) } else { ex.showHeavy() }
                        } label: {
                            Image(systemName: r.icon)
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 34, height: 30)
                                .foregroundStyle(active ? .white : .secondary)
                                .background(RoundedRectangle(cornerRadius: 9)
                                    .fill(active ? AnyShapeStyle(LinearGradient(colors: Section.explorer.colors, startPoint: .top, endPoint: .bottom))
                                                 : AnyShapeStyle(Color.primary.opacity(0.06))))
                        }
                        .buttonStyle(.plain)
                        .help(r.help)
                    }
                }
            }

            if !app.hasFullDisk { FullDiskBanner() }

            breadcrumb

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Fmt.bytes(ex.total)).font(.system(size: 30, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                    if let c = ex.coverage {
                        let ok = c.excess < 5_000_000_000   // the disk keeps changing while we read it
                        Label(ok ? "\(Int(c.known * 100))%" : "+\(Fmt.bytes(c.excess))",
                              systemImage: ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(ok ? .green : .orange)
                            .help("Phần dung lượng đọc được. Dữ liệu dùng chung chỉ tính một lần.")
                    }
                    Spacer()
                    let marked = ex.markedItems, suggested = ex.suggested
                    if !marked.isEmpty {
                        IconButton(symbol: "xmark", help: "Bỏ chọn") { ex.marked = [] }
                        deleteButton(marked, .red) { pending = marked }
                    } else if !suggested.isEmpty {
                        deleteButton(suggested, .green) { pending = suggested }
                    } else if !ex.pageQuick.isEmpty {
                        let safe = ex.pageQuick.filter { $0.advice?.level == .delete }
                        deleteButton(safe.isEmpty ? ex.pageQuick : safe, safe.isEmpty ? .orange : .green) {
                            quick = QuickDelete(title: ex.stack.last?.title ?? "", items: ex.pageQuick)
                        }
                    }
                    if ex.scanning || ex.measuring || ex.deleting || ex.rescanning { ProgressView().controlSize(.small) }
                    if ex.scanning {
                        Text("\(Int(ex.progress * 100))%").font(.callout.bold().monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if ex.scanning { SizeBar(fraction: ex.progress, colors: Section.explorer.colors) }
            }
            .animation(.snappy, value: ex.total)

            ScrollView {
                map
                let markColumn = ex.entries.contains { $0.removal != nil }
                LazyVStack(spacing: 2) {
                    ForEach(ex.entries) { e in
                        EntryRow(entry: e, maxSize: ex.maxSize,
                                 onOpen: { if let c = e.open { ex.open(c) } },
                                 onRescan: ex.canRescan && e.open != nil ? { ex.rescan(e, app: app) } : nil,
                                 onDelete: ex.canDelete(e) ? { pending = [e] } : nil,
                                 inside: ex.quick[e.id],
                                 onQuick: { quick = QuickDelete(title: e.title, items: ex.quick[e.id] ?? []) },
                                 marked: ex.marked.contains(e.id),
                                 onMark: ex.canDelete(e) ? { ex.mark(e) } : nil,
                                 markColumn: markColumn,
                                 onUnlock: ex.canUnlock(e) ? { ex.unlock() } : nil)
                    }
                }
                .padding(6)
            }
            .card(padding: 4)
        }
        .pagePadding()
        .overlay(alignment: .top) { FreedToast() }
        .sheet(item: $quick) { q in QuickDeleteSheet(quick: q) { ex.delete($0, app: app) } }
        // Scanned only when the tab is opened, so launching the app touches no private folders
        .onAppear { if !ex.hasScan { ex.start(fullDisk: app.hasFullDisk) } }
        .alert(pending.count == 1 ? "Xóa \(pending[0].title)?" : "Xóa \(pending.count) mục?",
               isPresented: Binding(get: { !pending.isEmpty }, set: { if !$0 { pending = [] } })) {
            Button("Hủy", role: .cancel) {}
            Button("Xóa", role: .destructive) { ex.delete(pending, app: app) }
        } message: { Text(confirmText) }
        .alert("Chưa xóa được", isPresented: Binding(get: { ex.error != nil }, set: { if !$0 { ex.error = nil } })) {
            Button("OK") {}
        } message: { Text(ex.error ?? "") }
    }

    private func deleteButton(_ items: [ExplorerStore.Entry], _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("Xóa \(items.count) mục · \(Fmt.bytes(items.reduce(0) { $0 + ex.fullSize($1) }))", systemImage: "trash.fill")
                .font(.callout.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(Capsule().fill(tint.gradient))
        }
        .buttonStyle(.plain)
        .disabled(ex.deleting || ex.rescanning)
    }

    /// Tiles coloured by verdict: green can go, orange maybe, grey stays.
    private var map: some View {
        let top = Array(ex.entries.prefix(28))
        return VStack(spacing: 8) {
            Treemap(items: top, weight: { Double($0.size) }) { e, size in
                MapTile(entry: e, size: size) { if let c = e.open { ex.open(c) } }
                    .contextMenu {
                        if let c = e.open { Button("Mở") { ex.open(c) } }
                        if let url = e.url { Button("Hiện trong Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                        if ex.canDelete(e) { Button("Xóa…", role: .destructive) { pending = [e] } }
                        else if let q = ex.quick[e.id] { Button("Xóa…", role: .destructive) { quick = QuickDelete(title: e.title, items: q) } }
                    }
            }
            .frame(height: 250)
            HStack(spacing: 16) {
                ForEach([("Nên xóa", Color.green), ("Cân nhắc", .orange), ("Nên giữ", .gray), ("Khác", .blue)], id: \.0) { l in
                    HStack(spacing: 5) { RoundedRectangle(cornerRadius: 3).fill(l.1.gradient).frame(width: 11, height: 11); Text(l.0) }
                }
                Spacer()
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(8)
        .animation(.snappy, value: top.map(\.id))
    }

    private var confirmText: String {
        var lines = [Fmt.bytes(pending.reduce(0) { $0 + ex.fullSize($1) })]
        if pending.count == 1, let e = pending.first {
            if let a = e.advice { lines.append("\(a.title) · \(a.reason)") }
            if let url = e.url { lines.append(url.path) }
        } else {
            lines += pending.prefix(8).map { "• \($0.title) (\(Fmt.bytes(ex.fullSize($0))))" }
            if pending.count > 8 { lines.append("… và \(pending.count - 8) mục khác") }
        }
        var notes: [String] = []
        for n in pending.compactMap({ $0.removal?.note }) where !notes.contains(n) { notes.append(n) }
        return (lines + notes).joined(separator: "\n")
    }

    private var breadcrumb: some View {
        HStack(spacing: 4) {
            IconButton(symbol: "chevron.left", help: "Quay lại") { ex.back() }
                .disabled(ex.stack.count < 2)
                .opacity(ex.stack.count < 2 ? 0.4 : 1)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(ex.stack.enumerated()), id: \.offset) { i, c in
                        if i > 0 { Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary) }
                        Button { ex.pop(to: i) } label: {
                            Text(c.title)
                                .font(.callout.weight(i == ex.stack.count - 1 ? .semibold : .regular))
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Capsule().fill(i == ex.stack.count - 1 ? Color.orange.opacity(0.15) : .clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Button { ex.rescan(app: app) } label: {
                Label("Quét lại", systemImage: "arrow.clockwise")
                    .font(.callout.weight(.medium)).lineLimit(1)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(Color.orange.opacity(0.15)))
                    .foregroundStyle(.orange)
            }
            .buttonStyle(.plain)
            .disabled(!ex.canRescan)
            .opacity(ex.canRescan ? 1 : 0.4)
            .help(ex.stack.last?.place == .heavy ? "Quét lại ổ đĩa" : "Quét lại \(ex.stack.last?.title ?? "")")
        }
    }
}

struct MapTile: View {
    let entry: ExplorerStore.Entry
    let size: CGSize
    let onOpen: () -> Void
    @State private var hover = false

    var body: some View {
        let roomy = size.width > 84 && size.height > 58
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(entry.advice.tint.gradient.opacity(hover ? 1 : 0.8))
            .overlay {
                VStack(spacing: 3) {
                    if size.width > 26, size.height > 24 {
                        if let icon = entry.icon { Image(systemName: icon).font(.system(size: roomy ? 20 : 13, weight: .semibold)) }
                        else if let url = entry.url { FileIcon(url: url, size: roomy ? 26 : 16) }
                    }
                    if roomy {
                        Text(entry.title).font(.caption.weight(.semibold)).lineLimit(1)
                        Text(Fmt.bytes(entry.size)).font(.system(size: 13, weight: .bold, design: .rounded)).lineLimit(1)
                    }
                }
                .foregroundStyle(.white).shadow(color: .black.opacity(0.3), radius: 2).padding(4)
            }
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture(perform: onOpen)
            .help("\(entry.title) · \(Fmt.bytes(entry.size))" + (entry.advice.map { "\n\($0.title) · \($0.reason)" } ?? ""))
    }
}

struct EntryRow: View {
    let entry: ExplorerStore.Entry
    let maxSize: Int64
    let onOpen: () -> Void
    let onRescan: (() -> Void)?
    let onDelete: (() -> Void)?
    var inside: [ExplorerStore.Entry]?      // deletable contents, when the row itself has to stay
    var onQuick: () -> Void = {}
    var marked = false
    var onMark: (() -> Void)?
    var markColumn = false          // some row on this page can be ticked
    var onUnlock: (() -> Void)?
    @State private var hover = false

    private var tint: Color { entry.advice.tint }
    private var isGroup: Bool { entry.id.hasPrefix("g") }

    var body: some View {
        HStack(spacing: 12) {
            if markColumn {
                Button { onMark?() } label: { Check(state: marked ? .on : .off, tint: .red, size: 18) }
                    .buttonStyle(.plain).disabled(onMark == nil).opacity(onMark == nil ? 0 : 1)
            }
            if let icon = entry.icon { IconTile(symbol: icon, colors: entry.colors, size: 30) }
            else if let url = entry.url { FileIcon(url: url, size: 30) }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(entry.title).fontWeight(.medium).lineLimit(1)
                    if !isGroup, let note = entry.subtitle ?? entry.advice?.reason {
                        Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    if entry.locked { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.orange).help("Không có quyền đọc") }
                }
                SizeBar(fraction: Double(entry.size) / Double(maxSize), colors: [tint, tint.opacity(0.6)])
            }
            HStack(spacing: 6) {
                if entry.busy { ProgressView().controlSize(.mini) }
                Text(Fmt.bytes(entry.size)).font(.system(size: 14, weight: .bold, design: .rounded)).monospacedDigit()
            }
            .frame(width: 100, alignment: .trailing)
            Image(systemName: entry.advice?.icon ?? "circle").foregroundStyle(tint).opacity(entry.advice == nil ? 0 : 1)
                .help(entry.advice.map { "\($0.title) · \($0.reason)" } ?? "")
            HStack(spacing: 4) {
                if let onRescan { IconButton(symbol: "arrow.clockwise", help: "Quét lại", tint: .orange, action: onRescan).opacity(hover ? 1 : 0) }
                if let onUnlock { IconButton(symbol: "key.fill", help: "Đo bằng quyền quản trị", tint: .orange, action: onUnlock) }
                if let url = entry.url {
                    IconButton(symbol: "magnifyingglass", help: "Hiện trong Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        .opacity(hover ? 1 : 0)
                }
                if let onDelete { IconButton(symbol: "trash", help: "Xóa", tint: .red, action: onDelete) }
                else if let inside { quickButton(inside) }
            }
            .frame(width: 164, alignment: .trailing)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).opacity(entry.open != nil ? 1 : 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(hover ? Color.primary.opacity(0.05) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { if entry.open != nil { onOpen() } }
        .help(entry.url?.path ?? entry.subtitle ?? entry.title)
    }

    /// Green: how much is safe to delete in here. Orange: nothing is certain, the user has to choose.
    private func quickButton(_ items: [ExplorerStore.Entry]) -> some View {
        let safe = items.filter { $0.advice?.level == .delete }.reduce(Int64(0)) { $0 + $1.size }
        let tint: Color = safe > 0 ? .green : .orange
        return Button(action: onQuick) {
            Label(safe > 0 ? Fmt.bytes(safe) : "Chọn", systemImage: "trash.fill")
                .font(.caption.weight(.bold)).monospacedDigit().lineLimit(1).fixedSize()
                .foregroundStyle(tint)
                .padding(.horizontal, 9).frame(height: 28)
                .background(Capsule().fill(tint.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .help(safe > 0 ? "Nên xóa \(Fmt.bytes(safe))" : "Chọn mục để xóa")
    }
}
