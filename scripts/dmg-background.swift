import AppKit

private let size = NSSize(width: 640, height: 400)
private let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
private let artworkDirectory = URL(fileURLWithPath: "Resources/Installer", isDirectory: true)
private let finderTitleBarHeight: CGFloat = 32

private func color(_ rgb: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
            green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
}

private func contentY(_ windowY: CGFloat) -> CGFloat {
    size.height + finderTitleBarHeight - windowY
}

private func footerText(_ text: String, font: NSFont, tracking: CGFloat) -> NSAttributedString {
    NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color(0x69707A), .kern: tracking])
}

private func artwork(_ name: String) throws -> NSImage {
    let url = artworkDirectory.appendingPathComponent(name).appendingPathExtension("svg")
    guard let image = NSImage(contentsOf: url), image.isValid else {
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url])
    }
    return image
}

private func drawBackground(arrow: NSImage, divider: NSImage) {
    color(0xF2F2F7).setFill()
    NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()

    arrow.draw(at: NSPoint(x: 293, y: contentY(180)), from: .zero, operation: .sourceOver, fraction: 1)

    let wordmark = footerText("Slimmer", font: NSFont(name: "Gotham-Book", size: 10) ?? .systemFont(ofSize: 10), tracking: 1)
    let tagline = footerText("更好用的图片瘦身工具", font: NSFont(name: "PingFangSC-Regular", size: 9) ?? .systemFont(ofSize: 9), tracking: 3.6)
    let gap: CGFloat = 12
    let left = (size.width - wordmark.size().width - tagline.size().width - 2 * gap) / 2
    let middle = left + wordmark.size().width + gap
    let footerY = contentY(369.5)
    wordmark.draw(at: NSPoint(x: left, y: footerY - wordmark.size().height / 2))
    tagline.draw(at: NSPoint(x: middle + gap, y: footerY - tagline.size().height / 2))

    NSGraphicsContext.saveGraphicsState()
    let graphics = NSGraphicsContext.current!.cgContext
    graphics.translateBy(x: middle, y: footerY - divider.size.width / 2)
    graphics.rotate(by: .pi / 2)
    divider.draw(at: NSPoint(x: 0, y: -divider.size.height / 2), from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
}

let arrow = try artwork("DragArrow")
let divider = try artwork("FooterDivider")
for scale in [1, 2] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale,
                                  pixelsHigh: Int(size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    drawBackground(arrow: arrow, divider: divider)
    NSGraphicsContext.restoreGraphicsState()

    let filename = scale == 1 ? "Installer.png" : "Installer@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(filename))
}
