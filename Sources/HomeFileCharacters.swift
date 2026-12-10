import AppKit
import SwiftUI

struct HomeFileCharacters: View {
    static let coordinateSpace = "SlimmerHome"

    let pointer: CGPoint?
    let isVisible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var closedEyes: Int?
    @State private var lastBlink: Int?
    @State private var queuedBlink: Int?
    @State private var blinkTask: Task<Void, Never>?

    private static let bodies = artwork("HomeFileCharacters")
    private static let darkBodies = artwork("HomeFileCharactersDark")
    private static let labels = artwork("HomeCharacterLabels")
    private static let eyes = artwork("HomeCharacterEyes")
    private static let darkPictureOutline = Color(red: 116 / 255, green: 116 / 255, blue: 121 / 255)
    private static let folderOutline = Color(red: 253 / 255, green: 188 / 255, blue: 64 / 255)
    private static let characterNames = ["JPG 图片", "PNG 图片", "GIF 图片", "WebP 图片", "HEIC 图片", "文件夹"]

    private var animates: Bool { isVisible && scenePhase == .active && !reduceMotion }
    private var pictureOutline: Color { colorScheme == .dark ? Self.darkPictureOutline : .white }

    var body: some View {
        GeometryReader { geometry in
            let origin = geometry.frame(in: .named(Self.coordinateSpace)).origin
            let layout = characterLayout(from: origin)
            ZStack(alignment: .topLeading) {
                ForEach(Self.characterNames.indices, id: \.self) { character in
                    let left = CGFloat(character) * 48
                    let isFolder = character == Self.characterNames.indices.last
                    let (width, center, scale) = layout[character]
                    let anchor = CGPoint(x: origin.x + center + (22 - width / 2) * scale,
                                         y: origin.y + 60 - 45 * scale)
                    let offset = animates ? gaze(from: anchor, horizontalTravel: isFolder ? 16 : 13) : .zero
                    let bodyShape = RoundedRectangle(cornerRadius: 12, style: .circular)
                    ZStack(alignment: .topLeading) {
                        if let bodies = (colorScheme == .dark ? Self.darkBodies : nil) ?? Self.bodies {
                            Image(nsImage: bodies)
                                .offset(x: -left)
                                .frame(width: width, height: 60, alignment: .topLeading)
                                .clipped()
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        ZStack(alignment: .topLeading) {
                            if isFolder {
                                FolderTab(shift: offset.width)
                                    .fill(Color(red: 253 / 255, green: 159 / 255, blue: 64 / 255))
                                    .clipShape(bodyShape)
                            }
                            if !isFolder, let labels = Self.labels {
                                Image(nsImage: labels)
                                    .offset(x: -left)
                                    .frame(width: width, height: 60, alignment: .topLeading)
                                    .clipped()
                                    .offset(offset)
                                    .clipShape(bodyShape)
                            }
                            if let eyes = Self.eyes {
                                outlinedEyes(eyes, closed: closedEyes == character,
                                             color: isFolder ? Self.folderOutline : pictureOutline)
                                    .rotationEffect(.degrees(isFolder ? offset.width * 0.55 : 0))
                                    .position(x: 22 + offset.width, y: 15 + offset.height)
                            }
                        }
                        .frame(width: width, height: 60)
                        .animation(animates ? .easeOut(duration: 0.16) : nil, value: offset)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)

                        Button { requestBlink(character, queueIfBusy: true) } label: {
                            Color.clear
                                .frame(width: width, height: 60)
                                .contentShape(bodyShape)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Self.characterNames[character])
                        .accessibilityHint("让这个形象眨眼")
                    }
                    .frame(width: width, height: 60)
                    .scaleEffect(scale, anchor: .bottom)
                    .position(x: center, y: 30)
                    .animation(animates ? .easeOut(duration: 0.18) : nil, value: center)
                    .animation(animates ? .easeOut(duration: 0.18) : nil, value: scale)
                }
            }
        }
        .frame(width: 320, height: 60)
        .disabled(!animates)
        .task(id: animates) {
            guard animates else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(Int.random(in: 2400...4800)))
                } catch { return }
                if let character = Self.characterNames.indices.filter({ $0 != lastBlink }).randomElement() {
                    requestBlink(character, queueIfBusy: false)
                }
            }
        }
        .onChange(of: animates) { _, active in
            if !active { resetBlink() }
        }
        .onDisappear(perform: resetBlink)
    }

    private func characterLayout(from origin: CGPoint) -> [(width: CGFloat, center: CGFloat, scale: CGFloat)] {
        let widths: [CGFloat] = [44, 44, 44, 44, 44, 80]
        let mouse = animates ? pointer : nil
        let localX = (mouse?.x ?? origin.x) - origin.x
        let localY = (mouse?.y ?? origin.y) - origin.y
        let verticalDistance = max(0, -localY, localY - 60)
        let influence = mouse == nil ? 0 : max(0, 1 - verticalDistance / 24)
        let scales = widths.enumerated().map { index, width in
            let distance = abs(localX - (CGFloat(index) * 48 + width / 2))
            let proximity = max(0, 1 - distance / 102)
            let falloff = proximity * proximity * (3 - 2 * proximity)
            return 1 + 0.30 * influence * falloff
        }
        // Center the expanded strip and keep the gap between neighboring characters fixed.
        let extraWidth = zip(widths, scales).reduce(CGFloat.zero) { $0 + $1.0 * ($1.1 - 1) }
        var left = -extraWidth / 2
        return zip(widths, scales).map { width, scale in
            let scaledWidth = width * scale
            let center = left + scaledWidth / 2
            left += scaledWidth + 4
            return (width, center, scale)
        }
    }

    private func outlinedEyes(_ eyes: NSImage, closed: Bool, color: Color) -> some View {
        let horizontalScale: CGFloat = closed ? 1.08 : 1
        let verticalScale: CGFloat = closed ? 0.14 : 1
        let outline: CGFloat = 3
        // The SVG has two 4 × 10 pt capsules with a 4 pt gap.
        let width = 4 * horizontalScale + 2 * outline
        let height = 10 * verticalScale + 2 * outline
        return Image(nsImage: eyes)
            .scaleEffect(x: horizontalScale, y: verticalScale)
            .background {
                HStack(spacing: 4 * horizontalScale - 2 * outline) {
                    Capsule(style: .circular).fill(color).frame(width: width, height: height)
                    Capsule(style: .circular).fill(color).frame(width: width, height: height)
                }
            }
    }

    private func gaze(from anchor: CGPoint, horizontalTravel: CGFloat) -> CGSize {
        guard let pointer else { return .zero }
        let x = (pointer.x - anchor.x) / 96
        let y = (pointer.y - anchor.y) / 78
        let extent = max(1, hypot(x, y))
        return CGSize(width: horizontalTravel * x / extent, height: 12 * y / extent)
    }

    private func requestBlink(_ character: Int, queueIfBusy: Bool) {
        guard animates else { return }
        guard blinkTask == nil else {
            if queueIfBusy { queuedBlink = character }
            return
        }
        blinkTask = Task { @MainActor in
            var next = character
            while !Task.isCancelled {
                lastBlink = next
                withAnimation(.easeIn(duration: 0.06)) { closedEyes = next }
                do {
                    try await Task.sleep(for: .milliseconds(90))
                    withAnimation(.easeOut(duration: 0.12)) { closedEyes = nil }
                    try await Task.sleep(for: .milliseconds(140))
                } catch { return }
                guard let queuedBlink else { break }
                next = queuedBlink
                self.queuedBlink = nil
            }
            blinkTask = nil
        }
    }

    private func resetBlink() {
        blinkTask?.cancel()
        blinkTask = nil
        queuedBlink = nil
        closedEyes = nil
    }

    private static func artwork(_ name: String) -> NSImage? {
        Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "Interface")
            .flatMap(NSImage.init(contentsOf:))
    }
}

