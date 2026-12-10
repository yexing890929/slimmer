import AppKit
import SwiftUI

extension View {
    @ViewBuilder
    func hoverTooltip(_ text: String?, isHovered: Bool? = nil) -> some View {
        if let text {
            modifier(HoverTooltip(text: text, isHovered: isHovered))
        } else {
            self
        }
    }

    func tooltipLayer() -> some View {
        overlayPreferenceValue(TooltipPreference.self) { target in
            if let target {
                GeometryReader { geometry in
                    TooltipDisplay(target: target, anchor: geometry[target.bounds], size: geometry.size)
                        .id(target.id)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

private struct HoverTooltip: ViewModifier {
    let text: String
    let isHovered: Bool?
    @State private var hoverID: UUID?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                if isHovered == nil { updateHover(inside) }
            }
            .onChange(of: isHovered, initial: true) { _, hovered in
                if let hovered { updateHover(hovered) }
            }
            .transformAnchorPreference(key: TooltipPreference.self, value: .bounds) { target, bounds in
                // A tooltip on a nested control takes precedence over its enclosing view.
                guard target == nil, let hoverID else { return }
                target = TooltipTarget(id: hoverID, text: text, bounds: bounds)
            }
    }

    private func updateHover(_ inside: Bool) {
        hoverID = inside ? UUID() : nil
    }
}

private struct TooltipTarget {
    let id: UUID
    let text: String
    let bounds: Anchor<CGRect>
}

private struct TooltipPreference: PreferenceKey {
    static let defaultValue: TooltipTarget? = nil

    static func reduce(value: inout TooltipTarget?, nextValue: () -> TooltipTarget?) {
        if let next = nextValue() { value = next }
    }
}

private struct TooltipDisplay: View {
    let target: TooltipTarget
    let anchor: CGRect
    let size: CGSize
    @State private var bubbleSize = CGSize.zero
    @State private var visible = false
    @State private var dismissed = false
    @State private var eventMonitor: Any?

    var body: some View {
        let edgeInset: CGFloat = 4
        let gap: CGFloat = 4
        let padding = TooltipBubble.shadowPadding
        let viewport = CGRect(origin: .zero, size: size)
        let targetRect = anchor.intersection(viewport)
        let height = bubbleSize.height
        let width = bubbleSize.width
        let above = targetRect.minY - gap - height + padding >= edgeInset
        let x = min(max(targetRect.midX, edgeInset + width / 2), size.width - edgeInset - width / 2)
        let y = above ? targetRect.minY - gap + padding - height / 2
            : targetRect.maxY + gap - padding + height / 2
        let arrowLimit = max(0, width / 2 - padding - 11)
        let arrowOffset = min(max(targetRect.midX - x, -arrowLimit), arrowLimit)

        if !targetRect.isEmpty {
            TooltipBubble(text: target.text, above: above, arrowOffset: arrowOffset,
                          availableWidth: size.width - 2 * edgeInset)
                .fixedSize()
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { bubbleSize = $0 }
                .position(x: x, y: y)
                .opacity(visible && !dismissed && width > 0 ? 1 : 0)
                .task {
                    guard !dismissed, !target.text.isEmpty else { return }
                    do {
                        try await Task.sleep(for: .milliseconds(480))
                        guard !dismissed, NSEvent.pressedMouseButtons == 0 else { return }
                        visible = true
                    } catch {}
                }
                .onAppear {
                    eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [
                        .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown
                    ]) { event in
                        dismissed = true
                        return event
                    }
                }
                .onDisappear {
                    if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
                    eventMonitor = nil
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                    dismissed = true
                }
        }
    }
}

private struct TooltipBubble: View {
    static let shadowPadding: CGFloat = 8
    let text: String
    let above: Bool
    let arrowOffset: CGFloat
    let availableWidth: CGFloat
    private let textInset: CGFloat = 8

    @Environment(\.colorScheme) private var colorScheme

    private var textWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 11, weight: .regular)
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        let maximum = max(0, availableWidth - 2 * (Self.shadowPadding + textInset))
        return min(maximum, ceil(width) + 1)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !above { arrow }
            Text(verbatim: text)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(Palette.onPrimary)
                .lineLimit(3)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: textWidth, alignment: .leading)
                .padding(.horizontal, textInset)
                .padding(.vertical, 5)
                .background(Palette.primary, in: RoundedRectangle(cornerRadius: 5))
            if above { arrow }
        }
        .compositingGroup()
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.20), radius: 5, y: 2)
        .padding(Self.shadowPadding)
        .accessibilityHidden(true)
    }

    private var arrow: some View {
        Path { path in
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: 12, y: 0))
            path.addLine(to: CGPoint(x: 6, y: 6))
            path.closeSubpath()
        }
        .fill(Palette.primary)
        .frame(width: 12, height: 6)
        .scaleEffect(x: 1, y: above ? 1 : -1)
        .offset(x: arrowOffset)
    }
}
