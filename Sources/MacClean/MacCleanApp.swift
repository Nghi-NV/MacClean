import SwiftUI

@main
struct MacCleanApp: App {
    @StateObject private var app = AppState()
    @StateObject private var explorer = ExplorerStore()
    @StateObject private var memory = MemoryStore()
    @StateObject private var health = HealthStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(explorer)
                .environmentObject(memory)
                .environmentObject(health)
                .frame(minWidth: 960, minHeight: 660)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1140, height: 760)
    }
}

struct RootView: View {
    @EnvironmentObject var app: AppState

    private var section: Section { app.section ?? .clean }

    var body: some View {
        HStack(spacing: 0) {
            Sidebar()
                .frame(width: Metrics.sidebarWidth)
                .background(VisualEffect().ignoresSafeArea())
            Rectangle().fill(Color.hairline).frame(width: 1).ignoresSafeArea()
            ZStack {
                PageBackground(section: section)
                Group {
                    switch section {
                    case .clean: CleanView()
                    case .explorer: ExplorerView()
                    case .memory: MemoryView()
                    case .health: HealthView()
                    }
                }
                .transition(.opacity)
            }
            .animation(.easeInOut(duration: 0.2), value: section)
        }
        .overlay(alignment: .top) {
            // Title-bar-height drag strip across the whole window
            WindowDragArea().frame(height: 38)
        }
        .overlay(alignment: .topLeading) {
            TrafficLights().padding(.leading, 20).padding(.top, 19)
        }
        .ignoresSafeArea()
        .background(WindowConfigurator())
        .background(ActivationWatcher())
    }
}

/// Kept apart so that scan progress redraws nothing but itself.
private struct ActivationWatcher: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var ex: ExplorerStore

    var body: some View {
        Color.clear
            // The user may come back from System Settings, or from deleting things in Finder
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                app.refreshDisk()
                ex.forgetMissing(app: app)
            }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var ex: ExplorerStore
    @Namespace private var selection

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                IconTile(symbol: "sparkles", colors: [.blue, .purple, .pink], size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text("MacClean").font(.system(size: 15, weight: .bold, design: .rounded))
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, Metrics.top)
            .padding(.bottom, 22)

            VStack(spacing: 4) {
                ForEach(Section.allCases) { s in
                    SidebarItem(section: s, selected: (app.section ?? .clean) == s,
                                badge: s == .clean && ex.safeSize > 0 ? Fmt.bytes(ex.safeSize) : nil,
                                namespace: selection) {
                        withAnimation(.spring(duration: 0.35)) { app.section = s }
                    }
                }
            }

            Spacer()
            DiskFooter()
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 14)
    }
}

struct SidebarItem: View {
    let section: Section
    let selected: Bool
    let badge: String?
    let namespace: Namespace.ID
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                IconTile(symbol: section.icon, colors: section.colors, size: 28)
                Text(section.title)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? .primary : .secondary)
                Spacer(minLength: 4)
                if let badge {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(LinearGradient(colors: section.colors, startPoint: .leading, endPoint: .trailing)))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.primary.opacity(0.09))
                        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
                        .matchedGeometryEffect(id: "sel", in: namespace)
                } else if hover {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.04))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Compact disk usage at the bottom of the sidebar.
struct DiskFooter: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "internaldrive.fill").font(.system(size: 11)).foregroundStyle(.secondary)
                Text(app.disk.name).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text("\(Int(app.disk.fraction * 100))%").font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(app.disk.fraction > 0.9 ? .orange : .secondary)
            }
            SizeBar(fraction: app.disk.fraction, colors: app.disk.fraction > 0.9 ? [.orange, .red] : [.blue, .cyan])
            HStack(spacing: 4) {
                Text(Fmt.bytes(app.disk.free)).font(.system(size: 12, weight: .semibold, design: .rounded))
                Text("trống").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

/// Native sidebar vibrancy.
struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .sidebar
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Page background: neutral base with soft glows tinted by the current section.
struct PageBackground: View {
    let section: Section

    var body: some View {
        ZStack {
            Color.pageBG
            RadialGradient(colors: [section.colors[0].opacity(0.14), .clear],
                           center: .topTrailing, startRadius: 0, endRadius: 620)
            RadialGradient(colors: [(section.colors.last ?? .clear).opacity(0.07), .clear],
                           center: .bottomLeading, startRadius: 0, endRadius: 520)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.5), value: section)
    }
}
