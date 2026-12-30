import AppKit
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

enum Stage: Equatable {
    case queued, running, ready, skipped, unchanged, restored, cancelled, failed(String)
    case unsupportedFormat(String)
    case sizeLimitMissed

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
        case .sizeLimitMissed: "未达标"
        }
    }
}

struct Row: Identifiable {
    struct WriteIssue {
        enum Operation: String {
            case overwrite = "覆盖失败"
            case restore = "恢复失败"
        }

        let operation: Operation
        let reason: String
    }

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
    var writeIssue: Row.WriteIssue?
    var exportedURL: URL?
    var exportFailureReason: String?
    var conversionTarget: ImageFormat? = nil
    var importQuality: ImportQuality? = nil
    var processingPreset: Preset?
    var reprocessIssue: String?

    var hasSettled: Bool { stage != .queued && stage != .running }
    var currentFormat: ImageFormat? {
        output?.convertedTo ?? output?.sourceFormat ?? ImageFormat(fileExtension: input.url.pathExtension)
    }

    func previousQuality(defaultPreset: Preset) -> ImportQuality {
        importQuality ?? .preset(processingPreset ?? defaultPreset)
    }

    var canCompare: Bool { hasSettled && output != nil && stage != .sizeLimitMissed }
    var appliedURL: URL? { applied?.replacementURL(for: input) }

    func revealTarget(in mode: OutputMode) -> (url: URL, title: String)? {
        guard hasSettled else { return nil }
        if let exportedURL { return (exportedURL, "定位导出文件") }
        if mode == .overwrite {
            if let appliedURL { return (appliedURL, "定位覆盖后的文件") }
            return (input.url, "定位原文件")
        }
        if conversionTarget != nil {
            if case .failed = stage { return (input.url, "定位原文件") }
            if case .unsupportedFormat = stage { return (input.url, "定位原文件") }
            if stage == .cancelled { return (input.url, "定位原文件") }
        }
        if stage == .skipped || stage == .restored || stage == .sizeLimitMissed { return (input.url, "定位原文件") }
        return nil
    }

    var canRecompress: Bool {
        guard stage != .unchanged, let output else { return false }
        return stage == .restored || stage == .sizeLimitMissed || output.compressed != nil || output.alreadyCompressed
    }
}

enum OutputMode: String, CaseIterable, Sendable {
    case copy = "保留原图"
    case overwrite = "原地覆盖"
}

