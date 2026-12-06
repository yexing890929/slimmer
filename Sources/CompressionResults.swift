import AppKit
import SwiftUI

enum ResultIcon: String, CaseIterable {
    case clear, restore, refresh, delete, add, loading, success, remind, restored, failed, placeholder, down, compare, reveal

    private var fileExtension: String {
        switch self {
        case .loading, .reveal: "png"
        default: "svg"
        }
    }

    private static let images = Dictionary(uniqueKeysWithValues: allCases.compactMap { icon -> (Self, NSImage)? in
        guard let url = Bundle.main.url(forResource: "Results" + icon.rawValue.capitalized,
                                        withExtension: icon.fileExtension, subdirectory: "Interface"),
              let image = NSImage(contentsOf: url) else { return nil }
        if icon.fileExtension == "png" { image.size = NSSize(width: 16, height: 16) }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    fileprivate static let rowHeight: CGFloat = 56
    private let rowSpacing: CGFloat = 6
    private let listTopInset: CGFloat = 38
    private let windowInset: CGFloat = 12
    private let toolbarHeight: CGFloat = 44
    private let listBottomClearance: CGFloat = 12

    var body: some View {
        resultsList
        .padding(.top, listTopInset)
        .background {
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: workspace.clearSelection)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if !workspace.notice.isEmpty {
                    Text(workspace.notice)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondary)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(.white, in: Capsule())
                }
                toolbar
            }
            .padding(windowInset)
        }
        .onExitCommand {
            if workspace.activity != nil { workspace.cancel() } else { workspace.clearSelection() }
        }
        .tooltipLayer()
    }

    private var resultsList: some View {
        let rowHeight = Self.rowHeight
        let rowStride = rowHeight + rowSpacing
        let toolbarHeightWithInset = windowInset + toolbarHeight
        let toolbarClearance = toolbarHeightWithInset + listBottomClearance
        let contentHeight = CGFloat(workspace.rows.count) * rowStride - rowSpacing + toolbarClearance

        return ScrollView {
            LazyVStack(spacing: rowSpacing) {
                ForEach(workspace.rows) { row in
                    CompressionResultRow(
                        row: row, selected: workspace.selection.contains(row.id), outputMode: workspace.outputMode,
                        canInspect: workspace.canInspectResults,
                        select: { workspace.select(row.id, modifiers: $0) },
                        compare: { compare(row) }, reveal: { workspace.reveal(row.id) }
                    )
                    .id(row.id)
                }
                // Keep the last row reachable above the bottom controls.
                Color.clear.frame(height: toolbarClearance - rowSpacing)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: workspace.clearSelection)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, windowInset)
            // Every row has a fixed height. Give AppKit the final content size before lazy rows appear.
            .frame(height: contentHeight, alignment: .top)
            .background {
                ResultAppendScroll(append: workspace.pendingAppendScroll, rowStride: rowStride,
                                   rowHeight: rowHeight, contentHeight: contentHeight,
                                   bottomObstruction: toolbarHeightWithInset, reduceMotion: reduceMotion,
                                   resolve: workspace.consumeAppendScroll)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    private var toolbar: some View {
        let exportCount = workspace.targets.count
        let canExport = !workspace.busy && exportCount > 0
        let exportTitle = if workspace.exporting {
            "正在导出"
        } else {
            workspace.selection.isEmpty ? "导出全部" : "导出所选"
        }
        let showsExportCount = !workspace.exporting && !workspace.selection.isEmpty
        return HStack {
            Button(action: workspace.returnToStart) {
                ResultIcon.clear.view(tint: Palette.primary)
                    .frame(width: toolbarHeight, height: toolbarHeight)
            }
            .buttonStyle(WorkspaceControlStyle(.toolbar))
            .disabled(!workspace.canReturn)
            .accessibilityLabel("清空")
            .accessibilityHint("清空当前批次并返回")
            .hoverTooltip("清空")

            Spacer()

            if workspace.outputMode == .copy {
                Button(action: workspace.export) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(exportTitle)
                        if showsExportCount {
                            HStack(alignment: .firstTextBaseline, spacing: 0.5) {
                                Text(verbatim: "(")
                                Text(verbatim: String(exportCount))
                                    .font(.system(size: 14, weight: .regular))
                                Text(verbatim: ")")
                            }
                            .fixedSize()
                        }
                    }
                    .font(.custom("PingFangSC-Regular", size: 14))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: 128, height: toolbarHeight)
                }
                .accessibilityLabel(showsExportCount ? "\(exportTitle) (\(exportCount))" : exportTitle)
                .buttonStyle(WorkspaceControlStyle(.action, cornerRadius: 22))
                .disabled(!canExport)
            }
        }
        .overlay(alignment: workspace.outputMode == .overwrite ? .trailing : .center) {
            HStack(spacing: 8) {
                editor
                Button(action: workspace.chooseFiles) {
                    ResultIcon.add.view(tint: workspace.busy ? Palette.tertiary : Palette.primary)
                        .frame(width: toolbarHeight, height: toolbarHeight)
                }
                .buttonStyle(WorkspaceControlStyle(.toolbar, dimsWhenDisabled: false))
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

private struct ResultAppendScroll: NSViewRepresentable {
    let append: ResultListAppend?
    let rowStride: CGFloat
    let rowHeight: CGFloat
    let contentHeight: CGFloat
    let bottomObstruction: CGFloat
    let reduceMotion: Bool
    let resolve: (ResultListAppend) -> Bool

    func makeNSView(context: Context) -> ScrollAnchorView { ScrollAnchorView() }

    func updateNSView(_ view: ScrollAnchorView, context: Context) {
        view.request = append == nil ? nil : self
        view.scheduleScroll()
    }

    final class ScrollAnchorView: NSView {
        var request: ResultAppendScroll?
        private var scheduled = false
        private var scrollAnimation: Task<Void, Never>?

        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            scheduleScroll()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            scheduleScroll()
        }

        func scheduleScroll() {
            guard request != nil, !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                scheduled = false
                scrollIfNeeded()
            }
        }

        private func scrollIfNeeded() {
            guard let request, let append = request.append, let scrollView = enclosingScrollView,
                  let document = scrollView.documentView else { return }
            let clip = scrollView.contentView
            let viewport = convert(clip.bounds, from: clip)
            let top = CGFloat(append.firstRowIndex) * request.rowStride
            let bottom = top + request.rowHeight
            // Layout must include the full batch and the trailing space for the toolbar.
            guard viewport.height > 0, bounds.height >= request.contentHeight - 0.5,
                  document.bounds.height >= request.contentHeight - 0.5 else { return }

            let fullyVisible = top >= viewport.minY - 0.5
                && bottom <= viewport.maxY - request.bottomObstruction + 0.5
            self.request = nil
            guard request.resolve(append) else { return }
            scrollAnimation?.cancel()
            guard !fullyVisible else { return }

            let targetY = clip.convert(CGPoint(x: 0, y: clip.isFlipped ? top : top + viewport.height), from: self).y
            let target = CGRect(x: clip.bounds.minX, y: targetY, width: clip.bounds.width, height: clip.bounds.height)
            let origin = clip.constrainBoundsRect(target).origin

            if request.reduceMotion {
                clip.scroll(to: origin)
                scrollView.reflectScrolledClipView(clip)
            } else {
                animateScroll(in: scrollView, to: origin)
            }
        }

        private func animateScroll(in scrollView: NSScrollView, to target: CGPoint) {
            let start = scrollView.contentView.bounds.origin
            let startedAt = ContinuousClock.now
            let duration: Duration = .milliseconds(300)
            scrollAnimation = Task { [weak scrollView] in
                var lastOrigin = start
                var progress = 0.0
                while progress < 1 {
                    do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                    guard let scrollView else { return }
                    let clip = scrollView.contentView
                    // A wheel, trackpad, or scrollbar can move the viewport between steps.
                    guard abs(clip.bounds.minY - lastOrigin.y) <= 0.5 else { return }
                    progress = min(1, startedAt.duration(to: .now) / duration)
                    let eased = progress * progress * (3 - 2 * progress)
                    let y = start.y + (target.y - start.y) * eased
                    clip.scroll(to: CGPoint(x: start.x, y: y))
                    scrollView.reflectScrolledClipView(clip)
                    lastOrigin = clip.bounds.origin
                }
            }
        }
    }
}

