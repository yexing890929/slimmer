import AppKit
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

enum Stage: Equatable {
    case queued, running, ready, skipped, unchanged, restored, cancelled, failed(String)
    case unsupportedFormat(String)

    var label: String {
        switch self {
        case .queued: "等待中"
        case .running: "压缩中"
        case .ready: "已压缩"
        case .skipped: "跳过已压缩"
        case .unchanged: "已最小"
        case .restored: "已恢复"
        case .cancelled: "已取消"
        case .failed: "处理失败"
        case .unsupportedFormat: "图片格式不支持"
        }
    }
}

struct Row: Identifiable {
    struct Completion {
        let date: Date
        let inputSize: Int
    }

    let input: Input
    var id: URL { input.id }
    var stage = Stage.queued
    var output: Output?
    var applied: Output?
    var sourceSize: Int?
    var completion: Completion?
    var thumbnail: CGImage?
    var writeIssue: String?
    var exportedURL: URL?
    var exportFailed = false

    var hasSettled: Bool { stage != .queued && stage != .running }

    var canCompare: Bool { hasSettled && output != nil }

    func revealTarget(in mode: OutputMode) -> (url: URL, title: String)? {
        guard hasSettled else { return nil }
        if mode == .copy, let exportedURL { return (exportedURL, "定位导出文件") }
        if mode == .overwrite {
            return (input.url, applied == nil ? "定位原文件" : "定位覆盖后的文件")
        }
        if stage == .skipped || stage == .restored { return (input.url, "定位原文件") }
        return nil
    }

    var canRecompress: Bool {
        guard stage != .unchanged, let output else { return false }
        return stage == .restored || output.compressed != nil || output.alreadyCompressed
    }
}

enum OutputMode: String, CaseIterable, Sendable {
    case copy = "保留原图"
    case overwrite = "原地覆盖"
}

struct ResultListAppend: Equatable, Sendable {
    let firstRowID: URL
    let firstRowIndex: Int
}

private func inBackground<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    let worker = Task.detached(priority: .userInitiated, operation: work)
    return try await withTaskCancellationHandler {
        try await worker.value
    } onCancel: {
        worker.cancel()
    }
}

@MainActor
final class Workspace: ObservableObject {
    @Published private(set) var rows: [Row] = []
    @Published private(set) var pendingAppendScroll: ResultListAppend?
    @Published private(set) var showingResults = false
    @Published var selection: Set<URL> = []
    @Published var preset = Preset(rawValue: UserDefaults.standard.string(forKey: "preset") ?? "") ?? .balanced {
        didSet { UserDefaults.standard.set(preset.rawValue, forKey: "preset") }
    }
    @Published var outputMode = OutputMode(rawValue: UserDefaults.standard.string(forKey: "outputMode") ?? "") ?? .copy {
        didSet { UserDefaults.standard.set(outputMode.rawValue, forKey: "outputMode") }
    }
    @Published var activity: String?
    @Published private(set) var compressionFeedback: CompressionFeedback?
    @Published var exporting = false
    @Published var notice = ""
    @Published private(set) var exportNotice: WorkspaceNotice?
    @Published var showingExportReport = false
    @Published private(set) var exportFailures: [ExportFailure] = []
    var exportFailureTitle: String { "\(exportFailures.count) 张导出失败" }
    @Published private var clearingBatch = false
    @Published private var restoring = false
    private var task: Task<Void, Never>?
    private let cache = FileManager.default.temporaryDirectory.appendingPathComponent("Slimmer-" + UUID().uuidString)
    private var known: Set<URL> = []
    private var knownResults = UserDefaults.standard.dictionary(forKey: "compressedFingerprints") as? [String: [Data]] ?? [:]
    private var selectionAnchor: URL?

    deinit { try? FileManager.default.removeItem(at: cache) }