struct ReprocessSettings {
    var format: ImageFormat?
    var quality: ImportQuality?
    var hasChanges: Bool { format != nil || quality != nil }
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
    @Published private(set) var importChoice: ImportChoice?
    private var pendingImportDrops: [AsyncStream<(Int, URL)>] = []
    @Published var showingReprocess = false
    @Published var showingAboutProduct = false
    @Published var showingFeedbackFallback = false
    private var openingFeedback = false
    @Published var preset = Preset(rawValue: UserDefaults.standard.string(forKey: "preset") ?? "") ?? .balanced {
        didSet { UserDefaults.standard.set(preset.rawValue, forKey: "preset") }
    }
    @Published var outputMode = OutputMode(rawValue: UserDefaults.standard.string(forKey: "outputMode") ?? "") ?? .copy {
        didSet { UserDefaults.standard.set(outputMode.rawValue, forKey: "outputMode") }
    }
    @Published var appearance = WorkspaceAppearance(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .light {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "appearance") }
    }
    @Published var activity: String?
    @Published private(set) var compressionFeedback: CompressionFeedback?
    @Published var exporting = false
    @Published private var revealNotice: WorkspaceNotice?
    @Published private(set) var exportNotice: WorkspaceNotice?
    @Published var showingExportReport = false
    @Published private(set) var exportFailures: [ExportFailure] = []
    var exportFailureTitle: String { "\(exportFailures.count) 张导出失败" }
    var feedback: CompressionFeedback? {
        if let exportNotice { return .result(exportNotice) }
        if case .progress = compressionFeedback { return compressionFeedback }
        return revealNotice.map(CompressionFeedback.result) ?? compressionFeedback
    }
    @Published private var clearingBatch = false
    @Published private var restoring = false
    private var task: Task<Void, Never>?
    private let cache = FileManager.default.temporaryDirectory.appendingPathComponent("Slimmer-" + UUID().uuidString)
    private var known: Set<URL> = []
    private var knownResults = UserDefaults.standard.dictionary(forKey: "compressedFingerprints") as? [String: [Data]] ?? [:]
    private var selectionAnchor: URL?

    deinit { try? FileManager.default.removeItem(at: cache) }

    var showsExport: Bool { outputMode == .copy || rows.contains { $0.stage == .sizeLimitMissed } }
    var targets: [Row] {
        rows.filter { row in
            row.output != nil && (outputMode == .copy || row.stage == .sizeLimitMissed)
                && (selection.isEmpty || selection.contains(row.id))
        }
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
    var showsWorkspacePanel: Bool {
        importChoice != nil || showingReprocess || showingAboutProduct || showingFeedbackFallback || showingExportReport
    }
    var canDropOnModeCard: Bool { !busy && importChoice?.isChoosingMode == true }
    var selectedRows: [Row] { rows.filter { selection.contains($0.id) } }
    var canReprocessSelection: Bool { !busy && !selection.isEmpty }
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
        guard !busy, !showsWorkspacePanel else { return }
        importChoice = .mode
    }

    func showAboutProduct() {
        guard !busy, !showsWorkspacePanel else { return }
        showingAboutProduct = true
    }

    func openFeedback() {
        guard !busy, !showsWorkspacePanel, !openingFeedback else { return }
        openingFeedback = true
        Task {
            defer { openingFeedback = false }
            if await FeedbackEmail.openDraft() { return }
            showingFeedbackFallback = true
        }
    }

    func dismissImportChoice() {
        importChoice = nil
        pendingImportDrops.removeAll()
    }

    func returnToImportMode() {
        guard importChoice?.canGoBack == true else { return }
        pendingImportDrops.removeAll()
        importChoice = .mode
    }

    func chooseImportMode(_ mode: ImportMode) {
        guard !busy, importChoice?.isChoosingMode == true else { return }
        switch mode {
        case .original: finishImportChoice(settings: nil)
        case .conversion: importChoice = .format(canGoBack: true)
        }
    }

    var canDropOnImportOptions: Bool { !busy && importChoice?.isChoosingFormat == true }

    func appendImportDrop(_ files: AsyncStream<(Int, URL)>) {
        guard canDropOnImportOptions else { return }
        pendingImportDrops.append(files)
    }

    func startImportProcessing(_ settings: ImportProcessing) {
        guard !busy, importChoice?.isChoosingFormat == true, settings.isValid else { return }
        finishImportChoice(settings: settings)
    }

    private func finishImportChoice(settings: ImportProcessing?) {
        let batches = pendingImportDrops
        dismissImportChoice()
        if batches.isEmpty {
            openFiles(settings: settings)
        } else {
            addDroppedFiles(batches, settings: settings)
        }
    }

    func receiveDrop(_ mode: ImportMode, _ urls: AsyncStream<(Int, URL)>) {
        guard !busy, !showsWorkspacePanel else { return }
        startFileDrop(mode, urls, canGoBack: false)
    }

    func receiveModeCardDrop(_ mode: ImportMode, _ urls: AsyncStream<(Int, URL)>) {
        guard canDropOnModeCard else { return }
        startFileDrop(mode, urls, canGoBack: true)
    }

    private func startFileDrop(_ mode: ImportMode, _ urls: AsyncStream<(Int, URL)>, canGoBack: Bool) {
        pendingImportDrops.append(urls)
        switch mode {
        case .original: finishImportChoice(settings: nil)
        case .conversion: importChoice = .format(canGoBack: canGoBack)
        }
    }

    private func openFiles(settings: ImportProcessing?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "添加"
        if panel.runModal() == .OK { add(panel.urls, settings: settings) }
    }

    func add(_ urls: [URL], convertingTo target: ImageFormat? = nil, settings: ImportProcessing? = nil) {
        guard !urls.isEmpty else { return }
        importFiles(convertingTo: settings?.format ?? target, quality: settings?.quality) { urls }
    }

    private func addDroppedFiles(_ batches: [AsyncStream<(Int, URL)>], settings: ImportProcessing?) {
        importFiles(convertingTo: settings?.format, quality: settings?.quality) {
            var urls: [URL] = []
            for batch in batches {
                var files: [(Int, URL)] = []
                for await file in batch { files.append(file) }
                urls.append(contentsOf: files.sorted { $0.0 < $1.0 }.map(\.1))
            }
            return urls
        }
    }

    private func importFiles(convertingTo target: ImageFormat?, quality: ImportQuality?, _ resolveURLs: @escaping () async -> [URL]) {
        guard !busy else { return }
        revealNotice = nil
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
                let appliedPaths = Set(rows.compactMap { $0.appliedURL?.resolvingSymlinksInPath() })
                let additions = inputs.compactMap { input, size -> Row? in
                    let key = sourceKey(input)
                    guard !appliedPaths.contains(key), known.insert(key).inserted else { return nil }
                    return Row(input: input, sourceSize: size, conversionTarget: target, importQuality: quality)
                }
                rows.append(contentsOf: additions)
                showingResults = !rows.isEmpty
                if start > 0, let first = additions.first {
                    pendingAppendScroll = ResultListAppend(firstRowID: first.id, firstRowIndex: start)
                }
                let duplicates = inputs.count - additions.count
                guard rows.count > start else {
                    compressionFeedback = .result(CompressionBatchSummary(duplicates: duplicates, conversion: target != nil, target: target, sizeLimit: quality?.sizeLimit != nil).notice())
                    return
                }
                await process(Array(start..<rows.count), duplicates: duplicates)
            } catch is CancellationError {
                if !clearingBatch {
                    compressionFeedback = .result(WorkspaceNotice(tone: .warning, title: target == nil ? "压缩已取消" : "压缩并转换已取消", detail: "已取消导入。"))
                }
            } catch {
                if !clearingBatch {
                    compressionFeedback = .result(WorkspaceNotice(tone: .failure, title: target == nil ? "压缩失败" : "处理失败", detail: error.localizedDescription))
                }
            }
        }
    }

    func recompressSelection() {
        guard canRecompress else { return }
        let indices = rows.indices.filter {
            selection.contains(rows[$0].id) && rows[$0].canRecompress
        }
        revealNotice = nil
        exportNotice = nil
        compressionFeedback = nil
        activity = "正在压缩"
        task = Task {
            defer { activity = nil; task = nil }
            await process(indices, recompressing: true)
        }
    }

    func chooseReprocess() {
        guard canReprocessSelection, !showsWorkspacePanel else { return }
        showingReprocess = true
    }

    func reprocessSelection(_ settings: ReprocessSettings) {
        guard showingReprocess, canReprocessSelection, settings.hasChanges,
              settings.format?.canEncode != false else { return }
        let indices = rows.indices.filter { selection.contains(rows[$0].id) }
        guard !indices.isEmpty else { return }
        showingReprocess = false
        revealNotice = nil
        exportNotice = nil
        compressionFeedback = nil
        activity = "正在重新处理"
        task = Task {
            defer { activity = nil; task = nil }
            await process(indices, reprocessing: settings)
        }
    }

    private func process(_ indices: [Int], recompressing: Bool = false, duplicates: Int = 0,
                         reprocessing: ReprocessSettings? = nil) async {
        let formats = Set(indices.compactMap { rows[$0].conversionTarget })
        let converting = !formats.isEmpty
        let defaultPreset = preset
        let usesSizeLimit: Bool
        if let reprocessing {
            usesSizeLimit = indices.allSatisfy {
                (reprocessing.quality ?? rows[$0].previousQuality(defaultPreset: defaultPreset)).sizeLimit != nil
            }
        } else {
            usesSizeLimit = indices.contains { rows[$0].importQuality?.sizeLimit != nil }
        }
        activity = reprocessing != nil ? "正在重新处理" : (converting ? "正在压缩并转换" : "正在压缩")
        let mode = outputMode
        let cache = self.cache
        var fingerprints = knownResults.mapValues(Set.init)
        var newFingerprints: [String: [Data]] = [:]
        var pendingResults: [Task<Void, Never>] = []
        var summary = CompressionBatchSummary(duplicates: duplicates, conversion: converting,
                                              target: formats.count == 1 ? formats.first : nil,
                                              reprocessing: reprocessing != nil, sizeLimit: usesSizeLimit)
        defer {
            if !newFingerprints.isEmpty {
                for (key, hashes) in newFingerprints {
                    knownResults[key] = Array((knownResults[key, default: []] + hashes).suffix(4_096))
                }
                UserDefaults.standard.set(knownResults, forKey: "compressedFingerprints")
            }
        }
        compressionFeedback = .progress(CompressionProgress(total: indices.count, conversion: converting,
                                                            reprocessing: reprocessing != nil))
        for (position, index) in indices.enumerated() {
            if Task.isCancelled {
                if reprocessing == nil, rows[index].output == nil { rows[index].stage = .cancelled }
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
            let importQuality = reprocessing.map { $0.quality ?? previous.previousQuality(defaultPreset: defaultPreset) }
                ?? previous.importQuality
            let preset: Preset
            if case .preset(let selected)? = importQuality {
                preset = selected
            } else if importQuality?.sizeLimit != nil {
                preset = .compact
            } else {
                preset = defaultPreset
            }
            let target: ImageFormat?
            if let reprocessing {
                target = reprocessing.format ?? previous.output?.convertedTo
                    ?? (previous.currentFormat == .avif ? .avif : nil)
            } else {
                target = previous.conversionTarget
            }
            let loadingDeadline = ContinuousClock.now + .milliseconds(500)
            rows[index].stage = .running
            rows[index].completion = nil
            rows[index].reprocessIssue = nil
            if reprocessing != nil { rows[index].conversionTarget = target }
            if previous.thumbnail == nil, previous.input.issue == nil {
                rows[index].thumbnail = try? await inBackground {
                    Compression.preview(previous.input.url, maxPixels: 96)
                }
            }

            var candidate: Output?
            do {
                let priorResult = recompressing ? previous.output : nil
                let known = recompressing || reprocessing != nil || importQuality != nil ? [] : fingerprints[preset.rawValue, default: []]
                let startsFromOriginal = reprocessing != nil || importQuality != nil
                let originalSource = startsFromOriginal ? (previous.applied ?? previous.output)?.original : nil
                let (output, matchesPrevious) = try await inBackground {
                    try autoreleasepool {
                        let output = try Compression.process(previous.input, preset: preset, cache: cache,
                                                             previous: startsFromOriginal ? nil : priorResult, knownResults: known,
                                                             convertingTo: target, originalSource: originalSource,
                                                             importQuality: importQuality)
                        guard let priorResult else { return (output, false) }
                        if output.file == priorResult.file { return (output, true) }
                        guard output.resultSize == priorResult.resultSize,
                              output.convertedTo == priorResult.convertedTo,
                              let before = try? Data(contentsOf: priorResult.file, options: .mappedIfSafe),
                              let after = try? Data(contentsOf: output.file, options: .mappedIfSafe)
                        else { return (output, false) }
                        return (output, before == after)
                    }
                }
                candidate = output
                try Task.checkCancellation()
                let retryingOverwrite = mode == .overwrite && previous.writeIssue != nil
                    && output.compressed != nil && previous.applied?.file != output.file
                if let priorResult, matchesPrevious, !retryingOverwrite {
                    var retained = previous
                    switch priorResult.sizeLimitResult {
                    case .alreadyWithin: summary.alreadyWithinLimit += 1
                    case .reached:
                        summary.recordSuccess(inputSize: priorResult.resultSize, resultSize: priorResult.resultSize)
                    case .missed: summary.missedLimit += 1
                    case nil:
                        if priorResult.convertedTo != nil {
                            summary.retainedConversions += 1
                        } else {
                            retained.stage = .unchanged
                            summary.minimum += 1
                        }
                    }
                    rows[index] = retained
                    removeCache(for: [output], keeping: [priorResult, retained.applied])
                    continue
                }
                var applied = previous.applied
                var writeIssue: Row.WriteIssue?
                if mode == .overwrite, output.sizeLimitResult?.missed != true,
                   output.overwriteFile != nil || (reprocessing != nil && previous.applied != nil) {
                    do {
                        let appliedOutput = try await inBackground {
                            try Task.checkCancellation()
                            if output.overwriteFile != nil {
                                let wrote = try Compression.overwrite(previous.input, output: output, replacing: previous.applied)
                                return wrote || previous.applied != nil ? output : nil
                            }
                            if let previousApplied = previous.applied {
                                try Compression.restore(previous.input, from: previousApplied)
                            }
                            return nil
                        }
                        applied = appliedOutput
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        writeIssue = Row.WriteIssue(operation: .overwrite, reason: error.localizedDescription)
                    }
                }
                if reprocessing != nil, let writeIssue {
                    var retained = previous
                    retained.reprocessIssue = "覆盖失败：\(writeIssue.reason)"
                    rows[index] = retained
                    removeCache(for: [output], keeping: [previous.output, previous.applied])
                    summary.failed += 1
                    continue
                }
                let result = writeIssue == nil ? output : priorResult ?? output
                if let compressed = result.compressed, result.sizeLimitResult?.missed != true,
                   mode == .copy || writeIssue == nil,
                   let digest = try? await inBackground({ Data(SHA256.hash(data: try Data(contentsOf: compressed))) }),
                   fingerprints[preset.rawValue, default: []].insert(digest).inserted {
                    newFingerprints[preset.rawValue, default: []].append(digest)
                }
                let baseline = retryingOverwrite ? previous.applied?.resultSize : priorResult?.resultSize
                let inputSize = reprocessing != nil ? (previous.output?.resultSize ?? result.originalSize)
                    : (baseline ?? result.originalSize)
                let stage: Stage
                if let writeIssue {
                    stage = .failed("覆盖失败：\(writeIssue.reason)")
                    summary.failed += 1
                } else if result.sizeLimitResult?.missed == true {
                    stage = .sizeLimitMissed
                    summary.missedLimit += 1
                } else if case .alreadyWithin? = result.sizeLimitResult {
                    stage = .ready
                    summary.alreadyWithinLimit += 1
                } else if result.alreadyCompressed {
                    stage = .skipped
                    summary.skipped += 1
                } else if result.compressed != nil || (reprocessing != nil && previous.output?.compressed != nil) {
                    stage = result.compressed != nil ? .ready : .unchanged
                    summary.recordSuccess(inputSize: inputSize,
                                          resultSize: result.resultSize, converted: result.convertedTo != nil)
                } else {
                    stage = .unchanged
                    summary.minimum += 1
                }
                let publish = { @MainActor [self, applied, writeIssue] in
                    var row = rows[index]
                    if row.output?.file != result.file {
                        row.exportedURL = nil
                        row.exportFailureReason = nil
                    }
                    row.output = result
                    row.applied = applied
                    row.writeIssue = writeIssue
                    row.stage = stage
                    if writeIssue == nil { row.processingPreset = preset }
                    if reprocessing != nil {
                        row.importQuality = importQuality
                    }
                    if stage == .ready {
                        row.completion = Row.Completion(date: Date(), inputSize: inputSize)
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
                var retained = previous
                if reprocessing == nil, previous.output == nil { retained.stage = .cancelled }
                rows[index] = retained
                summary.unfinished += 1
            } catch {
                removeCache(for: [candidate], keeping: [previous.output, previous.applied])
                if reprocessing != nil {
                    var retained = previous
                    retained.reprocessIssue = error.localizedDescription
                    rows[index] = retained
                    summary.failed += 1
                } else if (error as? FileIssue)?.unsupportedFormat == true {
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
        if revealNotice?.id == id { revealNotice = nil }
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
        showingReprocess = false
        pendingAppendScroll = nil
        rows.removeAll()
        known.removeAll()
        clearSelection()
        compressionFeedback = nil
        revealNotice = nil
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
        revealNotice = nil
        Task {
            defer { restoring = false; activity = nil }
            for index in indices {
                guard let original = rows[index].applied ?? rows[index].output,
                      original.compressed != nil else { continue }
                let row = rows[index]
                do {
                    if let applied = row.applied {
                        try await inBackground { try Compression.restore(row.input, from: applied) }
                    }
                    let uncompressed = Output(original: original.original, compressed: nil,
                                              originalSize: original.originalSize, resultSize: original.originalSize,
                                              pngMethod: nil, sourceFormat: original.sourceFormat)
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
                    restored.reprocessIssue = nil
                    restored.exportedURL = nil
                    restored.exportFailureReason = nil
                    rows[index] = restored
                } catch {
                    rows[index].writeIssue = Row.WriteIssue(operation: .restore, reason: error.localizedDescription)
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
            revealNotice = WorkspaceNotice(tone: .warning, title: "文件已移动或删除", detail: nil)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([target.url])
    }

    func export() {
        guard !showsWorkspacePanel, !busy, !targets.isEmpty else { return }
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
        revealNotice = nil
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
                    rows[index].exportFailureReason = nil
                    succeeded += 1
                } catch {
                    let reason = exportFailureReason(error)
                    rows[index].exportFailureReason = reason
                    failures.append(ExportFailure(file: row.input.url, reason: reason))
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
                    .disabled(workspace.busy || workspace.showsWorkspacePanel)
                Button("导出…", action: workspace.export)
                    .keyboardShortcut("e")
                    .disabled(!workspace.showingResults || workspace.showsWorkspacePanel || workspace.busy || workspace.targets.isEmpty)
                Button("取消压缩", action: workspace.cancel)
                    .keyboardShortcut(.escape, modifiers: [])
                    .disabled(workspace.activity == nil)
            }
            CommandGroup(after: .pasteboard) {
                Button("选择全部图片", action: workspace.selectAll)
                    .disabled(!workspace.showingResults || workspace.showsWorkspacePanel)
                Button("删除所选记录", action: workspace.removeSelection)
                    .disabled(!workspace.showingResults || workspace.showsWorkspacePanel || !workspace.canRemove)
            }
        }
    }
}

struct WorkspaceView: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dropSession = FileDropSession()
    @State private var homePointer: CGPoint?
    @State private var compared: Row?

    private var workspacePanelAnimation: Animation {
        if reduceMotion { return .easeInOut(duration: 0.18) }
        if workspace.showsWorkspacePanel {
            return .timingCurve(0.30, 0.04, 0.20, 1, duration: 0.28)
        }
        return .timingCurve(0.42, 0.05, 0.78, 0.60, duration: 0.26)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topTrailing) {
                Palette.canvas
                if workspace.showingResults {
                    CompressionResults(workspace: workspace) { compared = $0 }
                } else {
                    ZStack(alignment: .topTrailing) {
                        emptyState(size: geometry.size)
                        WorkspaceMenus(workspace: workspace)
                    }
                    .tooltipLayer()
                }
                if dropSession.showsPreview, let dropHover = dropSession.hover, !workspace.busy {
                    FileDropFeedback(hover: dropHover, size: geometry.size, outputMode: workspace.outputMode)
                }
            }
            .onDrop(of: [.fileURL], delegate: WorkspaceFileDrop(
                session: $dropSession, size: geometry.size, reduceMotion: reduceMotion,
                canDrop: { !workspace.busy && !workspace.showsWorkspacePanel }, accept: workspace.receiveDrop
            ))
            .overlay(alignment: .bottom) {
                WorkspaceFeedbackPresentation(
                    feedback: workspace.feedback,
                    resultDuration: workspace.exportNotice == nil ? .seconds(3) : .milliseconds(1_500),
                    cancel: workspace.cancel, dismiss: workspace.dismissFeedback
                )
            }
            .accessibilityHidden(workspace.showsWorkspacePanel)
            .overlay(alignment: .bottom) {
                ZStack(alignment: .bottom) {
                    if workspace.showsWorkspacePanel {
                        Color.black.opacity(colorScheme == .dark ? 0.55 : 0.30)
                            .ignoresSafeArea()
                            .accessibilityHidden(true)
                            .onTapGesture {}
                            .transition(.opacity)
                        Group {
                            if let choice = workspace.importChoice {
                                ImportChoicePanel(choice: choice, workspace: workspace)
                            } else if workspace.showingFeedbackFallback || workspace.showingAboutProduct || workspace.showingExportReport {
                                Group {
                                    if workspace.showingExportReport {
                                        ExportFailureReport(title: workspace.exportFailureTitle, failures: workspace.exportFailures) {
                                            workspace.showingExportReport = false
                                        }
                                    } else if workspace.showingFeedbackFallback {
                                        FeedbackFallbackPanel(close: { workspace.showingFeedbackFallback = false })
                                    } else {
                                        AboutProductPanel(close: { workspace.showingAboutProduct = false })
                                    }
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                ReprocessChoicePanel(rows: workspace.selectedRows, defaultPreset: workspace.preset,
                                                     close: { workspace.showingReprocess = false },
                                                     submit: workspace.reprocessSelection)
                            }
                        }
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                            .zIndex(1)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .clipped()
                .animation(workspacePanelAnimation, value: workspace.showsWorkspacePanel)
                .allowsHitTesting(workspace.showsWorkspacePanel)
                .tooltipLayer()
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .tint(Palette.primary)
        .background { WorkspaceWindow() }
        .onChange(of: workspace.appearance, initial: true) { _, appearance in
            // A nil override lets AppKit and SwiftUI inherit the system appearance.
            let native = appearance.nativeAppearance
            if NSApp.appearance?.name != native?.name { NSApp.appearance = native }
        }
        .onChange(of: workspace.busy) { _, busy in
            if busy { dropSession = FileDropSession() }
        }
        .onChange(of: workspace.showingResults) {
            dropSession = FileDropSession()
            homePointer = nil
        }
        .task(id: dropSession.showsPreview) {
            guard dropSession.showsPreview, await waitForUnreportedFileDragEnd() else { return }
            dropSession.showsPreview = false
        }
        .sheet(item: $compared) { row in
            ComparisonView(row: row)
                .presentationBackground(Palette.canvas)
        }
    }

    private func emptyState(size: CGSize) -> some View {
        VStack(spacing: 0) {
            HomeFileCharacters(pointer: homePointer, isVisible: !workspace.showsWorkspacePanel && !dropSession.showsPreview)
                .padding(.bottom, 24)
            Text("拖入图片或文件夹，轻松瘦身不翻车")
                .font(.custom("PingFangSC-Medium", size: 24))
                .foregroundStyle(Palette.primary)
                .frame(height: 34)
                .padding(.bottom, 40)
            Button(action: workspace.chooseFiles) {
                Text("添加文件")
                    .font(.custom("PingFangSC-Regular", size: 16))
                    .frame(width: 232, height: 56)
            }
            .buttonStyle(WorkspaceControlStyle(.action, cornerRadius: 28, showsShadow: false))
            .disabled(workspace.busy)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .coordinateSpace(name: HomeFileCharacters.coordinateSpace)
        .onContinuousHover { phase in
            switch phase {
            case let .active(point):
                let inside = CGRect(origin: .zero, size: size).contains(point)
                homePointer = !reduceMotion && inside ? point : nil
            case .ended: homePointer = nil
            }
        }
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 6) {
                if let activity = workspace.activity {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(activity)
                        Button("取消", action: workspace.cancel)
                    }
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
