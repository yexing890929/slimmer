import AppKit
import SwiftUI

private enum ResultIcon: String, CaseIterable {
    case back, restore, refresh, delete, add, success, skip, minimum, down

    private static let images = Dictionary(uniqueKeysWithValues: allCases.compactMap { icon -> (Self, NSImage)? in
        guard let url = Bundle.main.url(forResource: "Results" + icon.rawValue.capitalized,
                                        withExtension: icon == .delete ? "png" : "svg", subdirectory: "Interface"),
              let image = NSImage(contentsOf: url) else { return nil }
        return (icon, image)
    })

    func view(tint: Color? = nil) -> some View {
        Group {
            if let image = Self.images[self] {
                if let tint {
                    Image(nsImage: image).renderingMode(.template).foregroundStyle(tint)
                } else {
                    Image(nsImage: image)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct CompressionResults: View {
    @ObservedObject var workspace: Workspace
    let compare: (Row) -> Void
    private let rowSpacing: CGFloat = 6
    private let toolbarInset: CGFloat = 20
    private let toolbarHeight: CGFloat = 44
    private let listBottomClearance: CGFloat = 12

    var body: some View {
        ScrollView {
            LazyVStack(spacing: rowSpacing) {
                ForEach(workspace.rows) { row in
                    CompressionResultRow(row: row, selected: workspace.selection.contains(row.id)) { modifiers in
                        workspace.select(row.id, modifiers: modifiers)
                    } compare: {
                        if !workspace.busy, row.output != nil { compare(row) }
                    }
                }
                // Keep the last row reachable above the floating toolbar.
                Color.clear.frame(height: toolbarInset + toolbarHeight + listBottomClearance - rowSpacing)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: workspace.clearSelection)
                    .accessibilityHidden(true)
            }
            .padding(.leading, 9)
            .padding(.trailing, 12)
            .padding(.top, 32)
        }
        .background {
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: workspace.clearSelection)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if workspace.exporting || !workspace.notice.isEmpty {
                    Text(workspace.exporting ? "正在导出" : workspace.notice)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondary)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(.white, in: Capsule())
                }
                toolbar
            }
            .padding(toolbarInset)
        }
        .onExitCommand {
            if workspace.activity != nil { workspace.cancel() } else { workspace.clearSelection() }
        }
        .tooltipLayer()
    }

    private var toolbar: some View {
        let canExport = !workspace.busy && !workspace.targets.isEmpty
        return HStack {
            Button(action: workspace.returnToStart) {
                ResultIcon.back.view(tint: Palette.primary)
                    .frame(width: toolbarHeight, height: toolbarHeight)
            }
            .buttonStyle(WorkspaceControlStyle(.toolbar))
            .disabled(!workspace.canReturn)
            .accessibilityLabel("返回")
            .accessibilityHint("清空当前批次并返回")
            .hoverTooltip("清空当前批次并返回")

            Spacer()

            if workspace.outputMode == .copy {
                Button(action: workspace.export) {
                    Text(workspace.selection.isEmpty ? "导出全部" : "导出所选")
                        .font(.custom("PingFangSC-Medium", size: 14))
                        .foregroundStyle(.white)
                        .frame(width: 128, height: toolbarHeight)
                }
                .buttonStyle(WorkspaceControlStyle(.action))
                .disabled(!canExport)
            }
        }
        .overlay {
            HStack(spacing: 8) {
                editor
                Button(action: workspace.chooseFiles) {
                    ResultIcon.add.view(tint: Palette.primary)
                        .frame(width: toolbarHeight, height: toolbarHeight)
                }
                .buttonStyle(WorkspaceControlStyle(.toolbar))
                .disabled(workspace.busy)
                .accessibilityLabel("添加文件")
                .hoverTooltip("添加文件")
            }
        }
    }

    private var editor: some View {
        HStack(spacing: 4) {
            ResultEditButton(icon: .restore, label: "恢复", enabled: workspace.canRestore,
                             action: workspace.restoreSelection)
            ResultEditButton(icon: .refresh, label: "再次压缩", enabled: workspace.canRecompress,
                             action: workspace.recompressSelection)
            ResultEditButton(icon: .delete, label: "删除", enabled: workspace.canRemove,
                             action: workspace.removeSelection, tooltip: "从列表删除所选记录")
        }
        .padding(4)
        .background {
            toolbarSurface(Capsule(), fill: .white, border: Palette.resultsControlBorder)
        }
    }

    private func toolbarSurface<S: InsettableShape>(_ shape: S, fill: Color, border: Color = .clear) -> some View {
        shape.fill(fill)
            .shadow(color: Palette.primary.opacity(0.08), radius: 6, y: 2)
            .overlay { shape.strokeBorder(border, lineWidth: 0.5) }
    }
}

private struct ResultEditButton: View {
    let icon: ResultIcon
    let label: String
    let enabled: Bool
    let action: () -> Void
    var tooltip: String? = nil

