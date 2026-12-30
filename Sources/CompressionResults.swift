import AppKit
import SwiftUI

enum ResultIcon: String, CaseIterable {
    case clear, restore, refresh, reprocess, delete, add, loading, success, remind, restored, failed, placeholder, down, up, compare, reveal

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
        let statusTint: Color? = switch self {
        case .success: Palette.compressionSuccess
        case .remind: Palette.warning
        case .restored: Palette.restored
        case .failed: Palette.failure
        default: nil
        }
        let tint = tint ?? statusTint ?? (self == .placeholder ? Palette.tertiary : nil)
        return Group {
            if let image = Self.images[self] {
                if let tint {
                    Image(nsImage: image).renderingMode(.template).foregroundStyle(tint)
                        .background {
                            if statusTint != nil { StatusSymbolBackground(diameter: 12) }
                        }
                } else {
                    Image(nsImage: image)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct StatusSymbolBackground: View {
    let diameter: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if colorScheme == .dark {
            Circle().fill(Palette.darkStatusSymbol).frame(width: diameter, height: diameter)
        }
    }
}

struct CompressionResults: View {
    @ObservedObject var workspace: Workspace
    let compare: (Row) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    fileprivate static let rowHeight: CGFloat = 56
    private let rowSpacing: CGFloat = 6
    private let listTopInset: CGFloat = 38
    private let windowInset: CGFloat = 12
    private let toolbarHeight = WorkspaceActionButton.height
    private let listBottomClearance: CGFloat = 12

    var body: some View {
        resultsList
        .padding(.top, listTopInset)
        .background {
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: workspace.clearSelection)
        }
        .overlay(alignment: .bottom) {
            toolbar.padding(windowInset)
        }
        .onExitCommand {
            guard !workspace.showsWorkspacePanel else { return }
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
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, windowInset)
            // Fill the viewport when the rows are short and keep the full scroll extent otherwise.
            .containerRelativeFrame(.vertical, alignment: .top) { viewportHeight, _ in
                max(contentHeight, viewportHeight)
            }
            .background {
                Color.clear.contentShape(Rectangle()).onTapGesture(perform: workspace.clearSelection)
            }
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

            if workspace.showsExport {
                WorkspaceActionButton(title: exportTitle, count: showsExportCount ? exportCount : nil,
                                      action: workspace.export)
                    .disabled(!canExport)
            }
        }
        .overlay(alignment: workspace.showsExport ? .center : .trailing) {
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
            ResultEditButton(icon: .refresh, label: "再次执行", enabled: workspace.canRecompress,
                             action: workspace.recompressSelection)
            ResultEditButton(icon: .reprocess, label: "重新处理", enabled: workspace.canReprocessSelection,
                             action: workspace.chooseReprocess)
            ResultEditButton(icon: .delete, label: "删除", enabled: workspace.canRemove,
                             action: workspace.removeSelection, tooltip: "从列表删除所选记录")
        }
        .padding(4)
        .background {
            toolbarSurface(Capsule(), fill: Palette.surface, border: Palette.border)
        }
    }

    private func toolbarSurface<S: InsettableShape>(_ shape: S, fill: Color, border: Color = .clear) -> some View {
        shape.fill(fill)
            .shadow(color: colorScheme == .dark ? .black.opacity(0.25) : Palette.primary.opacity(0.08), radius: 6, y: 2)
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
    // Leave the button's hit area intact while laying out row actions by their visible artwork.
    var horizontalOutset: CGFloat = 0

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
        .padding(.horizontal, -horizontalOutset)
    }

}

private struct CompressionResultRow: View {
    @Environment(\.colorScheme) private var colorScheme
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
    private let resultGroupSpacing: CGFloat = 20
    // Insets from the 32 pt button edge to the visible strokes of the 16 pt assets.
    private let compareOutset: CGFloat = 9.4
    private let revealOutset: CGFloat = 9
    private let sizeTransitionDuration: TimeInterval = 0.48
    private var canCompare: Bool { canInspect && row.canCompare }
    private var unsupportedFormatDetail: String? {
        if case let .unsupportedFormat(detail) = row.stage { return detail }
        return nil
    }
    private var rowHint: String? {
        if let issue = row.reprocessIssue { return issue }
        if let detail = unsupportedFormatDetail { return detail }
        if let issue = row.writeIssue { return issue.reason }
        if case let .failed(message) = row.stage { return message }
        if let reason = row.exportFailureReason {
            return reason.hasSuffix("。") ? String(reason.dropLast()) : reason
        }
        if let output = row.output, let result = output.sizeLimitResult {
            switch result {
            case .alreadyWithin(let limit):
                return "原文件已符合 \(resultSize(limit)) 的大小上限，已保留原文件。"
            case .reached(let limit, let resizedTo):
                let dimensions = resizedTo.map { "像素尺寸已缩小至 \(Int($0.width)) × \(Int($0.height))。" } ?? "已保留原像素尺寸。"
                let growth = (savingsRatio ?? 0) < 0 ? "转换后的文件比原文件大。" : ""
                let hint = "已符合 \(resultSize(limit)) 的大小上限，\(dimensions)\(growth)"
                return hint.hasSuffix("。") ? String(hint.dropLast()) : hint
            case .missed(let limit, let resize):
                let suggestion = switch resize {
                case .disallowed: "可允许缩小尺寸、调高上限或尝试其他格式。"
                case .attempted: "已尝试缩小尺寸，可调高上限或尝试其他格式。"
                case .unavailable: "这张图片无法缩小尺寸，可调高上限。"
                }
                let hint = "目标 ≤ \(resultSize(limit))，最小尝试结果为 \(resultSize(output.resultSize))，\(suggestion)"
                return hint.hasSuffix("。") ? String(hint.dropLast()) : hint
            }
        }
        if row.output?.convertedTo != nil, let savingsRatio, savingsRatio < 0 {
            return "转换后的文件大小取决于目标格式、图片内容和压缩设置"
        }
        return nil
    }

