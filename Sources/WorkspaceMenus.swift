import AppKit
import SwiftUI

enum WorkspaceAppearance: String, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色模式"
        case .dark: "深色模式"
        }
    }

    var nativeAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

extension Preset {
    var menuTitle: String {
        switch self {
        case .compact: "更小体积"
        case .balanced: "画质均衡"
        case .quality: "高清画质"
        }
    }
}

private enum WorkspaceIcon: String, CaseIterable {
    case settings = "Settings"
    case arrow = "MenuArrow"
    case checkmark = "MenuCheckmark"

    var size: CGFloat { self == .settings ? 20 : 16 }

    private static let images: [WorkspaceIcon: NSImage] = Dictionary(
        uniqueKeysWithValues: allCases.compactMap { icon in
            guard let url = Bundle.main.url(forResource: icon.rawValue, withExtension: "svg", subdirectory: "Interface"),
                  let image = NSImage(contentsOf: url) else { return nil }
            return (icon, image)
        }
    )

    var view: some View {
        Group {
            if let image = Self.images[self] {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .foregroundStyle(Palette.primary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct MenuRowStyle: ButtonStyle {
    let highlighted: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let fill = enabled && configuration.isPressed ? Palette.controlPressed : (highlighted ? Palette.menuHover : .clear)
        return configuration.label
            .background(fill, in: Capsule())
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
    }
}

struct WorkspaceMenus: View {
    private enum Menu { case quality, settings }
    private enum Action: String {
        case email = "邮件反馈"
        case about = "关于产品"
    }
    private enum Section: String {
        case output = "输出模式"
        case quality = "压缩质量"
        case appearance = "外观设置"
    }

    @ObservedObject var workspace: Workspace
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var menu: Menu?
    @State private var section: Section?
    @State private var hover: Section?
    @State private var hoveredAction: Action?
    @State private var windowID: ObjectIdentifier?
    private let windowInset: CGFloat = 12
    private let presets: [Preset] = [.compact, .balanced, .quality]

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if menu != nil {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: close)
                    .accessibilityHidden(true)
            }
            controls
                .padding(.trailing, windowInset)
                .padding(.top, windowInset)
            if menu == .quality {
                qualityMenu(shadowOffset: 4)
                    .padding(.trailing, windowInset + 56)
                    .padding(.top, windowInset)
            }
            if menu == .settings {
                settingsMenu
                    .padding(.trailing, windowInset)
                    .padding(.top, windowInset)
            }
        }
        .background {
            if menu != nil {
                MenuWindowObserver(windowID: $windowID)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if let window = note.object as? NSWindow, ObjectIdentifier(window) == windowID { close() }
        }
        .onChange(of: workspace.busy) { _, busy in
            if busy { close() }
        }
        .onExitCommand(perform: close)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button {
                open(.quality)
            } label: {
                Text(workspace.preset.menuTitle)
                    .font(.custom("PingFangSC-Regular", size: 14))
                    .foregroundStyle(Palette.primary)
                    .padding(.horizontal, workspace.preset == .compact ? 14 : 16)
                    .frame(height: 44)
            }
            .accessibilityLabel("压缩质量")
            .accessibilityValue(workspace.preset.menuTitle)
            .opacity(menu == nil ? 1 : 0)
            .accessibilityHidden(menu != nil)
            .hoverTooltip("压缩质量")

            Button {
                open(.settings)
            } label: {
                WorkspaceIcon.settings.view
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("设置")
            .opacity(menu == .settings ? 0 : 1)
            .accessibilityHidden(menu == .settings)
            .hoverTooltip("设置")
        }
        .buttonStyle(WorkspaceControlStyle(.header))
        .disabled(workspace.busy)
    }

    private func qualityMenu(shadowOffset: CGFloat) -> some View {
        WorkspaceMenuSurface(shadowOffset: shadowOffset) {
            ForEach(presets) { preset in
                ChoiceRow(title: preset.menuTitle, selected: preset == workspace.preset) {
                    workspace.preset = preset
                    close()
                }
            }
        }
    }

    private var outputMenu: some View {
        WorkspaceMenuSurface(shadowOffset: 2) {
            ForEach(OutputMode.allCases, id: \.self) { mode in
                ChoiceRow(title: mode.rawValue, selected: mode == workspace.outputMode) {
                    workspace.outputMode = mode
                    close()
                }
            }
        }
    }

    private var settingsMenu: some View {
        WorkspaceMenuSurface(shadowOffset: 2) {
            sectionRow(.output)
            sectionRow(.quality)
            sectionRow(.appearance)
            Rectangle()
                .fill(Palette.border)
                .frame(width: 112, height: 1)
                .padding(.vertical, 4)
                .accessibilityHidden(true)
            actionRow(.email, perform: workspace.openFeedback)
            actionRow(.about, perform: workspace.showAboutProduct)
        }
        .background {
            if let section {
                SettingsFlyout(height: section == .output ? 80 : 116, colorScheme: colorScheme) {
                    switch section {
                    case .output: outputMenu
                    case .quality: qualityMenu(shadowOffset: 2)
                    case .appearance: appearanceMenu
                    }
                }
            }
        }
    }

    private func actionRow(_ item: Action, perform action: @escaping () -> Void) -> some View {
        Button {
            close()
            action()
        } label: {
            settingsLabel(item.rawValue, showsArrow: false)
        }
        .buttonStyle(MenuRowStyle(highlighted: hoveredAction == item))
        .onHover { inside in
            if inside {
                hoveredAction = item
                hover = nil
                section = nil
            } else if hoveredAction == item {
                hoveredAction = nil
            }
        }
    }

    private var appearanceMenu: some View {
        WorkspaceMenuSurface(shadowOffset: 2) {
            ForEach(WorkspaceAppearance.allCases, id: \.self) { appearance in
                ChoiceRow(title: appearance.title, selected: appearance == workspace.appearance) {
                    selectAppearance(appearance)
                }
            }
        }
    }

    private func selectAppearance(_ appearance: WorkspaceAppearance) {
        let window = NSApp.windows.first { ObjectIdentifier($0) == windowID }
        close()
        guard workspace.appearance != appearance else { return }
        // Let the settings menu close before capturing the outgoing appearance.
        DispatchQueue.main.async {
            AppearanceReveal.change(to: appearance.nativeAppearance, in: reduceMotion ? nil : window) {
                workspace.appearance = appearance
            }
        }
    }

    private func sectionRow(_ item: Section) -> some View {
        Button {
            section = item
        } label: {
            settingsLabel(item.rawValue, showsArrow: true)
        }
        .buttonStyle(MenuRowStyle(highlighted: (hover ?? section) == item))
        .onHover { inside in
            if inside {
                hover = item
                section = item
            } else if hover == item {
                hover = nil
            }
        }
        .accessibilityValue(section == item ? "已展开" : "已收起")
    }

    private func settingsLabel(_ title: String, showsArrow: Bool) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 0)
            if showsArrow { WorkspaceIcon.arrow.view.rotationEffect(.degrees(90)) }
        }
        .font(.custom("PingFangSC-Regular", size: 14))
        .foregroundStyle(Palette.primary)
        .padding(.horizontal, 12)
        .frame(width: 136, height: 36)
    }

    private func open(_ target: Menu) {
        section = nil
        hover = nil
        menu = target
    }

    private func close() {
        menu = nil
        section = nil
        hover = nil
        hoveredAction = nil
    }
}

