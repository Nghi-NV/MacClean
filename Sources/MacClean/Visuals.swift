import SwiftUI

/// Water in a glass: the level is the amount, the colour is how worrying it is.
struct Tank: View {
    let level: Double           // 0...1
    let color: Color
    let icon, value, caption: String

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Color.primary.opacity(0.05)
                Water(level: level, color: NSColor(color))
                VStack(spacing: 4) {
                    Image(systemName: icon).font(.system(size: 30, weight: .semibold))
                    Text(value).font(.system(size: 30, weight: .heavy, design: .rounded))
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 5)
            }
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 2))
            .frame(height: 190)
            Text(caption).font(.callout.weight(.medium)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Core Animation moves ready-made shapes on the GPU, so the app itself does no work per frame.
private func gentle(_ a: CAAnimation, _ seconds: Double) {
    a.duration = seconds
    a.repeatCount = .infinity
    a.isRemovedOnCompletion = false
    a.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 24, preferred: 20)
}
private var stillMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

struct Water: NSViewRepresentable {
    let level: Double
    let color: NSColor

    final class Surface: NSView {
        private let waves = [CAShapeLayer(), CAShapeLayer()]
        private var drawn = CGSize.zero
        var level = 0.0 { didSet { if abs(level - oldValue) > 0.002 { place(animated: true) } } }
        var color = NSColor.green { didSet { tint() } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            waves.forEach { layer?.addSublayer($0) }
        }
        required init?(coder: NSCoder) { fatalError() }

        private func tint() {
            waves[0].fillColor = color.withAlphaComponent(0.4).cgColor
            waves[1].fillColor = color.withAlphaComponent(0.8).cgColor
        }
        override func layout() {
            super.layout()
            guard bounds.size != drawn, bounds.width > 0 else { return }
            drawn = bounds.size
            let w = bounds.width, h = bounds.height
            for (i, l) in waves.enumerated() {
                // Two identical periods side by side; sliding by one looks endless
                let p = CGMutablePath()
                p.move(to: CGPoint(x: 0, y: -h))
                for x in stride(from: 0, through: 2 * w, by: 4) { p.addLine(to: CGPoint(x: x, y: 5 * sin(x / w * 2 * .pi + Double(i) * 2))) }
                p.addLine(to: CGPoint(x: 2 * w, y: -h))
                p.closeSubpath()
                l.path = p
                l.removeAllAnimations()
                guard !stillMotion else { continue }
                let slide = CABasicAnimation(keyPath: "transform.translation.x")
                slide.fromValue = i == 0 ? -w : 0
                slide.toValue = i == 0 ? 0 : -w
                gentle(slide, i == 0 ? 7 : 5)
                l.add(slide, forKey: "slide")
            }
            place(animated: false)
        }
        private func place(animated: Bool) {
            CATransaction.begin()
            CATransaction.setDisableActions(!animated)
            CATransaction.setAnimationDuration(0.8)
            waves.forEach { $0.position = CGPoint(x: 0, y: bounds.height * min(0.95, max(0.03, level))) }
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ v: Surface, context: Context) {
        if v.color != color { v.color = color }
        v.level = level
    }
}

/// Drops running from one tank to the other while memory overflows.
struct Overflow: View {
    var body: some View {
        Drops().frame(width: 84, height: 190)
            .overlay { Image(systemName: "arrow.right").font(.title2.bold()).foregroundStyle(.red).offset(y: 14) }
    }

    private struct Drops: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView {
            let v = NSView()
            v.wantsLayer = true
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: 95))
            path.addQuadCurve(to: CGPoint(x: 84, y: 95), control: CGPoint(x: 42, y: 165))
            for i in 0..<4 {
                let d = CALayer()
                d.bounds = CGRect(x: 0, y: 0, width: 10, height: 10)
                d.cornerRadius = 5
                d.backgroundColor = NSColor.systemRed.cgColor
                d.position = CGPoint(x: 17 + i * 17, y: 122)
                v.layer?.addSublayer(d)
                guard !stillMotion else { continue }
                let move = CAKeyframeAnimation(keyPath: "position")
                move.path = path
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0, 1, 1, 0]
                move.duration = 2.4; fade.duration = 2.4
                let g = CAAnimationGroup()
                g.animations = [move, fade]
                gentle(g, 2.4)
                g.timeOffset = Double(i) * 0.6
                d.add(g, forKey: "run")
            }
            return v
        }
        func updateNSView(_ v: NSView, context: Context) {}
    }
}

/// Squarified treemap: the bigger the tile, the more space it takes.
struct Treemap<Item: Identifiable, Tile: View>: View {
    let items: [Item]
    let weight: (Item) -> Double
    @ViewBuilder let tile: (Item, CGSize) -> Tile

    var body: some View {
        GeometryReader { g in
            let rects = Self.layout(items.map { max(0, weight($0)) }, CGRect(origin: .zero, size: g.size))
            ZStack(alignment: .topLeading) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                    let r = rects[i].insetBy(dx: 2, dy: 2)
                    if r.width > 3, r.height > 3 {
                        tile(item, r.size).frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                    }
                }
            }
        }
    }

    /// `w` must be sorted, largest first.
    static func layout(_ w: [Double], _ bounds: CGRect) -> [CGRect] {
        var out = [CGRect](repeating: .zero, count: w.count)
        let total = w.reduce(0, +)
        guard total > 0, bounds.width > 0, bounds.height > 0 else { return out }
        let scale = bounds.width * bounds.height / total
        var free = bounds, i = 0
        while i < w.count, w[i] > 0 {
            let side = min(free.width, free.height)
            func worst(_ sum: Double, _ hi: Double, _ lo: Double) -> Double { max(side * side * hi / (sum * sum), sum * sum / (side * side * lo)) }
            var j = i, sum = 0.0, best = Double.infinity
            while j < w.count, w[j] > 0 {
                let s = sum + w[j] * scale, ratio = worst(s, w[i] * scale, w[j] * scale)
                if ratio > best { break }
                best = ratio; sum = s; j += 1
            }
            let thick = sum / side
            var at = 0.0
            for k in i..<j {
                let len = w[k] * scale / thick
                out[k] = free.width >= free.height ? CGRect(x: free.minX, y: free.minY + at, width: thick, height: len)
                                                   : CGRect(x: free.minX + at, y: free.minY, width: len, height: thick)
                at += len
            }
            free = free.width >= free.height ? CGRect(x: free.minX + thick, y: free.minY, width: max(0, free.width - thick), height: free.height)
                                             : CGRect(x: free.minX, y: free.minY + thick, width: free.width, height: max(0, free.height - thick))
            i = j
        }
        return out
    }
}

extension Optional where Wrapped == Advice {
    /// One colour per verdict across the app.
    var tint: Color {
        switch self?.level { case .delete: .green; case .consider: .orange; case .keep: .gray; case nil: .blue }
    }
}
