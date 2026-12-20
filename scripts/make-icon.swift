// Draws the app icon as an .iconset. Usage: swift make-icon.swift <output.iconset>
import AppKit

let output = URL(filePath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let blocks: [(CGFloat, CGFloat, CGFloat, CGFloat, UInt32)] = [
    (0, 0, 0.56, 0.62, 0x338CED), (0, 0.62, 0.56, 0.38, 0x9887EF), (0.56, 0.5, 0.44, 0.5, 0xE76624),
    (0.56, 0.22, 0.25, 0.28, 0x00A888), (0.81, 0.22, 0.19, 0.28, 0xD28E05), (0.56, 0, 0.44, 0.22, 0xE24D8B),
]
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let size = CGFloat(points * scale)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let plate = NSRect(x: size * 0.1, y: size * 0.1, width: size * 0.8, height: size * 0.8)
        NSColor(white: 0.11, alpha: 1).setFill()
        NSBezierPath(roundedRect: plate, xRadius: size * 0.18, yRadius: size * 0.18).fill()
        let area = plate.insetBy(dx: size * 0.09, dy: size * 0.09)
        for (x, y, w, h, hex) in blocks {
            NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1).setFill()
            let rect = NSRect(x: area.minX + x * area.width, y: area.minY + y * area.height, width: w * area.width, height: h * area.height)
            NSBezierPath(roundedRect: rect.insetBy(dx: size * 0.01, dy: size * 0.01), xRadius: size * 0.025, yRadius: size * 0.025).fill()
        }
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appending(path: name))
    }
}