struct WorkspaceMenuSurface<Content: View>: View {
    let shadowOffset: CGFloat
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0, content: content)
            .padding(4)
            .background {
                RoundedRectangle(cornerRadius: 22).fill(Palette.raisedSurface)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.05), radius: 12, y: shadowOffset)
            }
    }
}

struct ChoiceRow: View {
    let title: String
    let selected: Bool
    var latin = false
    var width: CGFloat = 128
    var checkmarkSpacing: CGFloat? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            titleText
                .overlay(alignment: .leading) {
                    if selected, let checkmarkSpacing {
                        WorkspaceIcon.checkmark.view.offset(x: -WorkspaceIcon.checkmark.size - checkmarkSpacing)
                    }
                }
                .frame(width: width, height: 36)
                .overlay(alignment: .leading) {
                    if selected, checkmarkSpacing == nil {
                        WorkspaceIcon.checkmark.view.padding(.leading, 12)
                    }
                }
        }
        .buttonStyle(MenuRowStyle(highlighted: hovering))
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var titleText: some View {
        Text(title)
            .font(latin ? .system(size: 14) : .custom("PingFangSC-Regular", size: 14))
            .foregroundStyle(Palette.primary)
    }
}

struct WorkspaceWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> ChromeView { ChromeView() }
    func updateNSView(_ view: ChromeView, context: Context) {}

    final class ChromeView: NSView {
        private static let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        private let buttonInset: CGFloat = 12

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let notifications = NotificationCenter.default
            notifications.removeObserver(self, name: NSWindow.didResizeNotification, object: nil)
            notifications.removeObserver(self, name: NSWindow.didExitFullScreenNotification, object: nil)
            guard let window else { return }
            for name in [NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification] {
                notifications.addObserver(self, selector: #selector(positionWindowButtons), name: name, object: window)
            }
            // SwiftUI finishes configuring the native title bar after attaching this view.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                window.styleMask.insert(.fullSizeContentView)
                window.titleVisibility = .hidden
                window.isMovableByWindowBackground = true
                window.acceptsMouseMovedEvents = true
                window.titlebarAppearsTransparent = true
                window.titlebarSeparatorStyle = .none
                window.backgroundColor = Palette.windowBackground
                for type in Self.buttonTypes {
                    window.standardWindowButton(type)?.isHidden = false
                }
                positionWindowButtons()
            }
        }

        // Apply the inset synchronously after AppKit lays out the title bar on resize.
        @objc private func positionWindowButtons() {
            guard let window, !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton) else { return }
            let closeFrame = close.convert(close.bounds, to: nil)
            let dx = buttonInset - closeFrame.minX
            let dy = window.frame.height - buttonInset - closeFrame.maxY
            guard abs(dx) > 0.01 || abs(dy) > 0.01 else { return }

            for type in Self.buttonTypes {
                guard let button = window.standardWindowButton(type), let parent = button.superview else { continue }
                let frame = button.convert(button.bounds, to: nil).offsetBy(dx: dx, dy: dy)
                button.setFrameOrigin(parent.convert(frame, from: nil).origin)
            }
        }
    }
}

