import SwiftUI

struct ReprocessChoicePanel: View {
    let rows: [Row]
    let defaultPreset: Preset
    let close: () -> Void
    let submit: (ReprocessSettings) -> Void

    @State private var settings = ReprocessSettings()
    @State private var hoveringInfo = false

    private let presets: [Preset] = [.compact, .balanced, .quality]
    private var keep: String { rows.count == 1 ? "保留当前" : "保留各自当前" }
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
    private var currentPresets: String {
        let values = Set(rows.map { $0.processingPreset ?? defaultPreset })
        return presets.filter { values.contains($0) }.map(\.menuTitle).joined(separator: "、")
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            sectionTitle("目标格式", top: 4)
            HStack(spacing: 8) {
                option(keep + "格式", selected: settings.format == nil) { settings.format = nil }
                ForEach(ImageFormat.conversionTargets, id: \.self) { format in
                    option(format.rawValue, selected: settings.format == format, latin: true) { settings.format = format }
                        .disabled(!format.canEncode)
                        .help(format.canEncode ? "" : "当前 macOS 不支持 \(format.rawValue) 编码")
                }
            }
            current(Text(currentFormatCaption))
                .padding(.bottom, 8)
            sectionTitle("压缩质量", top: 12)
            HStack(spacing: 8) {
                option(keep + "画质", selected: settings.preset == nil) { settings.preset = nil }
                ForEach(presets) { preset in
                    option(preset.menuTitle, selected: settings.preset == preset) { settings.preset = preset }
                }
                Color.clear.frame(maxWidth: .infinity).accessibilityHidden(true)
            }
            .frame(height: 44)
            current(Text("当前画质：" + currentPresets))
            Button { submit(settings) } label: {
                countedTitle("重新处理", weight: .regular)
                    .foregroundStyle(.white)
                    .frame(width: 128, height: 44)
            }
            .buttonStyle(WorkspaceControlStyle(.action))
            .disabled(!settings.hasChanges)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 12)
        .foregroundStyle(Palette.primary)
        .background(Palette.canvas, in: UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16))
    }

    private var header: some View {
        HStack(spacing: 8) {
            countedTitle("重新处理所选图片", weight: .medium)
                .accessibilityAddTraits(.isHeader)
            (hoveringInfo ? ImportArtwork.infoHover : .info).view()
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
                .onHover { hoveringInfo = $0 }
                .accessibilityLabel("选择原图进行处理")
                .hoverTooltip("选择原图进行处理", isHovered: hoveringInfo)
                .padding(.horizontal, -4)
            Spacer()
            Button(action: close) { ImportArtwork.close.view() }
                .buttonStyle(ImportNavigationStyle(hover: .closeHover, pressed: .closePressed))
                .accessibilityLabel("关闭")
                .keyboardShortcut(.cancelAction)
                .padding(.trailing, -7)
        }
        .frame(height: 44)
    }

    private func countedTitle(_ title: String, weight: Font.Weight) -> some View {
        let pingFang = Font.custom(weight == .medium ? "PingFangSC-Medium" : "PingFangSC-Regular", size: 14)
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(title + " (")
                .font(pingFang)
            Text(rows.count, format: .number)
                .font(.system(size: 14, weight: weight))
            Text(")").font(pingFang)
        }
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
            .frame(maxWidth: .infinity, minHeight: 15, alignment: .leading)
            .padding(.top, 8)
    }

    private func option(_ title: String, selected: Bool, latin: Bool = false,
                        action: @escaping () -> Void) -> some View {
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
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .circular)
            label
                .background {
                    shape.fill(enabled && hovered && !selected ? Palette.resultsRowHover : .white)
                    if selected {
                        shape.fill(Palette.compressionSuccess.opacity(0.20))
                        shape.strokeBorder(Palette.compressionSuccess.opacity(0.30), lineWidth: 1)
                    }
                    if pressed { shape.fill(Palette.primary.opacity(0.05)) }
                }
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.5)
                .onHover { hovered = $0 }
        }
    }
}