    var targets: [Row] {
        rows.filter { $0.output != nil && (selection.isEmpty || selection.contains($0.id)) }
    }
    private var awaitingExportReport: Bool { exportNotice != nil && !exportFailures.isEmpty }
    var busy: Bool { activity != nil || exporting || clearingBatch || awaitingExportReport }
    var canInspectResults: Bool { !clearingBatch && !restoring && !awaitingExportReport }
    var canReturn: Bool { !clearingBatch && (!busy || task != nil) }
    var canRestore: Bool {
        !busy && rows.contains { selection.contains($0.id) && ($0.applied != nil || $0.output?.compressed != nil) }
    }
    var canRecompress: Bool {
        !busy && rows.contains { selection.contains($0.id) && $0.canRecompress }
    }
    var canRemove: Bool { !busy && !selection.isEmpty }

    func select(_ id: URL, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.shift), let selectionAnchor,
           let first = rows.firstIndex(where: { $0.id == selectionAnchor }),
           let last = rows.firstIndex(where: { $0.id == id }) {
            let range = Set(rows[min(first, last)...max(first, last)].map(\.id))
            selection = modifiers.contains(.command) ? selection.union(range) : range
        } else if modifiers.contains(.command) {
            if !selection.insert(id).inserted { selection.remove(id) }
            selectionAnchor = id
        } else if selection.contains(id) {
            selection.remove(id)
            if selection.isEmpty { selectionAnchor = nil }
        } else {
            selection = [id]
            selectionAnchor = id
        }
    }

    func clearSelection() {
        selection = []
        selectionAnchor = nil
    }

    func selectAll() {
        selection = Set(rows.map(\.id))
        selectionAnchor = rows.first?.id
    }

    func chooseFiles() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "添加"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func add(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        importFiles { urls }
    }

    func add(_ droppedFiles: AsyncStream<(Int, URL)>) {
        importFiles {
            var files: [(Int, URL)] = []
            for await file in droppedFiles { files.append(file) }
            return files.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private func importFiles(_ resolveURLs: @escaping () async -> [URL]) {
        guard !busy else { return }
        notice = ""
        exportNotice = nil
        compressionFeedback = nil
        activity = "正在扫描文件"
        task = Task {
            defer { activity = nil; task = nil }
            do {
                let urls = await resolveURLs()
                try Task.checkCancellation()
                guard !urls.isEmpty else {
                    compressionFeedback = .result(WorkspaceNotice(tone: .warning, title: "无有效文件", detail: "无法读取拖入的文件。"))
                    return
                }
                let inputs = try await inBackground {
                    try Compression.discover(urls).map { input in
                        let size = try? input.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                        return (input, size)
                    }
                }
                try Task.checkCancellation()
                let start = rows.count
                let additions = inputs.compactMap { input, size -> Row? in
                    guard known.insert(sourceKey(input)).inserted else { return nil }
                    return Row(input: input, sourceSize: size)
                }
                rows.append(contentsOf: additions)
                showingResults = !rows.isEmpty
                if start > 0, let first = additions.first {
                    pendingAppendScroll = ResultListAppend(firstRowID: first.id, firstRowIndex: start)
                }
                let duplicates = inputs.count - additions.count
                guard rows.count > start else {
                    compressionFeedback = .result(CompressionBatchSummary(duplicates: duplicates).notice())
                    return
                }
                await process(Array(start..<rows.count), duplicates: duplicates)
            } catch is CancellationError {
                if !clearingBatch {
                    compressionFeedback = .result(WorkspaceNotice(tone: .warning, title: "压缩已取消", detail: "已取消导入。"))
                }
            } catch {
                if !clearingBatch {
                    compressionFeedback = .result(WorkspaceNotice(tone: .failure, title: "压缩失败", detail: error.localizedDescription))
                }
            }
        }
    }

    func recompressSelection() {
        guard canRecompress else { return }
        let indices = rows.indices.filter {
            selection.contains(rows[$0].id) && rows[$0].canRecompress
        }
        notice = ""
        exportNotice = nil
        compressionFeedback = nil
        activity = "正在压缩"
        for index in indices where rows[index].exportFailed {
            rows[index].exportFailed = false
        }
        task = Task {
            defer { activity = nil; task = nil }
            await process(indices, recompressing: true)
        }
    }

    private func process(_ indices: [Int], recompressing: Bool = false, duplicates: Int = 0) async {
        activity = "正在压缩"
        let preset = self.preset
        let mode = outputMode
        let cache = self.cache
        var fingerprints = Set(knownResults[preset.rawValue, default: []])
        var newFingerprints: [Data] = []
        var pendingResults: [Task<Void, Never>] = []
        var summary = CompressionBatchSummary(duplicates: duplicates)
        defer {
            if !newFingerprints.isEmpty {
                knownResults[preset.rawValue] = Array((knownResults[preset.rawValue, default: []] + newFingerprints).suffix(4_096))
                UserDefaults.standard.set(knownResults, forKey: "compressedFingerprints")
            }
        }
        compressionFeedback = .progress(CompressionProgress(total: indices.count))
        for (position, index) in indices.enumerated() {
            if Task.isCancelled {
                if rows[index].output == nil { rows[index].stage = .cancelled }
                summary.unfinished += 1
                continue
            }
            defer {
                // Reserve 100% until all results have finished publishing to the list.
                if !Task.isCancelled, case .progress(var progress) = compressionFeedback {
                    progress.completed = min(position + 1, progress.total - 1)
                    compressionFeedback = .progress(progress)
                }
            }
            let previous = rows[index]
            let loadingDeadline = ContinuousClock.now + .milliseconds(500)
            rows[index].stage = .running
            rows[index].completion = nil
            if previous.thumbnail == nil, previous.input.issue == nil {
                rows[index].thumbnail = try? await inBackground {
                    Compression.preview(previous.input.url, maxPixels: 96)
                }
            }

            var candidate: Output?
            do {
                let priorResult = recompressing ? previous.output : nil
                let known = recompressing ? [] : fingerprints
                let output = try await inBackground {
                    try autoreleasepool {
                        try Compression.process(previous.input, preset: preset, cache: cache,
                                                previous: priorResult, knownResults: known)
                    }
                }
                candidate = output
                try Task.checkCancellation()
                if let priorResult, output.file == priorResult.file {
                    rows[index].stage = .unchanged
                    summary.minimum += 1
                    continue
                }
                var applied = previous.applied
                var writeIssue: String?
                if mode == .overwrite, output.compressed != nil {
                    do {
                        let wrote = try await inBackground {
                            try Task.checkCancellation()
                            return try Compression.overwrite(previous.input, output: output, replacing: previous.applied)
                        }
                        if wrote || applied != nil { applied = output }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        writeIssue = error.localizedDescription
                    }
                }
                let result = writeIssue == nil ? output : priorResult ?? output
                if let compressed = result.compressed,
                   mode == .copy || writeIssue == nil,
                   let digest = try? await inBackground({ Data(SHA256.hash(data: try Data(contentsOf: compressed))) }),
                   fingerprints.insert(digest).inserted {
                    newFingerprints.append(digest)
                }
                let stage: Stage
                if let writeIssue {
                    stage = .failed("覆盖失败：\(writeIssue)")
                    summary.failed += 1
                } else if result.alreadyCompressed {
                    stage = .skipped
                    summary.skipped += 1
                } else if result.compressed != nil {
                    stage = .ready
                    summary.recordSuccess(inputSize: priorResult?.resultSize ?? result.originalSize, resultSize: result.resultSize)
                } else {
                    stage = .unchanged
                    summary.minimum += 1
                }
                let publish = { @MainActor [self, applied, writeIssue] in
                    var row = rows[index]
                    if row.output?.file != result.file { row.exportedURL = nil }
                    row.output = result
                    row.applied = applied
                    row.writeIssue = writeIssue
                    row.stage = stage
                    if stage == .ready {
                        row.completion = Row.Completion(date: Date(), inputSize: priorResult?.resultSize ?? result.originalSize)
                    }
                    rows[index] = row
                    removeCache(for: [previous.output, previous.applied, output], keeping: [result, applied])
                }
                if stage == .ready, ContinuousClock.now < loadingDeadline {
                    // Publish the finished row later while the batch processes the next file.
                    pendingResults.append(Task {
                        try? await Task.sleep(until: loadingDeadline, clock: .continuous)
                        publish()
                    })
                } else {
                    publish()
                }
            } catch is CancellationError {
                removeCache(for: [candidate], keeping: [previous.output, previous.applied])
                rows[index].stage = previous.output == nil ? .cancelled : previous.stage
                summary.unfinished += 1
            } catch {
                removeCache(for: [candidate], keeping: [previous.output, previous.applied])
                if (error as? FileIssue)?.unsupportedFormat == true {
                    rows[index].stage = .unsupportedFormat(error.localizedDescription)
                    summary.unsupported += 1
                } else {
                    rows[index].stage = .failed(error.localizedDescription)
                    summary.failed += 1
                }
            }
        }
        for result in pendingResults { await result.value }
        if !clearingBatch { compressionFeedback = .result(summary.notice(cancelled: Task.isCancelled)) }
    }

    func cancel() {
        guard let task, !task.isCancelled else { return }
        if case .progress(var progress) = compressionFeedback {
            progress.cancelling = true
            compressionFeedback = .progress(progress)
        }
        task.cancel()
    }

    func dismissFeedback(_ id: UUID) {
        if case .result(let notice) = compressionFeedback, notice.id == id { compressionFeedback = nil }
        if exportNotice?.id == id {
            exportNotice = nil
            showingExportReport = !exportFailures.isEmpty
        }
    }

    func consumeAppendScroll(_ append: ResultListAppend) -> Bool {
        guard pendingAppendScroll == append else { return false }
        pendingAppendScroll = nil
        return true
    }

    func returnToStart() {
        guard canReturn else { return }
        if let task {
            clearingBatch = true
            task.cancel()
            Task {
                await task.value
                clearBatch()
                clearingBatch = false
            }
        } else {
            clearBatch()
        }
    }

    private func clearBatch() {
        pendingAppendScroll = nil
        rows.removeAll()
        known.removeAll()
        clearSelection()
        compressionFeedback = nil
        notice = ""
        exportNotice = nil
        showingExportReport = false
        exportFailures = []
        showingResults = false
        try? FileManager.default.removeItem(at: cache)
    }

    func removeSelection() {
        guard canRemove else { return }
        pendingAppendScroll = nil
        for row in rows where selection.contains(row.id) {
            known.remove(sourceKey(row.input))
            removeCache(for: [row.output, row.applied])
        }
        rows.removeAll { selection.contains($0.id) }
        clearSelection()
        if rows.isEmpty { showingResults = false }
    }

    func restoreSelection() {
        guard canRestore else { return }
        let indices = rows.indices.filter { selection.contains(rows[$0].id) }
        restoring = true
        activity = "正在恢复"
        compressionFeedback = nil
        notice = ""
        Task {
            defer { restoring = false; activity = nil }
            for index in indices {
                guard let original = rows[index].applied ?? rows[index].output,
                      original.compressed != nil else { continue }
                if rows[index].exportFailed { rows[index].exportFailed = false }
                let row = rows[index]
                do {
                    if let applied = row.applied {
                        try await inBackground { try Compression.restore(row.input, from: applied) }
                    }
                    let uncompressed = Output(original: original.original, compressed: nil,
                                              originalSize: original.originalSize, resultSize: original.originalSize,
                                              pngMethod: nil)
                    removeCache(for: [row.output, row.applied], keeping: [uncompressed])
                    if let compressed = original.compressed { try? FileManager.default.removeItem(at: compressed) }
                    let previousSize = row.output?.resultSize ?? original.resultSize
                    var restored = row
                    restored.output = uncompressed
                    restored.applied = nil
                    restored.stage = .restored
                    restored.completion = previousSize < uncompressed.resultSize
                        ? Row.Completion(date: Date(), inputSize: previousSize) : nil
                    restored.writeIssue = nil
                    restored.exportedURL = nil
                    rows[index] = restored
                } catch {
                    rows[index].writeIssue = "恢复失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func sourceKey(_ input: Input) -> URL {
        input.issue == nil ? input.url.resolvingSymlinksInPath() : input.url.standardizedFileURL
    }

    private func removeCache(for outputs: [Output?], keeping kept: [Output?] = []) {
        let retained = Set(kept.compactMap { $0?.original.deletingLastPathComponent() })
        for directory in Set(outputs.compactMap({ $0?.original.deletingLastPathComponent() })).subtracting(retained) {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func reveal(_ id: URL) {
        guard canInspectResults, let row = rows.first(where: { $0.id == id }),
              let target = row.revealTarget(in: outputMode) else { return }
        guard (try? target.url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
            notice = "文件已移动或删除"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([target.url])
    }

    func export() {
        guard outputMode == .copy, !busy, !targets.isEmpty else { return }
        let work = targets
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "导出到此处"
        panel.directoryURL = UserDefaults.standard.url(forKey: "exportDirectory")
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        compressionFeedback = nil
        exportNotice = nil
        UserDefaults.standard.set(directory, forKey: "exportDirectory")
        exporting = true
        notice = ""
        Task {
            var succeeded = 0
            var failures: [ExportFailure] = []
            for row in work {
                guard let output = row.output, let index = rows.firstIndex(where: { $0.id == row.id }) else { continue }
                do {
                    let destination = try await inBackground {
                        try Compression.export(row.input, output: output, to: directory)
                    }
                    rows[index].exportedURL = destination
                    rows[index].exportFailed = false
                    succeeded += 1
                } catch {
                    rows[index].exportFailed = true
                    failures.append(ExportFailure(file: row.input.url, reason: exportFailureReason(error)))
                }
            }
            exportFailures = failures
            exportNotice = WorkspaceNotice.exportResult(succeeded: succeeded, failed: failures.count)
            exporting = false
        }
    }

    private func exportFailureReason(_ error: Error) -> String {
        if let issue = error as? FileIssue { return issue.message }
        let failure = error as NSError
        if failure.domain == NSCocoaErrorDomain {
            switch failure.code {
            case NSFileWriteNoPermissionError:
                return "没有权限写入所选文件夹。"
            case NSFileReadNoPermissionError:
                return "没有权限读取待导出的文件。"
            case NSFileWriteVolumeReadOnlyError:
                return "目标磁盘为只读，无法写入。"
            case NSFileWriteOutOfSpaceError:
                return "目标磁盘空间不足。"
            case NSFileReadNoSuchFileError:
                return "找不到待导出的文件。"
            case NSFileNoSuchFileError:
                return "导出所需的文件或文件夹已不存在。"
            case NSFileWriteInvalidFileNameError:
                return "目标位置不支持此文件名。"
            default:
                break
            }
        }
        return "无法将文件写入所选位置（错误代码 \(failure.code)）。"
    }
}

func fileSize(_ bytes: Int) -> String {
    if bytes == 0 { return "0 B" }
    return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

@main
struct Slimmer: App {
    @StateObject private var workspace = Workspace()

    var body: some Scene {
        Window("Slimmer", id: "main") {
            WorkspaceView(workspace: workspace)
                .frame(minWidth: 720, minHeight: 450)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 920, height: 600)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("添加文件…", action: workspace.chooseFiles)
                    .keyboardShortcut("o")
                    .disabled(workspace.busy)
                Button("导出…", action: workspace.export)
                    .keyboardShortcut("e")
                    .disabled(!workspace.showingResults || workspace.outputMode != .copy || workspace.busy || workspace.targets.isEmpty)
                Button("取消压缩", action: workspace.cancel)
                    .keyboardShortcut(.escape, modifiers: [])
                    .disabled(workspace.activity == nil)
            }
            CommandGroup(after: .pasteboard) {
                Button("选择全部图片", action: workspace.selectAll)
                    .disabled(!workspace.showingResults)
                Button("删除所选记录", action: workspace.removeSelection)
                    .disabled(!workspace.showingResults || !workspace.canRemove)
            }
        }
    }
}

struct WorkspaceView: View {
    @ObservedObject var workspace: Workspace
    @State private var dropLocation: CGPoint?
    @State private var compared: Row?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topTrailing) {
                Palette.canvas
                if workspace.showingResults {
                    CompressionResults(workspace: workspace) { compared = $0 }
                } else {
                    ZStack(alignment: .topTrailing) {
                        emptyState
                        WorkspaceMenus(workspace: workspace)
                    }
                    .tooltipLayer()
                }
                if let dropLocation, !workspace.busy {
                    FileDropFeedback(location: dropLocation, size: geometry.size)
                }
            }
            .onDrop(of: [.fileURL], delegate: WorkspaceFileDrop(
                location: $dropLocation, size: geometry.size,
                canDrop: { !workspace.busy }, accept: workspace.add
            ))
            .overlay(alignment: .bottom) {
                WorkspaceFeedbackPresentation(
                    feedback: workspace.exportNotice.map(CompressionFeedback.result) ?? workspace.compressionFeedback,
                    resultDuration: workspace.exportNotice == nil ? .seconds(3) : .milliseconds(1_500),
                    cancel: workspace.cancel, dismiss: workspace.dismissFeedback
                )
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .tint(Palette.primary)
        .background { WorkspaceWindow() }
        .preferredColorScheme(.light)
        .onChange(of: workspace.busy) { _, busy in
            if busy { dropLocation = nil }
        }
        .onChange(of: workspace.showingResults) {
            dropLocation = nil
        }
        .task(id: dropLocation != nil) {
            // SwiftUI can omit an exit callback when a drag ends without a drop.
            while dropLocation != nil, !Task.isCancelled {
                if NSEvent.pressedMouseButtons == 0 {
                    dropLocation = nil
                    break
                }
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
        .sheet(item: $compared) { row in
            ComparisonView(row: row)
                .presentationBackground(Palette.canvas)
        }
        .sheet(isPresented: $workspace.showingExportReport) {
            ExportFailureReport(title: workspace.exportFailureTitle, failures: workspace.exportFailures) {
                workspace.showingExportReport = false
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 32) {
            VStack(spacing: 8) {
                Text("拖入图片或文件夹，轻松瘦身不翻车")
                    .font(.custom("PingFangSC-Medium", size: 24))
                    .foregroundStyle(Palette.primary)
                    .frame(height: 34)
                Text("JPEG / PNG / GIF / WebP / HEIC")
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.secondary)
                    .frame(height: 17)
            }
            Button(action: workspace.chooseFiles) {
                Text("添加文件")
                    .font(.custom("PingFangSC-Regular", size: 16))
                    .foregroundStyle(.white)
                    .frame(width: 232, height: 56)
            }
            .buttonStyle(WorkspaceControlStyle(.action, cornerRadius: 28, showsShadow: false))
            .disabled(workspace.busy)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 6) {
                if let activity = workspace.activity {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(activity)
                        Button("取消", action: workspace.cancel)
                    }
                } else if !workspace.notice.isEmpty {
                    Text(workspace.notice)
                }
                outputModeLabel
            }
            .font(.custom("PingFangSC-Regular", size: 12))
            .foregroundStyle(Palette.secondary)
            .padding([.leading, .bottom], 12)
        }
    }

    private var outputModeLabel: some View {
        Text(workspace.outputMode.rawValue)
            .font(.custom("PingFangSC-Regular", size: 12))
            .foregroundStyle(Palette.secondary)
            .frame(height: 16)
            .accessibilityLabel("输出模式：\(workspace.outputMode.rawValue)")
    }

}