private struct ResultEditButton: View {
    let icon: ResultIcon
    let label: String
    let enabled: Bool
    let action: () -> Void
    var tooltip: String? = nil
    var size: CGFloat = 36

    var body: some View {
        Button(action: action) {
            icon.view(tint: enabled ? Palette.primary : Palette.tertiary)
                .frame(width: size, height: size)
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
    let outputMode: OutputMode
    let canInspect: Bool
    let select: (NSEvent.ModifierFlags) -> Void
    let compare: () -> Void
    let reveal: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var showCompletion = false
    @State private var settledSizeAt: Date?
    private let sizeTransitionDuration: TimeInterval = 0.48
    private var canCompare: Bool { canInspect && row.canCompare }
    private var unsupportedFormatDetail: String? {
        if case let .unsupportedFormat(detail) = row.stage { return detail }
        return nil
    }

    var body: some View {
        HStack(spacing: 12) {
            selectionButton
            rowActions
        }
        .padding(.trailing, 12)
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
        .onHover { hovering = $0 }
        .task(id: row.completion?.date) {
            showCompletion = false
            guard !reduceMotion, row.stage == .ready, let finishedAt = row.completion?.date,
                  Date().timeIntervalSince(finishedAt) < 0.25 else { return }
            withAnimation(.easeIn(duration: 0.24)) { showCompletion = true }
            do {
                try await Task.sleep(for: .milliseconds(320))
                withAnimation(.easeOut(duration: 0.70)) { showCompletion = false }
            } catch {}
        }
    }

    private var selectionButton: some View {
        Button {
            let event = NSApp.currentEvent
            if let event, event.type == .leftMouseUp, event.clickCount == 2 {
                if canCompare { compare() }
            } else {
                select(event?.modifierFlags ?? NSEvent.modifierFlags)
            }
        } label: {
            HStack(spacing: 20) {
                statusIcon
                    .frame(width: 16, height: 16)
                thumbnail
                Text(row.input.url.lastPathComponent)
                    .font(.system(size: 14, weight: .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    HStack(spacing: savingsRatio == nil ? 20 : 6) {
                        sizeReadout
                            .font(.system(size: 14, weight: .regular))
                            .monospacedDigit()
                        status
                    }
                    if row.exportFailed {
                        Text("导出失败")
                            .font(.custom("PingFangSC-Regular", size: 14))
                            .foregroundStyle(Palette.failure)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .font(.system(size: 14, weight: .regular))
            .foregroundStyle(Palette.primary)
            .padding(.leading, 20)
            .frame(height: CompressionResults.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(canCompare ? "双击对比原图和压缩结果" : "")
        .contextMenu {
            Button("对比原图和结果", action: compare).disabled(!canCompare)
        }
        .hoverTooltip(tooltip)
    }

    private var rowActions: some View {
        let target = row.revealTarget(in: outputMode)
        let revealHint = target?.title ?? (row.hasSettled && row.output != nil ? "导出后可定位" : "暂无可定位的文件")
        return HStack(spacing: 4) {
            ResultEditButton(icon: .compare, label: "对比", enabled: canCompare, action: compare,
                             tooltip: canCompare ? "对比原图和压缩结果" : "暂无可对比的结果", size: 32)
            ResultEditButton(icon: .reveal, label: "定位", enabled: canInspect && target != nil, action: reveal,
                             tooltip: revealHint, size: 32)
        }
    }

    @ViewBuilder
    private var sizeReadout: some View {
        if let bytes = shownSize {
            if !reduceMotion, let completion = row.completion,
               settledSizeAt != completion.date,
               Date().timeIntervalSince(completion.date) < sizeTransitionDuration {
                TimelineView(.animation) { context in
                    let elapsed = context.date.timeIntervalSince(completion.date)
                    let progress = min(1, max(0, elapsed / sizeTransitionDuration))
                    let eased = 1 - (1 - progress) * (1 - progress)
                    let displayed = Int((Double(completion.inputSize) + Double(bytes - completion.inputSize) * eased).rounded())
                    Text(resultSize(displayed))
                }
                .accessibilityLabel(resultSize(bytes))
                .task(id: completion.date) {
                    let remaining = sizeTransitionDuration - Date().timeIntervalSince(completion.date)
                    do {
                        try await Task.sleep(for: .seconds(max(0, remaining)))
                        settledSizeAt = completion.date
                    } catch {}
                }
            } else {
                Text(resultSize(bytes))
            }
        } else {
            Text("—")
        }
    }

    private var tooltip: String? {
        guard unsupportedFormatDetail == nil else { return nil }
        if let issue = row.writeIssue { return issue }
        if case let .failed(message) = row.stage { return message }
        return nil
    }

    private var thumbnail: some View {
        let failedPlaceholder = switch row.stage {
        case .failed, .unsupportedFormat: row.thumbnail == nil
        default: false
        }
        return ZStack {
            failedPlaceholder ? Palette.canvas : Palette.menuHover
            if let image = row.thumbnail {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                ResultIcon.placeholder.view()
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(.rect(cornerRadius: 4))
        .overlay {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(Palette.resultsPlaceholderBorder, lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch row.stage {
        case .queued, .running:
            if reduceMotion {
                ResultIcon.loading.view()
            } else {
                TimelineView(.animation) { context in
                    ResultIcon.loading.view().rotationEffect(.degrees(
                        context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
                    ))
                }
            }
        case .ready: ResultIcon.success.view()
        case .skipped, .unchanged, .cancelled: ResultIcon.remind.view()
        case .restored: ResultIcon.restored.view()
        case .failed, .unsupportedFormat: ResultIcon.failed.view()
        }
    }

    @ViewBuilder
    private var status: some View {
        if let detail = unsupportedFormatDetail {
            Text(row.stage.label)
                .font(.custom("PingFangSC-Regular", size: 14))
                .foregroundStyle(Palette.failure)
                .contentShape(Rectangle())
                .hoverTooltip(detail)
                .accessibilityHint(detail)
        } else if case let .failed(message) = row.stage {
            let unreadableImage = message == FileIssue.unreadableImage.message
            Text(message)
                .font(unreadableImage ? .custom("PingFangSC-Regular", size: 14) : .system(size: 14, weight: .regular))
                .foregroundStyle(unreadableImage ? Palette.failure : Palette.secondary)
                .lineLimit(1).truncationMode(.tail).frame(maxWidth: 240, alignment: .trailing)
        } else if row.writeIssue != nil && row.stage != .unchanged {
            Text("写入失败").foregroundStyle(Palette.secondary)
        } else if let savingsRatio {
            let percentage = savingsRatio.formatted(.percent.precision(.fractionLength(0)))
            HStack(spacing: 0) {
                Text(percentage)
                    .font(.system(size: 14, weight: .regular))
                ResultIcon.down.view(tint: Palette.compressionSuccess)
            }
            .foregroundStyle(Palette.compressionSuccess)
            .accessibilityLabel("已压缩，节省 \(percentage)")
        } else {
            Text(row.stage.label)
                .font(.custom("PingFangSC-Regular", size: 14))
                .foregroundStyle(Palette.secondary)
        }
    }

    private var savingsRatio: Double? {
        guard row.stage == .ready, row.writeIssue == nil,
              let output = row.output, output.originalSize > 0 else { return nil }
        return 1 - Double(output.resultSize) / Double(output.originalSize)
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
