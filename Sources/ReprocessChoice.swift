import SwiftUI

struct ReprocessChoicePanel: View {
    let rows: [Row]
    let defaultPreset: Preset
    let close: () -> Void
    let submit: (ReprocessSettings) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var format: ImageFormat?
    @State private var quality = QualityChoice.keep
    @State private var sizeDraft = TargetSizeDraft()
    @State private var unitMenuOpen = false
    @FocusState private var sizeFocused: Bool
    @State private var hoveringInfo = false

    private enum QualityChoice: Equatable { case keep, none, preset(Preset), size }
    private let presets: [Preset] = [.compact, .balanced, .quality]
    private var settings: ReprocessSettings? {
        switch quality {
        case .keep: return ReprocessSettings(format: format)
        case .none: return ReprocessSettings(format: format, quality: ImportQuality.none)
        case .preset(let preset): return ReprocessSettings(format: format, quality: .preset(preset))
        case .size: return sizeDraft.limit.map { ReprocessSettings(format: format, quality: .limit($0)) }
        }
    }
    private var currentFormatCaption: AttributedString {
        var seen = Set<ImageFormat>()
        let formats = rows.compactMap(\.currentFormat).filter { seen.insert($0).inserted }
        let names = formats.map(\.rawValue)
        let value = names.isEmpty ? "—" : names.joined(separator: "、")
        var caption = AttributedString("当前格式：" + value)
        for name in names {
            if let range = caption.range(of: name) {
                caption[range].font = .system(size: 12)
            }
        }
        return caption
    }
    private var currentQualityCaption: String {
        var seen = Set<String>()
        let labels = rows.map { row in
            switch row.previousQuality(defaultPreset: defaultPreset) {
            case .none: "不压缩"
            case .preset(let preset): preset.menuTitle
            case .limit(let limit): "指定大小（≤ \(fileSize(limit.bytes))）"
            }
        }.filter { seen.insert($0).inserted }
        return "当前画质：" + labels.joined(separator: "、")
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            sectionTitle("压缩质量", top: 4)
            HStack(spacing: 8) {
                qualityOption(rows.count == 1 ? "保留当前画质" : "保留各自当前画质", .keep)
                qualityOption("不压缩", .none)
                ForEach(presets) { preset in
                    qualityOption(preset.menuTitle, .preset(preset))
                }
                qualityOption("指定大小", .size)
                    .anchorPreference(key: ImportSizeBounds.self, value: .bounds) { [.option: $0] }
            }
            if quality == .size {
                TargetSizeControls(draft: $sizeDraft, unitMenuOpen: $unitMenuOpen, focused: $sizeFocused, active: true)
                    .padding(.top, 8)
                    .transition(.opacity)
            }
            current(Text(currentQualityCaption))
            sectionTitle("转换格式", top: 8)
            HStack(spacing: 8) {
                ProcessingOption("保留当前格式", selected: format == nil) { selectFormat(nil) }
                ForEach(ImageFormat.conversionTargets, id: \.self) { target in
                    ProcessingOption(target.rawValue, selected: format == target, latin: true) { selectFormat(target) }
                        .disabled(!target.canEncode)
                        .help(target.canEncode ? "" : "当前 macOS 不支持 \(target.rawValue) 编码")
                }
                Color.clear.frame(maxWidth: .infinity).accessibilityHidden(true)
            }
            .frame(height: 44)
            current(Text(currentFormatCaption))
            WorkspaceActionButton(title: "重新处理", count: rows.count) {
                if let settings { submit(settings) }
            }
            .disabled(settings?.hasChanges != true)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 12)
        .foregroundStyle(Palette.primary)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16)
                .fill(Palette.panel)
                .onTapGesture { sizeFocused = false }
        }
        .targetSizeOverlay(active: quality == .size, menuOpen: $unitMenuOpen, unitSelection: $sizeDraft.unit)
    }

    private func qualityOption(_ title: String, _ choice: QualityChoice) -> some View {
        ProcessingOption(title, selected: quality == choice) {
            if choice == .size, quality == .size { sizeFocused = true }
            if choice != .size {
                sizeFocused = false
                unitMenuOpen = false
            }
            withAnimation(reduceMotion ? nil : importHeightAnimation) { quality = choice }
        }
    }

    private func selectFormat(_ target: ImageFormat?) {
        sizeFocused = false
        format = target
    }

    private var header: some View {
        let infoText = "以原图进行重新处理，避免多次压缩损失画质"
        return HStack(spacing: 8) {
            headerTitle
                .accessibilityAddTraits(.isHeader)
            let lightHover = hoveringInfo && colorScheme == .light
            (lightHover ? ImportArtwork.infoHover : .info).view(tint: lightHover ? nil : Palette.secondary)
                .frame(width: 24, height: 24)
                .background {
                    if hoveringInfo && colorScheme == .dark { Circle().fill(Palette.controlHover) }
                }
                .contentShape(Rectangle())
                .onHover { hoveringInfo = $0 }
                .accessibilityLabel(infoText)
                .hoverTooltip(infoText, isHovered: hoveringInfo)
                .padding(.horizontal, -4)
            Spacer()
            WorkspacePanelCloseButton(handlesEscape: !unitMenuOpen, action: close)
                .padding(.trailing, -7)
        }
        .frame(height: 44)
    }

    private var headerTitle: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("重新处理所选图片 (")
            Text(rows.count, format: .number)
                .font(.system(size: 14, weight: .medium))
            Text(")")
        }
        .font(.custom("PingFangSC-Medium", size: 14))
        .accessibilityElement(children: .combine)
    }

    private func sectionTitle(_ title: String, top: CGFloat) -> some View {
        Text(title)
            .font(.custom("PingFangSC-Medium", size: 14))
            .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
            .padding(.top, top)
            .padding(.bottom, 8)
    }

    private func current(_ text: Text) -> some View {
        text
            .font(.custom("PingFangSC-Regular", size: 12))
            .foregroundStyle(Palette.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 17, alignment: .leading)
            .padding(.vertical, 8)
    }

}

struct ProcessingOption: View {
    let title: String
    let selected: Bool
    let latin: Bool
    let action: () -> Void

    init(_ title: String, selected: Bool, latin: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.selected = selected
        self.latin = latin
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(latin ? .system(size: 14) : .custom("PingFangSC-Regular", size: 14))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
        }
        .buttonStyle(ReprocessOptionStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ReprocessOptionStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Surface(label: configuration.label, selected: selected, pressed: configuration.isPressed)
    }

    private struct Surface<Label: View>: View {
        let label: Label
        let selected: Bool
        let pressed: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.colorScheme) private var colorScheme
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .circular)
            label
                .background {
                    shape.fill(enabled && hovered && !selected ? Palette.resultsRowHover : Palette.surface)
                    // Keep these layers attached to the card while its position animates.
                    shape.fill(Palette.compressionSuccess.opacity(colorScheme == .dark ? 0.16 : 0.20))
                        .opacity(selected ? 1 : 0)
                    shape.strokeBorder(Palette.compressionSuccess.opacity(colorScheme == .dark ? 0.42 : 0.30), lineWidth: 1)
                        .opacity(selected ? 1 : 0)
                    shape.fill(Palette.primary.opacity(0.05))
                        .opacity(pressed ? 1 : 0)
                }
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.5)
                .onHover { hovered = $0 }
        }
    }
}
