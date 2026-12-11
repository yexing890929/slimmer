import AppKit
import SwiftUI

enum ImportChoice {
    case mode
    case format(canGoBack: Bool)

    var isChoosingMode: Bool {
        if case .mode = self { return true }
        return false
    }

    var isChoosingFormat: Bool {
        if case .format = self { return true }
        return false
    }

    var canGoBack: Bool {
        if case let .format(canGoBack) = self { return canGoBack }
        return false
    }
}

enum ImportMode {
    case original, conversion

    func title(outputMode: OutputMode) -> String {
        switch self {
        case .original: "原格式压缩，\(outputMode.rawValue)"
        case .conversion: "压缩并转换"
        }
    }

    var detail: String {
        switch self {
        case .original: "保持原有图片格式，稳妥压缩"
        case .conversion: "自由定义压缩质量及转换格式"
        }
    }
}

enum ImportModeSplit {
    static let gap: CGFloat = 8
    static let duration: TimeInterval = 0.24

    static func leftShare(for mode: ImportMode?) -> CGFloat {
        switch mode {
        case .original: return 500.0 / 888
        case .conversion: return 388.0 / 888
        case nil: return 0.5
        }
    }
}

struct ImportModeLabel: View {
    let mode: ImportMode
    let outputMode: OutputMode
    let titleSize: CGFloat
    var titleFontName = "PingFangSC-Medium"

