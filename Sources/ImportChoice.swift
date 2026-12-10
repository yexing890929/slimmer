import AppKit
import SwiftUI

enum ImportChoice {
    case mode
    case format
    case dropped(AsyncStream<(Int, URL)>)

    var isChoosingMode: Bool {
        if case .mode = self { return true }
        return false
    }

    var canGoBack: Bool {
        if case .format = self { return true }
        return false
    }
}

enum ImportMode {
    case original, conversion

    func title(outputMode: OutputMode) -> String {
        switch self {
        case .original: "原格式压缩，\(outputMode.rawValue)"
        case .conversion: "转换并压缩"
        }
    }

    var detail: String {
        switch self {
        case .original: "保持原有图片格式，稳妥压缩"
        case .conversion: "自由选择转换格式，同步压缩"
        }
    }
}

struct ImportModeLabel: View {
    let mode: ImportMode
    let outputMode: OutputMode
    let titleSize: CGFloat

    var body: some View {
        VStack(spacing: 4) {
            Text(mode.title(outputMode: outputMode))
                .font(.custom("PingFangSC-Medium", size: titleSize))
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
    let workspace: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let cardsHeight: CGFloat = 200
    private let bottomInset: CGFloat = 12

    private var cardsTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(insertion: .offset(y: cardsHeight + bottomInset), removal: .opacity)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                if choice.canGoBack {
                    navigationButton(.back, hover: .backHover, pressed: .backPressed, title: "返回") { workspace.importChoice = .mode }
                }
                Text(choice.isChoosingMode ? "选择压缩模式" : "选择转换格式")
                    .font(.custom("PingFangSC-Medium", size: 14))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                WorkspacePanelCloseButton { workspace.importChoice = nil }
            }
            .padding(.leading, choice.canGoBack ? 5 : 12)
            .padding(.trailing, 5)
            .frame(height: 44)
            ZStack(alignment: .top) {
                HStack(spacing: 8) {
                    if choice.isChoosingMode {
                        modeCard(.original)
                        modeCard(.conversion)
                    } else {
                        ForEach(ImageFormat.conversionTargets, id: \.self) { format in
                            ImportChoiceCard(
                                canDrop: { workspace.canChooseConversionFormat(format) },
                                select: { workspace.chooseConversionFormat(format) },
                                drop: { workspace.chooseConversionFormat(format, dropping: $0) }
                            ) {
                                Text(format.rawValue).font(.system(size: 14))
                            }
                            .buttonStyle(ImportCardStyle())
                            .disabled(!format.canEncode)
                            .help(format.canEncode ? "" : "当前 macOS 不支持 AVIF 编码")
                        }
                    }
                }
                .frame(height: cardsHeight)
                .id(choice.isChoosingMode)
                .transition(cardsTransition)
                .zIndex(1)
            }
            .frame(height: cardsHeight + bottomInset, alignment: .top)
            .clipped()
            .padding(.horizontal, 12)
            .animation(reduceMotion ? .easeInOut(duration: 0.18) : .timingCurve(0.30, 0.04, 0.20, 1, duration: 0.28),
                       value: choice.isChoosingMode)
        }
        .foregroundStyle(Palette.primary)
        .background(Palette.panel, in: UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16))
    }

    private func modeCard(_ mode: ImportMode) -> some View {
        ImportChoiceCard(
            artwork: mode,
            canDrop: { workspace.canDropOnModeCard },
            select: { workspace.chooseImportMode(mode) },
            drop: { workspace.receiveModeCardDrop(mode, $0) }
        ) {
            ImportModeLabel(mode: mode, outputMode: workspace.outputMode, titleSize: 14)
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

private struct ImportChoiceCard<Label: View>: View {
    var artwork: ImportMode? = nil
    let canDrop: () -> Bool
    let select: () -> Void
    let drop: (AsyncStream<(Int, URL)>) -> Void
    @ViewBuilder let label: () -> Label
    @State private var isDropTargeted = false

    var body: some View {
        Button(action: select) {
            label().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(ImportCardStyle(artwork: artwork, isDropTargeted: isDropTargeted))
        .onDrop(of: [.fileURL], delegate: ImportCardDrop(
            isTargeted: $isDropTargeted, canDrop: canDrop, accept: drop
        ))
    }
}

struct WorkspacePanelCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ImportArtwork.close.view(tint: Palette.primary)
        }
        .buttonStyle(ImportNavigationStyle(hover: .closeHover, pressed: .closePressed))
        .accessibilityLabel("关闭")
        .keyboardShortcut(.cancelAction)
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
                .frame(width: 34, height: 34)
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
    var isDropTargeted = false

    func makeBody(configuration: Configuration) -> some View {
        Card(label: configuration.label, artwork: artwork, pressed: configuration.isPressed, isDropTargeted: isDropTargeted)
    }

    private struct Card<Label: View>: View {
        let label: Label
        let artwork: ImportMode?
        let pressed: Bool
        let isDropTargeted: Bool
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            let active = enabled && (hovered || pressed || isDropTargeted)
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
                .onHover { hovered = $0 }
        }
    }
}
