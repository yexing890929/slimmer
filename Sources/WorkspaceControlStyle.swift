import SwiftUI

struct WorkspaceControlStyle: ButtonStyle {
    enum Kind { case header, toolbar, editor, action }

    let kind: Kind
    let dimsWhenDisabled: Bool
    let cornerRadius: CGFloat?
    @Environment(\.isEnabled) private var enabled

    init(_ kind: Kind, dimsWhenDisabled: Bool = true, cornerRadius: CGFloat? = nil) {
        self.kind = kind
        self.dimsWhenDisabled = dimsWhenDisabled
        self.cornerRadius = cornerRadius
    }

    func makeBody(configuration: Configuration) -> some View {
        Surface(kind: kind, enabled: enabled, pressed: configuration.isPressed,
                opacity: enabled || kind == .editor || !dimsWhenDisabled ? 1 : 0.5,
                cornerRadius: cornerRadius, label: configuration.label)
    }

    private struct Surface<Label: View>: View {
        let kind: Kind
        let enabled: Bool
        let pressed: Bool
        let opacity: Double
        let cornerRadius: CGFloat?
        let label: Label
        @State private var hovering = false

        private var interactionFill: Color {
            if enabled && pressed { return Palette.controlPressed }
            if enabled && hovering { return Palette.canvas }
            return .clear
        }

        var body: some View {
            label
                .background { surface }
                .contentShape(Rectangle())
                .opacity(opacity)
                .onHover { hovering = $0 }
        }

        @ViewBuilder
        private var surface: some View {
            let shape = Capsule()
            switch kind {
            case .header:
                shape.fill(.white)
                    .overlay { shape.fill(interactionFill).padding(4) }
            case .toolbar:
                shape.fill(.white)
                    .shadow(color: Palette.primary.opacity(0.08), radius: 6, y: 2)
                    .overlay { shape.fill(interactionFill).padding(4) }
                    .overlay { shape.strokeBorder(Palette.resultsControlBorder, lineWidth: 0.5) }
            case .editor:
                shape.fill(interactionFill)
            case .action:
                let actionShape = if let cornerRadius {
                    AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .circular))
                } else {
                    AnyShape(shape)
                }
                actionShape.fill(Palette.primary)
                    .shadow(color: Palette.primary.opacity(0.08), radius: 6, y: 2)
                    .overlay {
                        actionShape.fill(.white.opacity(enabled ? (pressed ? 0.20 : (hovering ? 0.10 : 0)) : 0))
                    }
            }
        }
    }
}
