import SwiftUI

enum Fmt {
    /// Measured or computed amounts: never traps, whatever the value (NaN, negative, beyond Int64).
    static func bytes(_ b: Double) -> String { bytes(b.isFinite ? Int64(min(max(0, b), 1e18)) : 0) }
    /// RAM is counted in powers of two, as macOS does: a 16 GB Mac reads "16 GB", not "17,18 GB".
    static func mem(_ b: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .memory
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: max(0, b))
    }
    static func bytes(_ b: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false   // "0 KB", not "Zero KB"
        return f.string(fromByteCount: max(0, b))
    }
}

enum Section: String, CaseIterable, Identifiable {
    case clean, memory, health, explorer
    var id: String { rawValue }

    var title: String {
        switch self {
        case .clean: "Dọn dẹp"
        case .explorer: "Ổ đĩa"
        case .memory: "RAM"
        case .health: "Sức khỏe"
        }
    }

    var icon: String {
        switch self {
        case .clean: "sparkles"
        case .explorer: "internaldrive.fill"
        case .memory: "memorychip.fill"
        case .health: "heart.fill"
        }
    }

    var colors: [Color] {
        switch self {
        case .clean: [.purple, .pink]
        case .explorer: [.orange, .yellow]
        case .memory: [.green, .mint]
        case .health: [.pink, .red]
        }
    }
}
