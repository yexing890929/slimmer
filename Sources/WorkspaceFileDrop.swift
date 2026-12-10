import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum FileDropRegion {
    static let inset: CGFloat = 12
    static let gap: CGFloat = 8
    static let shape = RoundedRectangle(cornerRadius: 12)

    static func bounds(for mode: ImportMode, in size: CGSize) -> CGRect {
        let width = max(0, size.width - 2 * inset)
        let availableHeight = max(0, size.height - 2 * inset - gap)
        let originalHeight = availableHeight * 370 / 570
        switch mode {
        case .original: return CGRect(x: inset, y: inset, width: width, height: originalHeight)
        case .conversion:
            return CGRect(x: inset, y: inset + originalHeight + gap, width: width, height: availableHeight - originalHeight)
        }
    }

    static func mode(at point: CGPoint, in size: CGSize) -> ImportMode? {
        [.original, .conversion].first { mode in
            let region = bounds(for: mode, in: size)
            return !region.isEmpty && shape.path(in: region).contains(point)
        }
    }
}

struct WorkspaceFileDrop: DropDelegate {
    @Binding var location: CGPoint?
    let size: CGSize
    let canDrop: () -> Bool
    let accept: (ImportMode, AsyncStream<(Int, URL)>) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        canDrop() && info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
        updateFeedback(at: info.location)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let allowed = canDrop() && FileDropRegion.mode(at: info.location, in: size) != nil
        updateFeedback(at: info.location)
        return DropProposal(operation: allowed ? .copy : .forbidden)
    }

    func dropExited(info: DropInfo) {
        location = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        location = nil
        guard canDrop(), let mode = FileDropRegion.mode(at: info.location, in: size) else { return false }
        guard let urls = droppedFileURLs(from: info) else { return false }
        accept(mode, urls)
        return true
    }

    private func updateFeedback(at point: CGPoint) {
        location = canDrop() && NSEvent.pressedMouseButtons != 0 ? point : nil
    }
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
    let location: CGPoint
    let size: CGSize
    let outputMode: OutputMode

    private static let glow: NSImage? = Bundle.main
        .url(forResource: "DragGlow", withExtension: "png", subdirectory: "Interface")
        .flatMap(NSImage.init(contentsOf:))

    var body: some View {
        ZStack(alignment: .topLeading) {
            Palette.canvas
            region(.original)
            region(.conversion)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func region(_ mode: ImportMode) -> some View {
        let frame = FileDropRegion.bounds(for: mode, in: size)
        let active = mode == FileDropRegion.mode(at: location, in: size)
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
                        .position(x: location.x - frame.minX, y: location.y - frame.minY + 14)
                }
                .clipShape(shape)
            }
            (mode == .original ? ImportArtwork.dropCompression : .dropConversion)
                .view(tint: Palette.compressionSuccess)
                // The SVGs carry 10% opacity. Scale that to 8% in dark mode.
                .opacity(colorScheme == .dark ? 0.8 : 1)
            ImportModeLabel(mode: mode, outputMode: outputMode, titleSize: 18)
        }
        .frame(width: frame.width, height: frame.height)
        .overlay { shape.strokeBorder(Palette.compressionSuccess.opacity(colorScheme == .dark ? 0.28 : 0.20), lineWidth: 1) }
        .position(x: frame.midX, y: frame.midY)
    }
}
