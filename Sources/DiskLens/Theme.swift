import AppKit
import DiskLensCore
import SwiftUI

/// Colors are a palette validated for color-vision deficiency, with separate
/// steps for light and dark. Color is never the only cue: blocks are labeled,
/// hovering names them, and every figure is also available in the side tables.
enum Theme {
    static func color(_ category: FileCategory) -> Color {
        switch category {
        case .video: adaptive(0x257DE0, 0x338CED)
        case .archive: adaptive(0xF47230, 0xE76624)
        case .image: adaptive(0x00B894, 0x00A888)
        case .audio: adaptive(0xF2A600, 0xD28E05)
        case .document: adaptive(0xEE7FAC, 0xE24D8B)
        case .code: adaptive(0x008A17, 0x0AAC23)
        case .app: adaptive(0x6A4CE2, 0x9887EF)
        case .system: adaptive(0xEC4647, 0xEB6263)
        case .other: adaptive(0xA3A3A3, 0x6B6B6B)
        }
    }

    static func ink(on category: FileCategory) -> Color {
        category == .audio ? Color(white: 0.04) : .white
    }

    static let surface = adaptive(0xFFFFFF, 0x191919)
    static let remainder = adaptive(0xD9D9D9, 0x3A3A3A)
    static let folderEven = adaptive(0xEFEFEF, 0x262626)
    static let folderOdd = adaptive(0xE2E2E2, 0x303030)
    static let primaryInk = adaptive(0x191919, 0xEFEFEF)

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

func formatBytes(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file))
}

func formatFiles(_ count: Int) -> String {
    count == 1 ? "1 file" : "\(count.formatted()) files"
}

func formatShare(_ part: Int64, of whole: Int64) -> String {
    guard whole > 0 else { return "–" }
    let share = Double(part) / Double(whole)
    return share > 0 && share < 0.001 ? "<0.1%" : share.formatted(.percent.precision(.fractionLength(1)))
}

func symbol(for entry: Entry) -> String {
    if entry.isUnreadable { return "lock.fill" }
    if entry.isDirectory { return entry.name.hasSuffix(".app") ? "app.fill" : "folder.fill" }
    return switch entry.category {
    case .video: "film"
    case .archive: "archivebox"
    case .image: "photo"
    case .audio: "waveform"
    case .document: "doc.text"
    case .code: "chevron.left.forwardslash.chevron.right"
    case .app: "app.dashed"
    case .system: "cylinder"
    case .other: "doc"
    }
}
