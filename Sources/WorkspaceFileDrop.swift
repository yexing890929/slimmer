import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum FileDropRegion {
    static let inset: CGFloat = 12
    static let gap = ImportModeSplit.gap
    static let shape = RoundedRectangle(cornerRadius: 12)

    static func bounds(for mode: ImportMode, in size: CGSize, leftShare: CGFloat, inset: CGFloat = inset) -> CGRect {
        let availableWidth = max(0, size.width - 2 * inset - gap)
        let height = max(0, size.height - 2 * inset)
        let leftWidth = availableWidth * leftShare
        switch mode {
        case .original: return CGRect(x: inset, y: inset, width: leftWidth, height: height)
        case .conversion:
            return CGRect(x: inset + leftWidth + gap, y: inset, width: availableWidth - leftWidth, height: height)
        }
    }

    static func mode(at point: CGPoint, in size: CGSize, leftShare: CGFloat, inset: CGFloat) -> ImportMode? {
        [.original, .conversion].first { mode in
            let region = bounds(for: mode, in: size, leftShare: leftShare, inset: inset)
            return !region.isEmpty && shape.path(in: region).contains(point)
        }
    }
}

struct FileDropHover {
    private(set) var location: CGPoint
    private(set) var activeMode: ImportMode?
    private let inset: CGFloat
    private var startShare: CGFloat = 0.5
    private var transitionStart: Date?

    init(location: CGPoint, size: CGSize, now: Date, animate: Bool, inset: CGFloat = FileDropRegion.inset) {
        self.location = location
        self.inset = inset
        activeMode = FileDropRegion.mode(at: location, in: size, leftShare: startShare, inset: inset)
        transitionStart = animate ? now : nil
    }

    var transitionEnd: Date? { transitionStart?.addingTimeInterval(ImportModeSplit.duration) }

    func leftShare(at date: Date) -> CGFloat {
        let targetShare = ImportModeSplit.leftShare(for: activeMode)
        guard let transitionStart else { return targetShare }
        let progress = max(0, min(1, date.timeIntervalSince(transitionStart) / ImportModeSplit.duration))
        let eased = progress * progress * (3 - 2 * progress)
        return startShare + (targetShare - startShare) * CGFloat(eased)
    }

    func mode(at point: CGPoint, in size: CGSize, now: Date) -> ImportMode? {
        // Keep a stationary pointer from switching targets as the divider moves underneath it.
        if point == location { return activeMode }
        return FileDropRegion.mode(at: point, in: size, leftShare: leftShare(at: now), inset: inset)
    }

    mutating func move(to point: CGPoint, in size: CGSize, now: Date, animate: Bool) {
        let mode = mode(at: point, in: size, now: now)
        location = point
        guard mode != activeMode else { return }
        startShare = leftShare(at: now)
        activeMode = mode
        transitionStart = animate ? now : nil
    }
}

struct FileDropSession {
    var hover: FileDropHover?
    var showsPreview = false

    mutating func update(at point: CGPoint, in size: CGSize, now: Date, animate: Bool, inset: CGFloat) -> ImportMode? {
        var updated = hover ?? FileDropHover(location: point, size: size, now: now, animate: animate, inset: inset)
        updated.move(to: point, in: size, now: now, animate: animate)
        hover = updated
        showsPreview = true
        return updated.activeMode
    }

    mutating func finish(at point: CGPoint, in size: CGSize, now: Date) -> ImportMode? {
        let mode = hover?.mode(at: point, in: size, now: now)
        self = FileDropSession()
        return mode
    }
}

struct WorkspaceFileDrop: DropDelegate {
    @Binding var session: FileDropSession
    let size: CGSize
    let reduceMotion: Bool
    var inset: CGFloat = FileDropRegion.inset
    var initialHover: FileDropHover? = nil
    let canDrop: () -> Bool
    let accept: (ImportMode, AsyncStream<(Int, URL)>) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        canDrop() && info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
        guard canDrop() else { return }
        var entered = FileDropSession(hover: initialHover)
        _ = entered.update(at: info.location, in: size, now: .now, animate: !reduceMotion, inset: inset)
        session = entered
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let allowed = updateFeedback(at: info.location) != nil
        return DropProposal(operation: allowed ? .copy : .forbidden)
    }

    func dropExited(info: DropInfo) {
        session.showsPreview = false
    }

    func performDrop(info: DropInfo) -> Bool {
        let mode = session.finish(at: info.location, in: size, now: .now)
        guard canDrop(), let mode else { return false }
        guard let urls = droppedFileURLs(from: info) else { return false }
        accept(mode, urls)
        return true
    }

    private func updateFeedback(at point: CGPoint) -> ImportMode? {
        guard canDrop() else {
            session.showsPreview = false
            return nil
        }
        return session.update(at: point, in: size, now: .now, animate: !reduceMotion, inset: inset)
    }
}