    var body: some View {
        VStack(spacing: 4) {
            Text(mode.title(outputMode: outputMode))
                .font(.custom(titleFontName, size: titleSize))
                .foregroundStyle(Palette.primary)
            Text(mode.detail)
                .font(.custom("PingFangSC-Regular", size: 14))
                .foregroundStyle(Palette.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

enum ImportArtwork: String, CaseIterable {
    case dropCompression = "DropCompression", dropConversion = "DropConversion"
    case compression = "ModeCompression", conversion = "ModeConversion"
    case compressionActive = "ModeCompressionActive"
    case close = "PanelClose", back = "PanelBack", tagArrow = "FormatTagArrow"
    case sizeArrow = "ImportSizeArrow", sizeRadioOn = "ImportSizeRadioOn", sizeRadioOff = "ImportSizeRadioOff"
    case backHover = "PanelBackHover", backPressed = "PanelBackPressed"
    case closeHover = "PanelCloseHover", closePressed = "PanelClosePressed"
    case info = "PanelInfo", infoHover = "PanelInfoHover"

    private static let images = Dictionary(uniqueKeysWithValues: allCases.compactMap { artwork in
        Bundle.main.url(forResource: artwork.rawValue, withExtension: "svg", subdirectory: "Interface")
            .flatMap(NSImage.init(contentsOf:)).map { (artwork, $0) }
    })

    @ViewBuilder
    func view(tint: Color? = nil) -> some View {
        if let image = Self.images[self] {
            if let tint {
                Image(nsImage: image).renderingMode(.template).foregroundStyle(tint).accessibilityHidden(true)
            } else {
                Image(nsImage: image).accessibilityHidden(true)
            }
        }
    }
}

struct ImportChoicePanel: View {
    let choice: ImportChoice
    @ObservedObject var workspace: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var unitMenuOpen = false
    @State private var contentHeight: CGFloat?
    @State private var sizeExpansion: CGFloat = 0
    @State private var returningFromSize = false
    private let cardsHeight: CGFloat = 224
    private let bottomInset: CGFloat = 12

    private var cardsTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(insertion: .move(edge: .bottom), removal: .opacity)
    }

    private var cardsAnimation: Animation {
        if reduceMotion { return .easeInOut(duration: 0.18) }
        if choice.isChoosingMode, returningFromSize { return importHeightAnimation }
        return .timingCurve(0.30, 0.04, 0.20, 1, duration: 0.28)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack(alignment: .top) {
                Group {
                    if choice.isChoosingMode {
                        ImportModeCards(workspace: workspace)
                            .frame(height: cardsHeight)
                            .padding(.bottom, bottomInset)
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                                updateContentHeight(height, resetExpansion: true)
                            }
                    } else {
                        ImportOptions(workspace: workspace, unitMenuOpen: $unitMenuOpen,
                                      sizeExpansion: $sizeExpansion) { updateContentHeight($0) }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .id(choice.isChoosingMode)
                .transition(cardsTransition)
                .zIndex(1)
            }
            .animation(cardsAnimation, value: choice.isChoosingMode)
            .frame(height: contentHeight.map { $0 + sizeExpansion }, alignment: .top)
            .clipped()
            .padding(.horizontal, 12)
        }
        .foregroundStyle(Palette.primary)
        .background(Palette.panel, in: UnevenRoundedRectangle(topLeadingRadius: choice.isChoosingMode ? 16 : 12,
                                                              topTrailingRadius: choice.isChoosingMode ? 16 : 12))
    }

    private var header: some View {
        HStack {
            ZStack(alignment: .leading) {
                Text("选择压缩模式")
                    .accessibilityAddTraits(.isHeader)
                    .padding(.leading, 12)
                    .opacity(choice.isChoosingMode ? 1 : 0)
                    .animation(choice.isChoosingMode ? .easeOut(duration: 0.12).delay(0.07) : .easeOut(duration: 0.09),
                               value: choice.isChoosingMode)
                    .accessibilityHidden(!choice.isChoosingMode)

                HStack(spacing: 5) {
                    if choice.isChoosingMode || choice.canGoBack {
                        navigationButton(.back, hover: .backHover, pressed: .backPressed,
                                         title: "返回", action: returnToMode)
                    }
                    Text("压缩质量及转换格式")
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.leading, choice.isChoosingFormat && !choice.canGoBack ? 12 : 5)
                .opacity(choice.isChoosingFormat ? 1 : 0)
                .animation(.easeOut(duration: 0.09), value: choice.isChoosingFormat)
                .allowsHitTesting(choice.isChoosingFormat)
                .accessibilityHidden(!choice.isChoosingFormat)
            }
            .font(.custom("PingFangSC-Medium", size: 14))
            Spacer(minLength: 0)
            WorkspacePanelCloseButton(handlesEscape: !unitMenuOpen, action: workspace.dismissImportChoice)
        }
        .padding(.trailing, 5)
        .frame(height: 44)
        .clipped()
    }

    private func returnToMode() {
        unitMenuOpen = false
        returningFromSize = sizeExpansion > 0
        if returningFromSize {
            // Start the height change in the same transaction as the cards' transition.
            withAnimation(reduceMotion ? nil : importHeightAnimation) {
                contentHeight = cardsHeight + bottomInset
                sizeExpansion = 0
                workspace.returnToImportMode()
            }
        } else {
            workspace.returnToImportMode()
        }
    }

    private func updateContentHeight(_ height: CGFloat, resetExpansion: Bool = false) {
        withAnimation(reduceMotion || contentHeight == nil ? nil : importHeightAnimation) {
            contentHeight = height
            if resetExpansion { sizeExpansion = 0 }
        }
    }

    private func navigationButton(_ icon: ImportArtwork, hover: ImportArtwork, pressed: ImportArtwork,
                                  title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            icon.view(tint: Palette.primary)
        }
        .buttonStyle(ImportNavigationStyle(hover: hover, pressed: pressed))
        .accessibilityLabel(title)
    }
}

private struct ImportModeCards: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover: FileDropHover?
    @State private var dropSession = FileDropSession()
    @State private var animating = false

    var body: some View {
        GeometryReader { geometry in
            let availableWidth = max(0, geometry.size.width - ImportModeSplit.gap)
            TimelineView(.animation(paused: !animating)) { _ in
                let leftWidth = availableWidth * (hover?.leftShare(at: .now) ?? 0.5)
                HStack(spacing: ImportModeSplit.gap) {
                    card(.original, width: leftWidth)
                    card(.conversion, width: availableWidth - leftWidth)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard !dropSession.showsPreview else { return }
                switch phase {
                case .active(let point):
                    if NSEvent.pressedMouseButtons == 0 { updateHover(at: point, in: geometry.size) }
                case .ended:
                    resetHover(in: geometry.size)
                }
            }
            .onDrop(of: [.fileURL], delegate: WorkspaceFileDrop(
                session: Binding(get: { dropSession }, set: { session in
                    dropSession = session
                    if session.showsPreview { hover = session.hover }
                    else { resetHover(in: geometry.size) }
                }), size: geometry.size, reduceMotion: reduceMotion, inset: 0, initialHover: hover,
                canDrop: { workspace.canDropOnModeCard }, accept: workspace.receiveModeCardDrop
            ))
            .task(id: dropSession.showsPreview) {
                guard dropSession.showsPreview, await waitForUnreportedFileDragEnd() else { return }
                dropSession.showsPreview = false
                resetHover(in: geometry.size)
            }
        }
        .task(id: hover?.transitionEnd) {
            let remaining = hover?.transitionEnd?.timeIntervalSinceNow ?? 0
            animating = remaining > 0
            if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
            if !Task.isCancelled { animating = false }
        }
    }

    private func updateHover(at point: CGPoint, in size: CGSize) {
        let now = Date.now
        var feedback = hover ?? FileDropHover(location: point, size: size, now: now, animate: !reduceMotion, inset: 0)
        feedback.move(to: point, in: size, now: now, animate: !reduceMotion)
        hover = feedback
    }

    private func resetHover(in size: CGSize) {
        guard hover != nil else { return }
        updateHover(at: CGPoint(x: -1, y: -1), in: size)
    }

    private func card(_ mode: ImportMode, width: CGFloat) -> some View {
        Button { workspace.chooseImportMode(mode) } label: {
            ImportModeLabel(mode: mode, outputMode: workspace.outputMode, titleSize: 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(ImportCardStyle(artwork: mode, highlighted: hover?.activeMode == mode))
        .frame(width: width)
    }
}

struct WorkspacePanelCloseButton: View {
    var handlesEscape = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ImportArtwork.close.view(tint: Palette.primary)
        }
        .buttonStyle(ImportNavigationStyle(hover: .closeHover, pressed: .closePressed))
        .accessibilityLabel("关闭")
        .keyboardShortcut(handlesEscape ? .cancelAction : nil)
    }
}

private struct ImportNavigationStyle: ButtonStyle {
    let hover: ImportArtwork
    let pressed: ImportArtwork

    func makeBody(configuration: Configuration) -> some View {
        Surface(label: configuration.label, hover: hover, pressed: pressed, isPressed: configuration.isPressed)
    }

    private struct Surface<Label: View>: View {
        let label: Label
        let hover: ImportArtwork
        let pressed: ImportArtwork
        let isPressed: Bool
        @Environment(\.colorScheme) private var colorScheme
        @State private var isHovered = false

        var body: some View {
            label
                .frame(width: 36, height: 36)
                .background {
                    if colorScheme == .dark && (isPressed || isHovered) {
                        Circle().fill(isPressed ? Palette.controlPressed : Palette.controlHover)
                    }
                }
                .overlay {
                    if colorScheme == .light {
                        Group {
                            if isPressed {
                                pressed.view()
                            } else if isHovered {
                                hover.view()
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
        }
    }
}

private struct ImportCardStyle: ButtonStyle {
    var artwork: ImportMode?
    var highlighted = false

    func makeBody(configuration: Configuration) -> some View {
        Card(label: configuration.label, artwork: artwork, pressed: configuration.isPressed, highlighted: highlighted)
    }

    private struct Card<Label: View>: View {
        let label: Label
        let artwork: ImportMode?
        let pressed: Bool
        let highlighted: Bool
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let active = enabled && (highlighted || pressed)
            let shape = RoundedRectangle(cornerRadius: 12)
            label
                .background {
                    let opacity = pressed ? 0.08 : 0.15
                    shape.fill(active ? Palette.compressionSuccess.opacity(opacity) : Palette.surface)
                    if let artwork {
                        switch artwork {
                        case .original:
                            if active && colorScheme == .dark {
                                ImportArtwork.compression.view(tint: Palette.compressionSuccess.opacity(0.08))
                            } else {
                                (active ? ImportArtwork.compressionActive : .compression)
                                    .view(tint: active ? Palette.compressionSuccess : Palette.modeArtwork)
                            }
                        case .conversion:
                            let artworkOpacity = colorScheme == .dark && !pressed ? 0.08 : 0.12
                            ImportArtwork.conversion
                                .view(tint: active ? Palette.compressionSuccess.opacity(artworkOpacity) : Palette.modeArtwork)
                        }
                    }
                    shape.strokeBorder(Palette.compressionSuccess.opacity(active ? (colorScheme == .dark ? 0.28 : 0.20) : 0), lineWidth: 1)
                }
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.45)
                .compositingGroup()
        }
    }
}


let importHeightAnimation = Animation.timingCurve(0.42, 0, 0.25, 1, duration: 0.32)

private struct ImportOptions: View {
    @ObservedObject var workspace: Workspace
    @Binding var unitMenuOpen: Bool
    @Binding var sizeExpansion: CGFloat
    let reportContentHeight: (CGFloat) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var quality: ImportQualityChoice
    @State private var format: ImageFormat?
    @State private var sizeDraft = TargetSizeDraft()
    @FocusState private var sizeFocused: Bool
    @State private var qualityHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var sizeControlsHeight: CGFloat = 0
    private let sectionSpacing: CGFloat = 8
    private let topInset: CGFloat = 4
    private let bottomInset: CGFloat = 12

    init(workspace: Workspace, unitMenuOpen: Binding<Bool>, sizeExpansion: Binding<CGFloat>,
         reportContentHeight: @escaping (CGFloat) -> Void) {
        self.workspace = workspace
        _unitMenuOpen = unitMenuOpen
        _sizeExpansion = sizeExpansion
        self.reportContentHeight = reportContentHeight
        _quality = State(initialValue: .preset(workspace.preset))
    }

    private var settings: ImportProcessing? {
        switch quality {
        case .none: return format.map { _ in ImportProcessing(format: format, quality: .none) }
        case .preset(let preset): return ImportProcessing(format: format, quality: .preset(preset))
        case .size:
            return sizeDraft.limit.map { ImportProcessing(format: format, quality: .limit($0)) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            qualitySection
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { qualityHeight = $0 }
            TargetSizeControls(draft: $sizeDraft, unitMenuOpen: $unitMenuOpen,
                               focused: $sizeFocused, active: quality == .size)
                .padding(.top, sectionSpacing)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                    sizeControlsHeight = height
                    if quality == .size {
                        withAnimation(reduceMotion ? nil : importHeightAnimation) { sizeExpansion = height }
                    }
                }
                .frame(height: sizeExpansion, alignment: .bottom)
                .clipped()
                .opacity(quality == .size ? 1 : 0)
                .disabled(quality != .size)
                .allowsHitTesting(quality == .size)
                .accessibilityHidden(quality != .size)
            formatSection
                .padding(.top, sectionSpacing)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { footerHeight = $0 }
        }
        .padding(.top, topInset)
        .padding(.bottom, bottomInset)
        .onChange(of: qualityHeight + footerHeight) { _, height in
            if qualityHeight > 0, footerHeight > 0 { reportContentHeight(height + topInset + bottomInset) }
        }
        .background {
            Palette.panel.onTapGesture { sizeFocused = false }
        }
        .targetSizeOverlay(active: quality == .size, menuOpen: $unitMenuOpen, unitSelection: $sizeDraft.unit)
        .onDrop(of: [.fileURL], delegate: ImportCardDrop(
            isTargeted: .constant(false), canDrop: { workspace.canDropOnImportOptions },
            accept: workspace.appendImportDrop
        ))
    }

    private var qualitySection: some View {
        VStack(alignment: .leading, spacing: sectionSpacing) {
            sectionTitle("压缩质量")
            HStack(spacing: 8) {
                qualityOption("不压缩", .none)
                ForEach([Preset.compact, .balanced, .quality]) { preset in
                    qualityOption(preset.menuTitle, .preset(preset))
                }
                qualityOption("指定大小", .size)
                    .anchorPreference(key: ImportSizeBounds.self, value: .bounds) { [.option: $0] }
            }
        }
    }

    private var formatSection: some View {
        VStack(alignment: .leading, spacing: sectionSpacing) {
            sectionTitle("转换格式")
                .padding(.top, 8)
            HStack(spacing: 8) {
                ProcessingOption("保留当前格式", selected: format == nil) { selectFormat(nil) }
                ForEach(ImageFormat.conversionTargets, id: \.self) { target in
                    ProcessingOption(target.rawValue, selected: target == format, latin: true) { selectFormat(target) }
                        .disabled(!target.canEncode)
                        .help(target.canEncode ? "" : "当前 macOS 不支持 \(target.rawValue) 编码")
                }
            }
            WorkspaceActionButton(title: "开始处理") {
                if let settings {
                    sizeFocused = false
                    workspace.startImportProcessing(settings)
                }
            }
            .disabled(settings == nil)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.top, 8)
        }
    }

    private func selectFormat(_ target: ImageFormat?) {
        sizeFocused = false
        format = target
    }

    private func qualityOption(_ label: String, _ choice: ImportQualityChoice) -> some View {
        ProcessingOption(label, selected: quality == choice) {
            if quality == .size, choice == .size { sizeFocused = true }
            withAnimation(reduceMotion ? nil : importHeightAnimation) {
                quality = choice
                sizeExpansion = choice == .size ? sizeControlsHeight : 0
            }
            if choice != .size {
                unitMenuOpen = false
                sizeFocused = false
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.custom("PingFangSC-Medium", size: 14))
            .frame(height: 20, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

}

struct TargetSizeDraft {
    var size = ""
    var unit = SizeUnit.kb
    var allowsResize = false

    var limit: SizeLimit? {
        limitBytes.map { SizeLimit(bytes: $0, allowsResize: allowsResize) }
    }

    enum SizeUnit: String, CaseIterable {
        case kb = "KB", mb = "MB"
        var bytes: Decimal { self == .kb ? 1_024 : 1_048_576 }
    }

    private var sizeText: String { size.trimmingCharacters(in: .whitespaces) }
    private var limitBytes: Int? {
        guard !sizeText.isEmpty,
              sizeText.range(of: #"^[0-9]+([.,][0-9]+)?$"#, options: .regularExpression) != nil,
              let value = Decimal(string: sizeText.replacingOccurrences(of: ",", with: "."), locale: Locale(identifier: "en_US_POSIX"))
        else { return nil }
        let bytes = value * unit.bytes
        guard bytes >= 1_024, bytes <= Decimal(Int.max) else { return nil }
        return NSDecimalNumber(decimal: bytes).intValue
    }

    var error: Text? {
        if sizeText.isEmpty || limitBytes != nil { return nil }
        if let value = Decimal(string: sizeText.replacingOccurrences(of: ",", with: ".")),
           value * unit.bytes < 1_024 {
            let minimum = Text("1 KB").font(.system(size: 14, weight: .regular))
            return Text("请输入至少 \(minimum) 的文件大小。")
        }
        return Text("请输入有效的文件大小。")
    }

}

struct TargetSizeControls: View {
    @Binding var draft: TargetSizeDraft
    @Binding var unitMenuOpen: Bool
    @FocusState.Binding var focused: Bool
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 20) {
                HStack(spacing: 8) {
                    Text("小于等于").fixedSize()
                    sizeField
                    unitButton
                }
                Toggle(isOn: $draft.allowsResize) {
                    (Text("必要时缩小尺寸 ") + Text("(仅在原尺寸无法达到上限时缩小) ").foregroundStyle(Palette.secondary) + Text("。"))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(ImportCheckboxStyle())
                .onChange(of: draft.allowsResize) { _, _ in focused = false }
                .layoutPriority(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let error = draft.error {
                error.foregroundStyle(Palette.failure)
            }
        }
        .font(.custom("PingFangSC-Regular", size: 14))
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
        .transformAnchorPreference(key: ImportSizeBounds.self, value: .bounds) { bounds, anchor in
            bounds[.controls] = anchor
        }
    }

    private var sizeField: some View {
        TextField("", text: $draft.size)
        .textFieldStyle(.plain)
        .font(.system(size: 14))
        .tint(Palette.compressionSuccess)
        .accessibilityLabel("每张图片的文件大小上限")
        .focused($focused)
        .task(id: active) {
            guard active else { return }
            await Task.yield()
            if !Task.isCancelled { focused = true }
        }
        .background(alignment: .leading) {
            if draft.size.isEmpty {
                Text("输入目标大小")
                    .font(.custom("PingFangSC-Regular", size: 14))
                    .foregroundStyle(Palette.tertiary)
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .frame(minWidth: 75, maxWidth: 160)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(draft.error != nil ? Palette.failure : focused ? Palette.compressionSuccess : .clear,
                              lineWidth: 1.5)
                .allowsHitTesting(false)
        }
    }

    private var unitButton: some View {
        Button {
            focused = false
            unitMenuOpen.toggle()
        } label: {
            HStack(spacing: 8) {
                Text(draft.unit.rawValue).font(.system(size: 14)).frame(width: 28, alignment: .leading)
                ImportArtwork.sizeArrow.view(tint: Palette.primary)
                    .rotationEffect(.degrees(unitMenuOpen ? 0 : 180))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: unitMenuOpen)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("大小单位")
        .accessibilityValue("\(draft.unit.rawValue)，\(unitMenuOpen ? "已展开" : "已收起")")
        .anchorPreference(key: ImportSizeBounds.self, value: .bounds) { [.unit: $0] }
    }

}

extension View {
    func targetSizeOverlay(active: Bool, menuOpen: Binding<Bool>,
                           unitSelection: Binding<TargetSizeDraft.SizeUnit>) -> some View {
        self
        .overlayPreferenceValue(ImportSizeBounds.self) { bounds in
            if let option = bounds[.option], let controls = bounds[.controls] {
                GeometryReader { geometry in
                    UnevenRoundedRectangle(topLeadingRadius: 2)
                        .fill(Palette.surface)
                        .frame(width: 10, height: 10)
                        .rotationEffect(.degrees(45))
                        .position(x: geometry[option].midX, y: geometry[controls].minY + 1)
                }
                .opacity(active ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            if menuOpen.wrappedValue, let unit = bounds[.unit] {
                GeometryReader { geometry in
                    let field = geometry[unit]
                    ZStack(alignment: .topLeading) {
                        Button { menuOpen.wrappedValue = false } label: {
                            Color.clear.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityLabel("关闭大小单位菜单")

                        WorkspaceMenuSurface(shadowOffset: 4) {
                            ForEach(TargetSizeDraft.SizeUnit.allCases, id: \.self) { value in
                                ChoiceRow(title: value.rawValue, selected: value == unitSelection.wrappedValue,
                                          latin: true, width: 88, checkmarkSpacing: 8) {
                                    unitSelection.wrappedValue = value
                                    menuOpen.wrappedValue = false
                                }
                            }
                        }
                        .fixedSize()
                        .offset(x: field.minX, y: field.maxY + 4)
                    }
                }
            }
        }
    }
}

struct ImportSizeBounds: PreferenceKey {
    enum Element { case option, controls, unit }

    static let defaultValue: [Element: Anchor<CGRect>] = [:]

    static func reduce(value: inout [Element: Anchor<CGRect>], nextValue: () -> [Element: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private enum ImportQualityChoice: Equatable {
    case none, preset(Preset), size
}


private struct ImportCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 4) {
                (configuration.isOn ? ImportArtwork.sizeRadioOn : .sizeRadioOff)
                    .view(tint: configuration.isOn ? nil : Palette.secondary)
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CheckboxButtonStyle())
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }

    private struct CheckboxButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.foregroundStyle(Palette.primary)
        }
    }
}