    var body: some View {
        Button(action: action) {
            icon.view(tint: enabled ? Palette.primary : Palette.tertiary)
                .frame(width: 36, height: 36)
        }
        .buttonStyle(WorkspaceControlStyle(.editor))
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityHint(tooltip ?? "")
        .hoverTooltip(tooltip ?? label)
    }

}

private struct CompressionResultRow: View {
    let row: Row
    let selected: Bool
    let select: (NSEvent.ModifierFlags) -> Void
    let compare: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var showCompletion = false

    var body: some View {
        Button {
            let event = NSApp.currentEvent
            if let event, event.type == .leftMouseUp, event.clickCount == 2 {
                compare()
            } else {
                select(event?.modifierFlags ?? NSEvent.modifierFlags)
            }
        } label: {
            HStack(spacing: 20) {
                statusIcon
                    .frame(width: 16, height: 16)
                thumbnail
                Text(row.input.url.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Text(shownSize.map(resultSize) ?? "—")
                        .monospacedDigit()
                    status
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Palette.primary)
            .padding(.horizontal, 20)
            .frame(height: 56)
            .contentShape(Rectangle())
            .background {
                let shape = RoundedRectangle(cornerRadius: 12)
                shape.fill(hovering && !selected ? Palette.resultsRowHover : .white)
                if selected {
                    shape.fill(Palette.compressionSuccess.opacity(0.20))
                    shape.strokeBorder(Palette.compressionSuccess.opacity(0.30), lineWidth: 1)
                } else {
                    shape.fill(Palette.compressionSuccess.opacity(showCompletion ? 0.1 : 0))
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(row.output == nil ? "" : "双击对比原图和压缩结果")
        .contextMenu {
            Button("对比原图和结果", action: compare).disabled(row.output == nil)
        }
        .hoverTooltip(tooltip)
        .task(id: row.finishedAt) {
            showCompletion = false
            guard !reduceMotion, let finishedAt = row.finishedAt,
                  Date().timeIntervalSince(finishedAt) < 0.25 else { return }
            withAnimation(.easeIn(duration: 0.18)) { showCompletion = true }
            do {
                try await Task.sleep(for: .milliseconds(240))
                withAnimation(.easeOut(duration: 0.55)) { showCompletion = false }
            } catch {}
        }
    }

    private var tooltip: String {
        if let issue = row.exportIssue { return issue }
        if case let .failed(message) = row.stage { return message }
        return row.input.url.path
    }

    private var thumbnail: some View {
        ZStack {
            Palette.menuHover
            if let image = row.thumbnail {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(Palette.tertiary)
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(.rect(cornerRadius: 4))
        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.canvas, lineWidth: 0.5) }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch row.stage {
        case .running:
            if reduceMotion {
                loadingArc
            } else {
                TimelineView(.animation) { context in
                    loadingArc.rotationEffect(.degrees(
                        context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
                    ))
                }
            }
        case .ready: ResultIcon.success.view()
        case .skipped: ResultIcon.skip.view()
        case .unchanged, .failed: ResultIcon.minimum.view()
        case .queued, .cancelled, .restored: Circle().fill(Palette.tertiary).frame(width: 6, height: 6)
        }
    }

    private var loadingArc: some View {
        // Figma's conic SVG uses foreignObject, which NSImage cannot render.
        Circle().trim(from: 0, to: 0.75)
            .stroke(AngularGradient(
                gradient: Gradient(stops: [
                    .init(color: .white, location: 0),
                    .init(color: Palette.secondary, location: 0.75)
                ]), center: .center
            ), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 12, height: 12)
            .rotationEffect(.degrees(90))
    }

    @ViewBuilder
    private var status: some View {
        if case let .failed(message) = row.stage {
            Text(message).foregroundStyle(Palette.secondary)
                .lineLimit(1).truncationMode(.tail).frame(maxWidth: 240, alignment: .trailing)
        } else if row.exportIssue != nil && row.stage != .unchanged {
            Text("写入失败").foregroundStyle(Palette.secondary)
        } else if row.stage == .ready, let output = row.output, output.originalSize > 0 {
            HStack(spacing: 0) {
                Text((1 - Double(output.resultSize) / Double(output.originalSize))
                    .formatted(.percent.precision(.fractionLength(0))))
                ResultIcon.down.view(tint: Palette.compressionSuccess)
            }
            .foregroundStyle(Palette.compressionSuccess)
            .accessibilityLabel("已压缩，节省 " + (1 - Double(output.resultSize) / Double(output.originalSize))
                .formatted(.percent.precision(.fractionLength(0))))
        } else {
            Text(row.stage.label).foregroundStyle(Palette.secondary)
        }
    }

    private var shownSize: Int? {
        return row.output?.resultSize ?? row.sourceSize
    }

    private func resultSize(_ bytes: Int) -> String {
        guard bytes >= 1_024 else { return "\(bytes) B" }
        let factor = bytes >= 1_048_576 ? 1_048_576.0 : 1_024.0
        let unit = bytes >= 1_048_576 ? "MB" : "KB"
        return (Double(bytes) / factor).formatted(.number.precision(.fractionLength(2))) + " " + unit
    }
}
