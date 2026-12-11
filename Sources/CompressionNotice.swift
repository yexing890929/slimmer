import SwiftUI

struct WorkspaceNotice: Identifiable, Equatable {
    enum Tone: String { case success, warning, failure }

    let id = UUID()
    let tone: Tone
    let title: String
    let detail: String?

    static func exportResult(succeeded: Int, failed: Int) -> WorkspaceNotice? {
        switch (succeeded, failed) {
        case (0, 0):
            return nil
        case (0, _):
            return WorkspaceNotice(tone: .failure, title: "导出失败", detail: "请检查后重试。")
        case (_, 0):
            return WorkspaceNotice(tone: .success, title: "导出成功", detail: "已导出 \(succeeded) 张图片。")
        default:
            return WorkspaceNotice(tone: .success, title: "部分导出成功",
                                   detail: "已导出 \(succeeded) 张图片，\(failed) 张图片导出失败。")
        }
    }
}

enum CompressionFeedback: Equatable {
    case progress(CompressionProgress)
    case result(WorkspaceNotice)
}

struct CompressionProgress: Equatable {
    let startedAt = ContinuousClock.now
    var completed = 0
    let total: Int
    var conversion = false
    var reprocessing = false
    var cancelling = false

    var fraction: Double { Double(completed) / Double(total) }
    var percentage: Int { completed * 100 / total }
}

struct CompressionBatchSummary {
    var succeeded = 0
    var skipped = 0
    var minimum = 0
    var failed = 0
    var duplicates = 0
    var unsupported = 0
    var unfinished = 0
    var retainedConversions = 0
    var conversion = false
    var target: ImageFormat?
    var reprocessing = false
    var sizeLimit = false
    var missedLimit = 0
    var alreadyWithinLimit = 0
    private var converted = 0
    private var inputBytes = 0
    private var resultBytes = 0

    mutating func recordSuccess(inputSize: Int, resultSize: Int, converted: Bool = false) {
        succeeded += 1
        if converted { self.converted += 1 }
        inputBytes += inputSize
        resultBytes += resultSize
    }

