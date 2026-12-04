import AppKit
import SwiftUI

struct WorkspaceNotice: Identifiable {
    enum Tone: String { case success, warning, failure }

    let id = UUID()
    let tone: Tone
    let title: String
    let detail: String?

    var displayDuration: TimeInterval { detail == nil ? 1.5 : 3 }
}

struct CompressionBatchSummary {
    var succeeded = 0
    var skipped = 0
    var minimum = 0
    var failed = 0
    var duplicates = 0
    var unsupported = 0
    var unfinished = 0
    private var inputBytes = 0
    private var resultBytes = 0

    mutating func recordSuccess(inputSize: Int, resultSize: Int) {
        succeeded += 1
        inputBytes += inputSize
        resultBytes += resultSize
    }

    func notice(cancelled: Bool = false) -> WorkspaceNotice {
        let processed = succeeded + skipped + minimum + failed
        let ignored = [
            duplicates > 0 ? "\(duplicates) 个文件已在当前列表中" : nil,
            unsupported > 0 ? "\(unsupported) 个文件格式不受支持" : nil
        ].compactMap { $0 }
        let unchanged = [
            skipped > 0 ? "跳过已压缩 \(skipped) 个" : nil,
            minimum > 0 ? "已最小 \(minimum) 个" : nil
        ].compactMap { $0 }
        let success = succeeded > 0 ? "成功压缩 \(succeeded) 个" : nil
        let failure = failed > 0 ? "处理失败 \(failed) 个" : nil
        let saved = fileSize(inputBytes - resultBytes)

        if cancelled {
            let counts = [success, failure, "\(unfinished) 个未完成"].compactMap { $0 } + unchanged + ignored
            let suffix = succeeded + skipped + minimum > 0 ? "已完成的结果仍可使用。" : ""
            return WorkspaceNotice(tone: .warning, title: "压缩已取消",
                                     detail: counts.joined(separator: "，") + "。" + suffix)
        }
        if processed == 0 {
            return WorkspaceNotice(tone: .warning, title: "无有效文件",
                                     detail: ignored.isEmpty ? "没有找到可压缩的图片。" : ignored.joined(separator: "，") + "。")
        }
        let counts = [success, failure].compactMap { $0 } + unchanged + ignored
        let detail = counts.joined(separator: "，") + "。"
        if failed > 0 {
            return WorkspaceNotice(tone: succeeded > 0 ? .success : .failure,
                                     title: succeeded > 0 ? "部分压缩成功" : "压缩失败",
                                     detail: detail + (succeeded > 0 ? "共节省 \(saved)。" : "") + "失败原因可在列表中查看。")
        }
        if succeeded > 0 {
            let rate = (Double(inputBytes - resultBytes) / Double(inputBytes)).formatted(.percent.precision(.fractionLength(0)))
            let allSucceeded = unchanged.isEmpty && ignored.isEmpty
            return WorkspaceNotice(tone: .success, title: "压缩完成", detail: allSucceeded
                                     ? "共压缩 \(succeeded) 个文件，节省空间 \(rate)，\(fileSize(inputBytes)) → \(fileSize(resultBytes))。"
                                     : detail + "共节省 \(saved)。")
        }
        return WorkspaceNotice(tone: .warning, title: "无需压缩", detail: detail + "体积无变化。")
    }
}

struct WorkspaceNoticePresentation: View {
    let notice: WorkspaceNotice
    let dismiss: (UUID) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    private let animationDuration = 0.36

    var body: some View {
        ZStack {
            if visible {
                WorkspaceNoticeBar(notice: notice)
                    .transition(reduceMotion ? .opacity : .offset(y: 96).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 20)
        .allowsHitTesting(false)
        .task {
            withAnimation(.easeOut(duration: animationDuration)) { visible = true }
            do {
                try await Task.sleep(for: .seconds(animationDuration + notice.displayDuration))
                withAnimation(.easeIn(duration: animationDuration)) { visible = false }
                try await Task.sleep(for: .seconds(animationDuration))
                dismiss(notice.id)
            } catch {}
        }
    }
}

struct WorkspaceNoticeBar: View {
    let notice: WorkspaceNotice

    private static let icons: [WorkspaceNotice.Tone: NSImage] = Dictionary(uniqueKeysWithValues:
        [WorkspaceNotice.Tone.success, .warning, .failure].compactMap { tone in
            Bundle.main.url(forResource: "CompressionNotice-" + tone.rawValue, withExtension: "svg", subdirectory: "Interface")
                .flatMap(NSImage.init(contentsOf:))
                .map { (tone, $0) }
        }
    )

    var body: some View {
        Group {
            if notice.detail != nil {
                CompressionNoticeWidth { content.padding(12) }
            } else {
                content.padding(12)
            }
        }
        .background(.white, in: RoundedRectangle(cornerRadius: notice.detail == nil ? 22 : 12))
        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
        .accessibilityElement(children: .combine)
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 10) {
            Color.clear.frame(width: 16, height: 20)
                .overlay {
                    if let icon = Self.icons[notice.tone] { Image(nsImage: icon) }
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(noticeText(notice.title))
                    .foregroundStyle(Palette.primary)
                    .frame(minHeight: 20, alignment: .leading)
                if let detail = notice.detail {
                    Text(noticeText(detail))
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(minHeight: 20, alignment: .leading)
                }
            }
        }
    }

    private func noticeText(_ text: String) -> AttributedString {
        var styled = AttributedString(text)
        styled.font = .custom("PingFangSC-Regular", size: 14)
        for match in text.matches(of: #/[A-Za-z\p{Nd}]+/#) {
            if let range = Range(match.range, in: styled) {
                styled[range].font = .system(size: 14, weight: .regular)
            }
        }
        return styled
    }
}

private struct CompressionNoticeWidth: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let idealWidth = content.sizeThatFits(.unspecified).width
        let width = min(max(idealWidth, 360), proposal.width ?? 640, 640)
        let size = content.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}
