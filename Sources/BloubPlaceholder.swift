import SwiftUI

struct BloubPlaceholder: View {
    let color: Color
    let isDropTarget: Bool
    let gaze: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activeGaze: CGSize { reduceMotion ? .zero : gaze }

    var body: some View {
        ZStack {
            Self.pebble.fill(color)

            HStack(spacing: 8) {
                eye
                eye
            }
            .offset(x: 2 + activeGaze.width * 12,
                    y: (isDropTarget ? 1 : -2) + activeGaze.height * 12)
        }
        .frame(width: 76, height: 76)
        .rotationEffect(.degrees(activeGaze.width * 10))
        .offset(x: activeGaze.width * 4, y: activeGaze.height * 4)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: activeGaze)
        .scaleEffect(x: isDropTarget ? 1.07 : 1, y: isDropTarget ? 0.93 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isDropTarget)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var eye: some View {
        Capsule()
            .fill(.white)
            .frame(width: 7, height: 17)
            .rotationEffect(.degrees(-16))
    }

    // Ports Bloub's galet radius profile (src/bot/skins.ts, MIT).
    private static let pebble: Path = {
        let samples = 96
        let radii = (0..<samples).map { index -> Double in
            let angle = Double(index) * 2 * .pi / Double(samples)
            return 1 + 0.075 * cos(2 * angle + 0.5) + 0.035 * cos(3 * angle + 2.1)
        }
        let scale = 34 / (radii.max() ?? 1)
        return Path { path in
            for (index, radius) in radii.enumerated() {
                let angle = Double(index) * 2 * .pi / Double(samples)
                let point = CGPoint(x: 38 + scale * radius * cos(angle),
                                    y: 38 + scale * radius * sin(angle))
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.closeSubpath()
        }
    }()
}
