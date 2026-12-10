import SwiftUI

struct WorkspaceActionButton: View {
    static let height: CGFloat = 44

    let title: String
    var count: Int? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title)
                if let count {
                    HStack(alignment: .firstTextBaseline, spacing: 0.5) {
                        Text(verbatim: "(")
                        Text(verbatim: String(count))
                            .font(.system(size: 14, weight: .regular))
                        Text(verbatim: ")")
                    }
                    .fixedSize()
                }
            }
            .font(.custom("PingFangSC-Regular", size: 14))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: 128, height: Self.height)
        }
        .accessibilityLabel(count.map { "\(title) (\($0))" } ?? title)
        .buttonStyle(WorkspaceControlStyle(.action, cornerRadius: 22))
    }
}

struct WorkspaceControlStyle: ButtonStyle {
    enum Kind { case header, toolbar, editor, action }

    let kind: Kind
    let dimsWhenDisabled: Bool
    let cornerRadius: CGFloat?
    let showsShadow: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var colorScheme

    init(_ kind: Kind, dimsWhenDisabled: Bool = true, cornerRadius: CGFloat? = nil, showsShadow: Bool = true) {
        self.kind = kind
        self.dimsWhenDisabled = dimsWhenDisabled
        self.cornerRadius = cornerRadius
        self.showsShadow = showsShadow
    }

    func makeBody(configuration: Configuration) -> some View {
        let dark = colorScheme == .dark
        return Surface(kind: kind, enabled: enabled, pressed: configuration.isPressed, dark: dark,
                opacity: enabled || kind == .editor || (kind == .action && dark) || !dimsWhenDisabled ? 1 : 0.5,
                cornerRadius: cornerRadius, showsShadow: showsShadow, label: configuration.label)
    }

    private struct Surface<Label: View>: View {
        let kind: Kind
        let enabled: Bool
        let pressed: Bool
        let dark: Bool
        let opacity: Double
        let cornerRadius: CGFloat?
        let showsShadow: Bool
        let label: Label
        @State private var hovering = false

        private var interactionFill: Color {
            if enabled && pressed { return Palette.controlPressed }
            if enabled && hovering { return Palette.controlHover }
            return .clear
        }

        var body: some View {
            label
                .foregroundStyle(kind == .action ? (dark && !enabled ? Palette.tertiary : Palette.onPrimary) : Palette.primary)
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
                shape.fill(Palette.surface)
                    .overlay { shape.fill(interactionFill).padding(4) }
            case .toolbar:
                shape.fill(Palette.surface)
                    .shadow(color: dark ? .black.opacity(0.25) : Palette.primary.opacity(0.08), radius: 6, y: 2)
                    .overlay { shape.fill(interactionFill).padding(4) }
                    .overlay { shape.strokeBorder(Palette.border, lineWidth: 0.5) }
            case .editor:
                shape.fill(interactionFill)
            case .action:
                let actionShape = if let cornerRadius {
                    AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .circular))
                } else {
                    AnyShape(shape)
                }
                let shade: Double = enabled ? (pressed ? (dark ? 0.16 : 0.20) : (hovering ? (dark ? 0.08 : 0.10) : 0)) : 0
                actionShape.fill(dark && !enabled ? Palette.disabledActionSurface : Palette.primary)
                    .shadow(color: (dark ? Color.black : Palette.primary).opacity(showsShadow ? (dark ? 0.25 : 0.08) : 0), radius: 6, y: 2)
                    .overlay {
                        actionShape.fill(Palette.onPrimary.opacity(shade))
                    }
            }
        }
    }
}