    func notice(cancelled: Bool = false) -> WorkspaceNotice {
        let processed = succeeded + skipped + minimum + failed + retainedConversions
        let ignored = [
            duplicates > 0 ? "\(duplicates) 张图片已在当前列表中" : nil,
            unsupported > 0 ? "\(unsupported) 张图片格式不受支持" : nil
        ].compactMap { $0 }
        let retained = retainedConversions > 0 ? ["\(retainedConversions) 张图片已有转换结果"] : []
        let unchanged = [
            minimum > 0 ? "\(minimum) 张图片已最小" : nil,
            skipped > 0 ? "\(skipped) 张图片已压缩" : nil
        ].compactMap { $0 } + retained
        let difference = inputBytes - resultBytes
        let saved = fileSize(abs(difference))
        let amount = difference > 0 ? "共节省 \(saved)" : (difference < 0 ? "体积增加 \(saved)" : "体积无变化")

        if sizeLimit {
            let reached = succeeded + alreadyWithinLimit
            let details = [
                reached > 0 ? "\(reached) 张达标" : nil,
                alreadyWithinLimit > 0 ? "其中 \(alreadyWithinLimit) 张已符合上限" : nil,
                missedLimit > 0 ? "\(missedLimit) 张未达标" : nil,
                failed > 0 ? "\(failed) 张处理失败" : nil,
                unfinished > 0 ? "\(unfinished) 张未完成" : nil
            ].compactMap { $0 } + ignored
            let title = cancelled ? "处理已取消" : reached == 0 ? "没有图片达标" : "指定大小处理完成"
            return WorkspaceNotice(tone: cancelled || missedLimit + failed + unsupported > 0 || reached == 0 ? .warning : .success,
                                   title: title, detail: details.isEmpty ? nil : details.joined(separator: "，") + "。")
        }

        if reprocessing {
            let tone: WorkspaceNotice.Tone = if cancelled || missedLimit > 0 || (succeeded == 0 && failed == 0) {
                .warning
            } else if succeeded == 0 && minimum == 0 {
                .failure
            } else {
                .success
            }
            let title: String
            if cancelled {
                title = "重新处理已取消"
            } else if failed > 0 {
                title = succeeded + minimum + alreadyWithinLimit > 0 ? "部分处理成功" : "处理失败"
            } else {
                title = "重新处理完成"
            }
            let details = [
                succeeded > 0 ? "\(succeeded) 张图片已更新" : nil,
                minimum > 0 ? "\(minimum) 张图片体积无变化" : nil,
                alreadyWithinLimit > 0 ? "\(alreadyWithinLimit) 张图片已符合上限" : nil,
                missedLimit > 0 ? "\(missedLimit) 张图片未达标" : nil,
                failed > 0 ? "\(failed) 张图片处理失败" : nil,
                unfinished > 0 ? "\(unfinished) 张图片未完成" : nil
            ].compactMap { $0 }
            let detail = details.joined(separator: "，") + "。" + (failed > 0 ? "失败原因可在列表中查看。" : "")
            return WorkspaceNotice(tone: tone, title: title, detail: detail)
        }

        if cancelled {
            let finished = [succeeded > 0 ? "已成功\(conversion ? "处理" : "压缩") \(succeeded) 张图片" : nil,
                            failed > 0 ? "\(failed) 张图片处理失败" : nil].compactMap { $0 }
            let incomplete = unfinished > 0 ? ["\(unfinished) 张图片未完成"] : []
            let counts = finished + unchanged + incomplete + ignored
            let suffix = succeeded + skipped + minimum + retainedConversions > 0 ? "已完成的结果仍可使用。" : ""
            return WorkspaceNotice(tone: .warning, title: conversion ? "压缩并转换已取消" : "压缩已取消",
                                     detail: counts.isEmpty ? (conversion ? "已取消本次处理。" : "已取消本次压缩。") : counts.joined(separator: "，") + "。" + suffix)
        }
        if processed == 0 {
            return WorkspaceNotice(tone: .warning, title: "无有效文件",
                                     detail: ignored.isEmpty ? (conversion ? "没有找到可处理的图片。" : "没有找到可压缩的图片。") : ignored.joined(separator: "，") + "。")
        }
        if failed > 0 {
            let partial = succeeded > 0
            let counts = partial ? ["成功\(conversion ? "处理" : "压缩") \(succeeded) 张图片", "失败 \(failed) 张"] : ["\(failed) 张图片处理失败"]
            let savings = partial ? [amount] : []
            let detail = (counts + unchanged + ignored + savings).joined(separator: "，")
            return WorkspaceNotice(tone: partial ? .success : .failure, title: partial ? (conversion ? "部分处理成功" : "部分压缩成功")
                                                      : (conversion ? "处理失败" : "压缩失败"),
                                   detail: detail + "。失败原因可在列表中查看。")
        }
        let sameFormat = if conversion, let target, minimum > 0 {
            ["\(minimum) 张图片已是 \(target.rawValue)\(succeeded > 0 ? " 且体积无变化" : "")"]
                + (skipped > 0 ? ["\(skipped) 张图片已压缩"] : []) + retained
        } else {
            unchanged
        }
        if succeeded > 0 {
            let rate = (Double(abs(difference)) / Double(inputBytes)).formatted(.percent.precision(.fractionLength(0)))
            let sizes = difference == 0 ? ["体积无变化"] : [
                difference > 0 ? "节省空间 \(rate)" : "体积增加 \(rate)",
                "\(fileSize(inputBytes)) → \(fileSize(resultBytes))"
            ]
            var counts: [String]
            let title: String
            if converted > 0 {
                let format = target.map { "为 \($0.rawValue)" } ?? ""
                counts = ["共转换 \(converted) 张图片\(format)"]
                if succeeded > converted {
                    let label = target.map { " \($0.rawValue)" } ?? "图片"
                    counts.append("另有 \(succeeded - converted) 张\(label)已压缩")
                }
                title = difference > 0 ? "压缩并转换完成" : "转换完成"
            } else {
                counts = ["共压缩 \(succeeded) 张图片"]
                title = "压缩完成"
            }
            return WorkspaceNotice(tone: .success, title: title,
                                   detail: (counts + sizes + sameFormat + ignored).joined(separator: "，") + "。")
        }
        return WorkspaceNotice(tone: .warning, title: conversion ? "无需处理" : "无需压缩",
                               detail: (sameFormat + ignored + ["体积无变化"]).joined(separator: "，") + "。")
    }
}

struct WorkspaceFeedbackPresentation: View {
    let feedback: CompressionFeedback?
    let resultDuration: Duration
    let cancel: () -> Void
    let dismiss: (UUID) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayed: CompressionFeedback?
    @State private var visible = false
    private let panelHeight: CGFloat = 56
    private let slideDuration = 0.36
    private let fadeDuration = 0.22
    private let progressDuration = 0.16
    private let progressDelay: Duration = .milliseconds(400)

