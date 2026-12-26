import SwiftUI

/// Strips the system title bar (keeping resize, shadow, rounded corners) and hides the
/// native traffic lights so we can draw our own.
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Hook() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Hook: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let w = window else { return }
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.styleMask.insert(.fullSizeContentView)
            w.isMovableByWindowBackground = false
            w.toolbar = nil
            for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                w.standardWindowButton(b)?.isHidden = true
            }
        }
    }
}

/// Transparent strip that drags the window; double-click zooms, like a real title bar.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.zoom(nil) } else { window?.performDrag(with: event) }
        }
    }
}

/// Custom close / minimize / zoom buttons. Glyphs appear when hovering the group;
/// they turn grey when the window is inactive, matching system behavior.
struct TrafficLights: View {
    @Environment(\.controlActiveState) private var active
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            light(Color(red: 1, green: 0.37, blue: 0.34), "xmark") { window?.performClose(nil) }
            light(Color(red: 1, green: 0.74, blue: 0.18), "minus") { window?.miniaturize(nil) }
            light(Color(red: 0.16, green: 0.78, blue: 0.25), "plus") { window?.zoom(nil) }
        }
        .onHover { hover = $0 }
    }

    private var window: NSWindow? { NSApp.keyWindow ?? NSApp.mainWindow }

    private func light(_ color: Color, _ glyph: String, action: @escaping () -> Void) -> some View {
        let on = active == .key || hover
        return Button(action: action) {
            Circle()
                .fill(on ? color : Color.primary.opacity(0.18))
                .overlay(Circle().strokeBorder(.black.opacity(on ? 0.12 : 0), lineWidth: 0.5))
                .overlay(
                    Image(systemName: glyph)
                        .font(.system(size: 7, weight: .black))
                        .foregroundStyle(.black.opacity(0.55))
                        .opacity(hover ? 1 : 0)
                )
                .frame(width: 13, height: 13)
        }
        .buttonStyle(.plain)
    }
}
