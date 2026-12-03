import SwiftUI

struct ComparisonView: View {
    let row: Row
    @Environment(\.dismiss) private var dismiss
    @State private var original: CGImage?
    @State private var result: CGImage?
    @State private var zoom = 1.0
    @State private var offset = CGSize.zero
    @GestureState private var drag = CGSize.zero
    @State private var checkerboard = true
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(row.input.url.lastPathComponent).font(.headline).lineLimit(1)
                if row.input.url.pathExtension.lowercased() == "gif" {
                    Text("首帧预览").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let output = row.output {
                if output.compressed == nil {
                    Text("两侧图像一致")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 12) {
                    pane("原图", bytes: output.originalSize, image: original)
                    pane("压缩结果", bytes: output.resultSize, image: result)
                }
            }
            HStack {
                Toggle("棋盘格", isOn: $checkerboard)
                Spacer()
                Slider(value: $zoom, in: 1...4, label: { Text("缩放") }).frame(width: 210)
                Button(zoom.formatted(.percent.precision(.fractionLength(0)))) {
                    zoom = 1
                    offset = .zero
                }
                .monospacedDigit()
                .accessibilityHint("重置缩放")
                .hoverTooltip("重置缩放")
            }
        }
        .padding(22)
        .frame(minWidth: 740, idealWidth: 900, minHeight: 420, idealHeight: 570)
        .tooltipLayer()
        .onChange(of: zoom) { _, value in if value == 1 { offset = .zero } }
        .task {
            guard let output = row.output else { return }
            let pair = await Task.detached {
                (Compression.preview(output.original, maxPixels: 2048),
                 Compression.preview(output.file, maxPixels: 2048))
            }.value
            original = pair.0
            result = pair.1
            loaded = true
        }
    }

    private func pane(_ title: String, bytes: Int, image: CGImage?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).fontWeight(.medium)
                Spacer()
                Text(fileSize(bytes)).foregroundStyle(.secondary).monospacedDigit()
            }
            GeometryReader { geometry in
                ZStack {
                    Rectangle().fill(Color(nsColor: .underPageBackgroundColor))
                    if checkerboard {
                        Canvas { context, size in
                            let side = 12.0
                            var squares = Path()
                            for y in 0..<Int(ceil(size.height / side)) {
                                for x in stride(from: y % 2, to: Int(ceil(size.width / side)), by: 2) {
                                    squares.addRect(CGRect(x: Double(x) * side, y: Double(y) * side,
                                                           width: side, height: side))
                                }
                            }
                            context.fill(squares, with: .color(.primary.opacity(0.08)))
                        }
                        .accessibilityHidden(true)
                    }
                    if let image {
                        Image(decorative: image, scale: 1)
                            .resizable().scaledToFit()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .scaleEffect(zoom)
                            .offset(x: offset.width + drag.width, y: offset.height + drag.height)
                            .accessibilityLabel(title)
                    } else if loaded {
                        Text("无法预览").foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .contentShape(Rectangle())
                .clipped()
                .gesture(DragGesture().updating($drag) { value, state, _ in
                    if zoom > 1 { state = value.translation }
                }.onEnded { value in
                    if zoom > 1 {
                        offset.width += value.translation.width
                        offset.height += value.translation.height
                    }
                })
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .frame(maxWidth: .infinity)
    }
}