    var body: some View {
        ZStack {
            if let displayed {
                ZStack {
                    switch displayed {
                    case .progress(let progress): progressContent(progress).transition(.opacity)
                    case .result(let notice): resultContent(notice).transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: panelHeight)
                .background(Palette.raisedSurface, in: UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16))
                .compositingGroup()
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.08), radius: 12, y: -2)
                .contentShape(Rectangle())
                .offset(y: !visible && !reduceMotion ? panelHeight + 24 : 0)
                .opacity(!visible && reduceMotion ? 0 : 1)
                .accessibilityHidden(!visible)
            }
        }
        .allowsHitTesting(visible)
        .task(id: feedback) { await presentFeedback() }
    }

    private func presentFeedback() async {
        guard let feedback else {
            withAnimation(.easeIn(duration: slideDuration)) { visible = false }
            return
        }

        do {
            if case .progress(let progress) = feedback {
                // Progress updates share the batch start time, so they cannot restart the delay.
                try await Task.sleep(until: progress.startedAt + progressDelay, clock: .continuous)
            }
            try Task.checkCancellation()

            let entering = !visible
            if entering {
                displayed = feedback
                withAnimation(.easeOut(duration: slideDuration)) { visible = true }
            }
            switch feedback {
            case .progress:
                displayed = feedback
            case .result(let notice):
                if entering {
                    try await Task.sleep(for: .seconds(slideDuration))
                } else {
                    if case .progress(var progress) = displayed, !progress.cancelling {
                        progress.completed = progress.total
                        displayed = .progress(progress)
                        try await Task.sleep(for: .seconds(reduceMotion ? 0 : progressDuration))
                    }
                    withAnimation(.easeInOut(duration: fadeDuration)) { displayed = feedback }
                    try await Task.sleep(for: .seconds(fadeDuration))
                }
                try await Task.sleep(for: resultDuration)
                withAnimation(.easeIn(duration: slideDuration)) { visible = false }
                try await Task.sleep(for: .seconds(slideDuration))
                dismiss(notice.id)
            }
        } catch is CancellationError {
            // A newer progress update or batch owns the next presentation.
        } catch {}
    }

    private func progressContent(_ progress: CompressionProgress) -> some View {
        let canCancel = if case .progress(let current) = feedback { !current.cancelling } else { false }
        return VStack(spacing: 8) {
            CompressionProgressTrack(fraction: progress.fraction)
                .frame(height: 4)
                .animation(reduceMotion ? nil : .easeOut(duration: progressDuration), value: progress.fraction)
                .accessibilityHidden(true)

            let operation = progress.reprocessing ? "重新处理" : (progress.conversion ? "压缩并转换" : "压缩")
            Text(noticeText(progress.cancelling ? "正在取消…" : "\(operation)中...\(progress.percentage)%"))
                .foregroundStyle(Palette.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .overlay(alignment: .trailing) {
                    Button(action: cancel) {
                        Text("取消")
                            .font(.custom("PingFangSC-Regular", size: 12))
                            .foregroundStyle(Palette.secondary)
                            .frame(minWidth: 44, minHeight: 24, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canCancel)
                }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private func resultContent(_ notice: WorkspaceNotice) -> some View {
        let icon: ResultIcon = switch notice.tone {
        case .success: .success
        case .warning: .remind
        case .failure: .failed
        }
        return HStack(spacing: 12) {
            icon.view().frame(width: 16, height: 16)
            Text(noticeText(notice.title))
                .foregroundStyle(Palette.primary)
                .fixedSize()
            if let detail = notice.detail {
                Text(noticeText(detail))
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }
}

private struct CompressionProgressTrack: View, Animatable {
    var fraction: Double

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let fill = CGRect(x: 0, y: 0, width: size.width * fraction, height: size.height)
            context.fill(Capsule().path(in: bounds), with: .color(Palette.progressTrack))
            if fill.width > 0 {
                context.fill(Capsule().path(in: fill), with: .color(Palette.compressionSuccess))
            }
        }
    }
}

private func noticeText(_ text: String) -> AttributedString {
    var styled = AttributedString(text)
    styled.font = .custom("PingFangSC-Regular", size: 14)
    for match in text.matches(of: #/[A-Za-z\p{Nd}%]+/#) {
        if let range = Range(match.range, in: styled) {
            styled[range].font = .system(size: 14, weight: .regular)
        }
    }
    return styled
}
