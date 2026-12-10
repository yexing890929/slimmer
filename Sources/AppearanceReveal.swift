import AppKit
import QuartzCore

@MainActor
final class AppearanceReveal: NSImageView {
    private static let appearanceNames: [NSAppearance.Name] = [.aqua, .darkAqua]
    private static let duration: CFTimeInterval = 0.33

    static func change(to appearance: NSAppearance?, in window: NSWindow?, save: () -> Void) {
        let previous = NSApp.effectiveAppearance.bestMatch(from: appearanceNames)
        let snapshot = window.flatMap { capture(in: $0) }
        NSApp.appearance = appearance
        save()
        guard let snapshot else { return }
        guard NSApp.effectiveAppearance.bestMatch(from: appearanceNames) != previous else {
            snapshot.removeFromSuperview()
            return
        }

        DispatchQueue.main.async { [weak snapshot] in snapshot?.reveal() }
    }

    private static func capture(in window: NSWindow) -> AppearanceReveal? {
        guard window.isVisible, let content = window.contentView, !content.bounds.isEmpty else { return nil }
        let container = content.superview ?? content
        for oldSnapshot in container.subviews.compactMap({ $0 as? AppearanceReveal }) {
            oldSnapshot.removeFromSuperview()
        }
        window.displayIfNeeded()
        let bounds = content.bounds
        guard let bitmap = content.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        content.cacheDisplay(in: bounds, to: bitmap)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(bitmap)

        let snapshot = AppearanceReveal(frame: content.convert(bounds, to: container))
        snapshot.image = image
        snapshot.imageScaling = .scaleAxesIndependently
        snapshot.wantsLayer = true
        snapshot.autoresizingMask = [.width, .height]
        snapshot.setAccessibilityElement(false)
        container.addSubview(snapshot, positioned: .above, relativeTo: content.superview == nil ? nil : content)
        return snapshot
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size, superview != nil { removeFromSuperview() }
        super.setFrameSize(newSize)
    }

    private func reveal() {
        guard let layer, superview != nil else {
            removeFromSuperview()
            return
        }
        let bounds = layer.bounds
        let corner = CGPoint(x: bounds.maxX, y: layer.isGeometryFlipped ? bounds.minY : bounds.maxY)
        func maskPath(radius: CGFloat) -> CGPath {
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addEllipse(in: CGRect(x: corner.x - radius, y: corner.y - radius,
                                       width: 2 * radius, height: 2 * radius))
            return path
        }
        let end = maskPath(radius: hypot(bounds.width, bounds.height) + 2)
        let mask = CAShapeLayer()
        mask.frame = bounds
        mask.fillRule = .evenOdd
        mask.fillColor = NSColor.black.cgColor
        mask.path = end
        layer.mask = mask

        let expand = CABasicAnimation(keyPath: "path")
        expand.fromValue = maskPath(radius: 0.5)
        expand.toValue = end
        expand.duration = Self.duration
        expand.timingFunction = CAMediaTimingFunction(controlPoints: 0.34, 0.16, 0.72, 0.65)
        mask.add(expand, forKey: "appearanceReveal")
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration + 0.03) { [weak self] in
            self?.removeFromSuperview()
        }
    }
}