    var body: some View {
        HStack(spacing: resultGroupSpacing) {
            selectionButton
            rowActions
        }
        .padding(.trailing, 12 + revealOutset)
        .background {
            let shape = RoundedRectangle(cornerRadius: 12)
            shape.fill(hovering && !selected ? Palette.resultsRowHover : Palette.surface)
            if selected {
                shape.fill(Palette.compressionSuccess.opacity(colorScheme == .dark ? 0.16 : 0.20))
                shape.strokeBorder(Palette.compressionSuccess.opacity(colorScheme == .dark ? 0.42 : 0.30), lineWidth: 1)
            } else {
                shape.fill(Palette.compressionSuccess.opacity(showCompletion ? 0.1 : 0))
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active: hovering = true
            case .ended: hovering = false
            }
        }
        .hoverTooltip(rowHint, isHovered: hovering)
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
                HStack(spacing: 6) {
                    Text(displayName)
                        .font(.system(size: 14, weight: .regular))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let (from, to) = formatChange {
                        HStack(spacing: 2) {
                            Text(from.rawValue + " ")
                            ImportArtwork.tagArrow.view(tint: Palette.secondary).rotationEffect(.degrees(90))
                                .frame(width: 8, height: 16)
                            Text(to.rawValue)
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondary)
                        .padding(.horizontal, 4)
                        .frame(height: 18)
                        .overlay {
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(Palette.formatTagBorder, lineWidth: 0.5)
                        }
                        .fixedSize()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(from.rawValue) 转为 \(to.rawValue)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: resultGroupSpacing) {
                    let showsDelta = (savingsRatio ?? 0) != 0 || row.output?.sizeLimitResult?.missed == true
                    HStack(spacing: 6) {
                        sizeReadout
                            .font(.system(size: 14, weight: .regular))
                            .monospacedDigit()
                        if let savingsRatio, savingsRatio != 0 {
                            sizeChange(savingsRatio)
                        } else if row.output?.sizeLimitResult?.missed == true {
                            Text("0%").font(.system(size: 14)).foregroundStyle(Palette.secondary)
                        }
                    }
                    // Account for the trailing side bearing of the size readout when it ends the group.
                    .padding(.trailing, showsDelta ? 0 : -1.5)
                    if showsTextStatus {
                        status
                    }
                    if row.exportFailureReason != nil {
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
        .accessibilityHint([rowHint, canCompare ? "双击对比原图和压缩结果" : nil]
            .compactMap { $0 }.joined(separator: " "))
        .contextMenu {
            Button("对比原图和结果", action: compare).disabled(!canCompare)
        }
    }

    private var rowActions: some View {
        let target = row.revealTarget(in: outputMode)
        let revealHint = target?.title ?? (row.hasSettled && row.output != nil ? "导出后可定位" : "暂无可定位的文件")
        return HStack(spacing: resultGroupSpacing) {
            ResultEditButton(icon: .compare, label: "对比", enabled: canCompare, action: compare,
                             tooltip: canCompare ? "对比原图和压缩结果" : "暂无可对比的结果",
                             size: 32, horizontalOutset: compareOutset)
            ResultEditButton(icon: .reveal, label: "定位", enabled: canInspect && target != nil, action: reveal,
                             tooltip: revealHint, size: 32, horizontalOutset: revealOutset)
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

    private var thumbnail: some View {
        let failedPlaceholder = switch row.stage {
        case .failed, .unsupportedFormat: row.thumbnail == nil
        default: false
        }
        return ZStack {
            failedPlaceholder ? Palette.panel : Palette.thumbnail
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
                .strokeBorder(Palette.border, lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch row.stage {
        case .queued, .running:
            if reduceMotion {
                ResultIcon.loading.view(tint: colorScheme == .dark ? Palette.secondary : nil)
            } else {
                TimelineView(.animation) { context in
                    ResultIcon.loading.view(tint: colorScheme == .dark ? Palette.secondary : nil).rotationEffect(.degrees(
                        context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
                    ))
                }
            }
        case .ready: ResultIcon.success.view()
        case .skipped, .unchanged, .cancelled, .sizeLimitMissed: ResultIcon.remind.view()
        case .restored: ResultIcon.restored.view()
        case .failed, .unsupportedFormat: ResultIcon.failed.view()
        }
    }

    private var showsTextStatus: Bool {
        row.output?.sizeLimitResult != nil || row.reprocessIssue != nil || row.writeIssue != nil
            || savingsRatio == nil || savingsRatio == 0
    }

    @ViewBuilder
    private var status: some View {
        if row.reprocessIssue != nil {
            Text("重新处理失败")
                .font(.custom("PingFangSC-Regular", size: 14))
                .foregroundStyle(Palette.failure)
        } else if let detail = unsupportedFormatDetail {
            Text(detail == "暂不支持动图转换" ? detail : row.stage.label)
                .font(.custom("PingFangSC-Regular", size: 14))
                .foregroundStyle(Palette.failure)
        } else if let issue = row.writeIssue {
            Text(issue.operation.rawValue)
                .foregroundStyle(Palette.failure)
        } else if case let .failed(message) = row.stage {
            let unreadableImage = message == FileIssue.unreadableImage.message
            let conversionFailed = row.conversionTarget != nil && !unreadableImage
            let invalidDimensions = message == FileIssue.invalidImageDimensions.message
            let pngOptimizerUnavailable = message == FileIssue.pngOptimizerUnavailable.message
            let showsFailureColor = unreadableImage || conversionFailed || invalidDimensions || pngOptimizerUnavailable
            Text(conversionFailed ? "转换失败" : message)
                .font(unreadableImage ? .custom("PingFangSC-Regular", size: 14) : .system(size: 14, weight: .regular))
                .foregroundStyle(showsFailureColor ? Palette.failure : Palette.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 240, alignment: .trailing)
        } else if let result = row.output?.sizeLimitResult {
            let label = switch result {
            case .alreadyWithin: "已符合上限"
            case .reached: "已达标"
            case .missed: "未达标"
            }
            Text(label)
                .font(.custom("PingFangSC-Regular", size: 14))
                .foregroundStyle(result.missed ? Palette.failure : Palette.compressionSuccess)
        } else if showsTextStatus {
            let label = if savingsRatio == 0 {
                "体积无变化"
            } else if row.stage == .unchanged, case .none? = row.importQuality {
                "已是目标格式"
            } else if row.stage == .running && row.conversionTarget != nil {
                "压缩并转换中"
            } else {
                row.stage.label
            }
            Text(label)
                .font(.custom("PingFangSC-Regular", size: 14))
                .foregroundStyle(Palette.secondary)
        }
    }

    private func sizeChange(_ ratio: Double) -> some View {
        let percentage = abs(ratio).formatted(.percent.precision(.fractionLength(0)))
        let color = ratio > 0 ? Palette.compressionSuccess : Palette.failure
        return HStack(spacing: 0) {
            Text(percentage).font(.system(size: 14))
            (ratio > 0 ? ResultIcon.down : .up).view(tint: color)
                // Both arrow assets end at x ≈ 9.15 in their 12 pt viewbox.
                .padding(.trailing, -2.85)
        }
        .foregroundStyle(color)
        .accessibilityLabel(ratio > 0 ? "节省 \(percentage)" : "体积增加 \(percentage)")
    }

    private var displayName: String {
        if let appliedURL = row.appliedURL { return appliedURL.lastPathComponent }
        guard row.writeIssue == nil, let outputFormat = row.output?.convertedTo else {
            return row.input.url.lastPathComponent
        }
        return row.input.url.deletingPathExtension().lastPathComponent + "." + outputFormat.fileExtension
    }

    private var formatChange: (ImageFormat, ImageFormat)? {
        if let from = row.output?.convertedFrom, let to = row.output?.convertedTo { return (from, to) }
        switch row.stage {
        case .queued, .running, .failed, .cancelled:
            guard let from = ImageFormat(fileExtension: row.input.url.pathExtension),
                  let to = row.conversionTarget, from != to else { return nil }
            return (from, to)
        default: return nil
        }
    }

    private var savingsRatio: Double? {
        guard row.stage == .ready || row.stage == .sizeLimitMissed, row.writeIssue == nil,
              let output = row.output, output.originalSize > 0 else { return nil }
        return 1 - Double(output.resultSize) / Double(output.originalSize)
    }

    private var shownSize: Int? {
        row.output?.resultSize ?? row.sourceSize
    }

    private func resultSize(_ bytes: Int) -> String {
        guard bytes >= 1_024 else { return "\(bytes) B" }
        let factor = bytes >= 1_048_576 ? 1_048_576.0 : 1_024.0
        let unit = bytes >= 1_048_576 ? "MB" : "KB"
        return (Double(bytes) / factor).formatted(.number.precision(.fractionLength(2))) + " " + unit
    }
}