private struct FolderTab: Shape {
    var shift: CGFloat

    var animatableData: CGFloat {
        get { shift }
        set { shift = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let right = rect.maxX
        let movingEdge = rect.minX + shift
        let top = rect.minY
        // The right corner stays attached to the folder while the left slope follows the eyes.
        return Path { path in
            path.move(to: CGPoint(x: right - 12, y: top))
            path.addCurve(to: CGPoint(x: right, y: top + 12),
                          control1: CGPoint(x: right - 5.3728, y: top),
                          control2: CGPoint(x: right, y: top + 5.3727))
            path.addLine(to: CGPoint(x: right, y: top + 24))
            path.addCurve(to: CGPoint(x: right - 8, y: top + 16),
                          control1: CGPoint(x: right, y: top + 19.5817),
                          control2: CGPoint(x: right - 3.5817, y: top + 16))
            path.addLine(to: CGPoint(x: movingEdge + 60.9443, y: top + 16))
            path.addCurve(to: CGPoint(x: movingEdge + 53.7881, y: top + 11.5771),
                          control1: CGPoint(x: movingEdge + 57.9141, y: top + 16),
                          control2: CGPoint(x: movingEdge + 55.1432, y: top + 14.2875))
            path.addLine(to: CGPoint(x: movingEdge + 51.3164, y: top + 6.63379))
            path.addCurve(to: CGPoint(x: movingEdge + 40.583, y: top),
                          control1: CGPoint(x: movingEdge + 49.2837, y: top + 2.56826),
                          control2: CGPoint(x: movingEdge + 45.1284, y: top))
            path.closeSubpath()
        }
    }
}