private struct MenuWindowObserver: NSViewRepresentable {
    @Binding var windowID: ObjectIdentifier?

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            if let parent = view.window {
                let id = ObjectIdentifier(parent)
                if windowID != id { windowID = id }
            }
        }
    }
}

// A child panel lets the submenu extend past the window edge without clipping.
private struct SettingsFlyout<Content: View>: NSViewRepresentable {
    let height: CGFloat
    let colorScheme: ColorScheme
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.height = height
        view.host.rootView = AnyView(content().environment(\.colorScheme, colorScheme))
        view.updatePanel()
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: ()) {
        view.hidePanel()
    }

    final class AnchorView: NSView {
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        var height: CGFloat = 80
        private let width: CGFloat = 136
        private let padding: CGFloat = 24
        private var panel: NSPanel?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { hidePanel() } else { updatePanel() }
        }

        override func layout() {
            super.layout()
            updatePanel()
        }

        func updatePanel() {
            guard let parent = window, bounds.width > 0 else { return }
            let anchor = parent.convertToScreen(convert(bounds, to: nil))
            let right = anchor.maxX + 4
            let screen = parent.screen?.visibleFrame ?? anchor
            let opensRight = right + width <= screen.maxX
            let x = opensRight ? right : anchor.minX - 4 - width
            let leading = opensRight ? 4 : padding
            let trailing = opensRight ? padding : 4
            let frame = NSRect(x: x - leading, y: anchor.maxY - height - padding,
                               width: width + leading + trailing, height: height + 2 * padding)
            let hostFrame = NSRect(x: leading, y: padding, width: width, height: height)
            if let panel {
                if panel.frame != frame { panel.setFrame(frame, display: true) }
                host.frame = hostFrame
                return
            }

            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.hidesOnDeactivate = true
            panel.acceptsMouseMovedEvents = true
            host.frame = hostFrame
            panel.contentView?.addSubview(host)
            parent.addChildWindow(panel, ordered: .above)
            panel.orderFront(nil)
            self.panel = panel
        }

        func hidePanel() {
            guard let panel else { return }
            panel.parent?.removeChildWindow(panel)
            host.removeFromSuperview()
            panel.orderOut(nil)
            self.panel = nil
        }
    }
}