@MainActor
func waitForUnreportedFileDragEnd() async -> Bool {
    while !Task.isCancelled {
        if NSEvent.pressedMouseButtons == 0 {
            // SwiftUI can deliver performDrop after the mouse button is already up.
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled, NSEvent.pressedMouseButtons == 0 { return true }
        } else {
            try? await Task.sleep(for: .milliseconds(33))
        }
    }
    return false
}

struct ImportCardDrop: DropDelegate {
    @Binding var isTargeted: Bool
    let canDrop: () -> Bool
    let accept: (AsyncStream<(Int, URL)>) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        canDrop() && info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
        isTargeted = validateDrop(info: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let allowed = validateDrop(info: info)
        isTargeted = allowed
        return DropProposal(operation: allowed ? .copy : .forbidden)
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard canDrop(), let urls = droppedFileURLs(from: info) else { return false }
        accept(urls)
        return true
    }
}

private func droppedFileURLs(from info: DropInfo) -> AsyncStream<(Int, URL)>? {
    let providers = info.itemProviders(for: [.fileURL])
    guard !providers.isEmpty else { return nil }
    return AsyncStream { continuation in
        let transfers = DispatchGroup()
        for (index, provider) in providers.enumerated() {
            transfers.enter()
            // Start reading while the system is granting access to the drop items.
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                defer { transfers.leave() }
                if let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
                    continuation.yield((index, url))
                }
            }
        }
        transfers.notify(queue: .main) { continuation.finish() }
    }
}

struct FileDropFeedback: View {
    @Environment(\.colorScheme) private var colorScheme
    let hover: FileDropHover
    let size: CGSize
    let outputMode: OutputMode

    private static let glow: NSImage? = Bundle.main
        .url(forResource: "DragGlow", withExtension: "png", subdirectory: "Interface")
        .flatMap(NSImage.init(contentsOf:))

    var body: some View {
        TimelineView(.animation) { context in
            let leftShare = hover.leftShare(at: context.date)
            ZStack(alignment: .topLeading) {
                Palette.canvas
                region(.original, leftShare: leftShare)
                region(.conversion, leftShare: leftShare)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func region(_ mode: ImportMode, leftShare: CGFloat) -> some View {
        let frame = FileDropRegion.bounds(for: mode, in: size, leftShare: leftShare)
        let active = mode == hover.activeMode
        let shape = FileDropRegion.shape
        return ZStack {
            shape.fill(Palette.compressionSuccess.opacity(active ? 0.15 : 0.08))
            if active, let glow = Self.glow {
                GeometryReader { _ in
                    Image(nsImage: glow)
                        .renderingMode(colorScheme == .dark ? .template : .original)
                        .foregroundStyle(Palette.compressionSuccess)
                        .opacity(colorScheme == .dark ? 0.57 : 1)
                        .frame(width: 400, height: 400)
                        .position(x: hover.location.x - frame.minX, y: hover.location.y - frame.minY + 14)
                }
            }
            VStack(spacing: 72) {
                ImportModeLabel(mode: mode, outputMode: outputMode, titleSize: 18,
                                titleFontName: mode == .conversion ? "PingFangSC-Semibold" : "PingFangSC-Medium")
                (mode == .original ? ImportArtwork.dropCompression : .dropConversion)
                    .view(tint: Palette.compressionSuccess)
                    // The SVGs carry 10% opacity. Scale that to 8% in dark mode.
                    .opacity(colorScheme == .dark ? 0.8 : 1)
            }
        }
        .frame(width: frame.width, height: frame.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Palette.compressionSuccess.opacity(colorScheme == .dark ? 0.28 : 0.20), lineWidth: 1) }
        .position(x: frame.midX, y: frame.midY)
    }
}
