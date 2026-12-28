import SwiftUI

/// Colored rounded-square icon, System Settings style.
struct IconTile: View {
    let symbol: String
    let colors: [Color]
    var size: CGFloat = 36

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(.white))
            .shadow(color: (colors.first ?? .clear).opacity(0.35), radius: size * 0.12, y: size * 0.05)
    }
}

struct Ring<Center: View>: View {
    var progress: Double
    var colors: [Color]
    var lineWidth: CGFloat = 14
    @ViewBuilder var center: () -> Center

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.07), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.002, min(1, progress)))
                .stroke(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.spring(duration: 0.9), value: progress)
            center()
        }
    }
}

/// Horizontal size bar used in lists.
struct SizeBar: View {
    var fraction: Double
    var colors: [Color]

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.06))
                Capsule()
                    .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(4, g.size.width * min(1, fraction)))
            }
        }
        .frame(height: 6)
    }
}

struct GradientButtonStyle: ButtonStyle {
    var colors: [Color] = [.purple, .pink]
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .background(Capsule().fill(LinearGradient(colors: enabled ? colors : [.gray.opacity(0.5)],
                                                      startPoint: .leading, endPoint: .trailing)))
            .shadow(color: (enabled ? (colors.first ?? .clear) : .clear).opacity(0.4), radius: 10, y: 4)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.snappy, value: configuration.isPressed)
    }
}

/// Small circular icon-only button with tooltip.
struct IconButton: View {
    let symbol: String
    let help: String
    var tint: Color = .secondary
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hover ? .white : tint)
                .frame(width: 28, height: 28)
                .background(Circle().fill(hover ? tint : Color.primary.opacity(0.06)))
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hover = $0 }
        .animation(.snappy(duration: 0.15), value: hover)
    }
}

/// One spacing scale for every page.
enum Metrics {
    static let sidebarWidth: CGFloat = 232
    static let top: CGFloat = 46        // clears the traffic lights; page headers align with the sidebar logo
    static let page: CGFloat = 32       // page side padding
    static let gap: CGFloat = 20        // between blocks
    static let radius: CGFloat = 18
}

extension Color {
    private static func adaptive(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    }
    static let pageBG = adaptive(dark: NSColor(white: 0.10, alpha: 1), light: NSColor(white: 0.955, alpha: 1))
    static let cardBG = adaptive(dark: NSColor(white: 0.155, alpha: 0.92), light: .white)
    static let hairline = adaptive(dark: NSColor(white: 1, alpha: 0.08), light: NSColor(white: 0, alpha: 0.08))
}

struct Card: ViewModifier {
    var padding: CGFloat = 20
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Color.cardBG))
            .overlay(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(Color.hairline))
            .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }
}

extension View {
    func card(padding: CGFloat = 20) -> some View { modifier(Card(padding: padding)) }

    /// Standard page insets: header aligned with the sidebar logo, room at the bottom.
    func pagePadding(bottom: CGFloat = Metrics.page) -> some View {
        padding(.horizontal, Metrics.page).padding(.top, Metrics.top).padding(.bottom, bottom)
    }
}

struct PageHeader<Trailing: View>: View {
    let section: Section
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: section.icon, colors: section.colors, size: 34)
            Text(section.title).font(.system(size: 26, weight: .bold, design: .rounded))
            Spacer()
            trailing()
        }
    }
}

/// Big round "scan" button with spinning ring while busy.
struct ScanButton: View {
    let busy: Bool
    var size: CGFloat = 150
    let action: () -> Void
    @State private var spin = false
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [.blue, .purple, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .shadow(color: .purple.opacity(0.45), radius: hover ? 26 : 16, y: 6)
                Circle()
                    .trim(from: 0, to: 0.28)
                    .stroke(.white.opacity(busy ? 0.9 : 0), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .padding(8)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                VStack(spacing: 6) {
                    Image(systemName: busy ? "magnifyingglass" : "sparkles")
                        .font(.system(size: size * 0.3, weight: .semibold))
                        .symbolEffect(.pulse, isActive: busy)
                    if size > 80 {
                        Text(busy ? "Đang quét…" : "Quét")
                            .font(.system(size: size * 0.11, weight: .bold, design: .rounded))
                    }
                }
                .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .scaleEffect(hover && !busy ? 1.04 : 1)
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .onHover { hover = $0 }
        .animation(.spring, value: hover)
        .onChange(of: busy, initial: true) { _, b in
            spin = false
            if b { withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { spin = true } }
        }
    }
}

struct FileIcon: View {
    let url: URL
    var size: CGFloat = 28
    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
            .resizable()
            .frame(width: size, height: size)
    }
}

struct FullDiskBanner: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        HStack(spacing: 14) {
            IconTile(symbol: "lock.shield.fill", colors: [.orange, .yellow], size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text("Cần Full Disk Access").font(.headline)
            }
            Spacer()
            Button {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
            } label: { Label("Mở cài đặt", systemImage: "gearshape.fill") }
            .buttonStyle(GradientButtonStyle(colors: [.orange, .pink]))
            IconButton(symbol: "arrow.clockwise", help: "Kiểm tra lại") { app.refreshDisk() }
        }
        .card(padding: 16)
    }
}
