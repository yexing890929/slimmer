import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum FileDropRegion {
    static let inset: CGFloat = 12
    static let shape = RoundedRectangle(cornerRadius: 4, style: .circular)

    static func contains(_ point: CGPoint, in size: CGSize) -> Bool {
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
        return !bounds.isEmpty && shape.path(in: bounds).contains(point)
    }
}

struct WorkspaceFileDrop: DropDelegate {
    @Binding var location: CGPoint?
    let size: CGSize
    let canDrop: () -> Bool
    let accept: (AsyncStream<(Int, URL)>) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        canDrop() && info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
        updateFeedback(at: info.location, allowed: accepts(info.location))
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let allowed = accepts(info.location)
        updateFeedback(at: info.location, allowed: allowed)
        return DropProposal(operation: allowed ? .copy : .forbidden)
    }

    func dropExited(info: DropInfo) {
        location = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        location = nil
        guard accepts(info.location) else { return false }
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        let urls = AsyncStream<(Int, URL)> { continuation in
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
        accept(urls)
        return true
    }

    private func accepts(_ point: CGPoint) -> Bool {
        canDrop() && FileDropRegion.contains(point, in: size)
    }

    private func updateFeedback(at point: CGPoint, allowed: Bool) {
        location = allowed && NSEvent.pressedMouseButtons != 0 ? point : nil
    }
}

struct FileDropFeedback: View {
    let location: CGPoint
    let size: CGSize

    private static let glow: NSImage? = Bundle.main
        .url(forResource: "DragGlow", withExtension: "png", subdirectory: "Interface")
        .flatMap(NSImage.init(contentsOf:))

    var body: some View {
        let mask = FileDropRegion.shape
        let inset = FileDropRegion.inset
        if FileDropRegion.contains(location, in: size) {
            mask
                .fill(Palette.compressionSuccess.opacity(0.10))
                .background {
                    GeometryReader { _ in
                        if let glow = Self.glow {
                            Image(nsImage: glow)
                                .position(x: location.x - inset, y: location.y - inset + 14)
                        }
                    }
                    .clipShape(mask)
                }
                .overlay {
                    mask.strokeBorder(Palette.compressionSuccess.opacity(0.20), lineWidth: 1)
                }
                .padding(inset)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
