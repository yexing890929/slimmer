import AppKit
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

enum Stage: Equatable {
    case queued, running, ready, skipped, unchanged, restored, cancelled, failed(String)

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
        }
    }
}

struct Row: Identifiable {
    let input: Input
    var id: URL { input.id }
    var stage = Stage.queued
    var output: Output?
    var applied: Output?
    var sourceSize: Int?
    var finishedAt: Date?
    var thumbnail: CGImage?
    var exportIssue: String?

    var canRecompress: Bool {
        guard stage != .unchanged, let output else { return false }
        return stage == .restored || output.compressed != nil || output.alreadyCompressed
    }
}

enum OutputMode: String, CaseIterable, Sendable {
    case copy = "保留原图"
    case overwrite = "原地覆盖"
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
    @Published private(set) var showingResults = false
    @Published var selection: Set<URL> = []
    @Published var preset = Preset(rawValue: UserDefaults.standard.string(forKey: "preset") ?? "") ?? .balanced {
        didSet { UserDefaults.standard.set(preset.rawValue, forKey: "preset") }
    }
    @Published var outputMode = OutputMode(rawValue: UserDefaults.standard.string(forKey: "outputMode") ?? "") ?? .copy {
        didSet { UserDefaults.standard.set(outputMode.rawValue, forKey: "outputMode") }
    }
    @Published var activity: String?
    @Published var progress = ""
    @Published var exporting = false
    @Published var notice = ""
    @Published var showingExportReport = false
    @Published private var clearingBatch = false
    private var task: Task<Void, Never>?
    private let cache = FileManager.default.temporaryDirectory.appendingPathComponent("Slimmer-" + UUID().uuidString)
    private var known: Set<URL> = []
    private var knownResults = UserDefaults.standard.dictionary(forKey: "compressedFingerprints") as? [String: [Data]] ?? [:]
    private var selectionAnchor: URL?

    deinit { try? FileManager.default.removeItem(at: cache) }

    var targets: [Row] {
        rows.filter { $0.output != nil && (selection.isEmpty || selection.contains($0.id)) }
    }
    var busy: Bool { activity != nil || exporting || clearingBatch }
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
        progress = ""
        activity = "正在扫描文件"
        task = Task {
            defer { activity = nil; task = nil }
            do {
                let urls = await resolveURLs()
                try Task.checkCancellation()
                guard !urls.isEmpty else { throw FileIssue("无法读取拖入的文件") }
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
                guard rows.count > start else {
                    notice = "没有新的文件可添加"
                    return
                }
                await process(Array(start..<rows.count))
            } catch is CancellationError {
                notice = "已取消导入"
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    func recompressSelection() {
        guard canRecompress else { return }
        let indices = rows.indices.filter {
            selection.contains(rows[$0].id) && rows[$0].canRecompress
        }
        notice = ""
        progress = ""
        activity = "正在压缩"
        task = Task {
            defer { activity = nil; task = nil }
            await process(indices, recompressing: true)
        }
    }

    private func process(_ indices: [Int], recompressing: Bool = false) async {
        activity = "正在压缩"
        let preset = self.preset
        let mode = outputMode
        let cache = self.cache
        var fingerprints = Set(knownResults[preset.rawValue, default: []])
        var newFingerprints: [Data] = []
        defer {
            if !newFingerprints.isEmpty {
                knownResults[preset.rawValue] = Array((knownResults[preset.rawValue, default: []] + newFingerprints).suffix(4_096))
                UserDefaults.standard.set(knownResults, forKey: "compressedFingerprints")
            }
        }
        progress = "0/\(indices.count)"
        for (position, index) in indices.enumerated() {
            if Task.isCancelled {
                if rows[index].output == nil { rows[index].stage = .cancelled }
                continue
            }
            defer { progress = "\(position + 1)/\(indices.count)" }
            let previous = rows[index]
            rows[index].stage = .running
            rows[index].finishedAt = nil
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
                rows[index].output = result
                rows[index].applied = applied
                rows[index].exportIssue = writeIssue
                if let writeIssue {
                    rows[index].stage = .failed("覆盖失败：\(writeIssue)")
                } else if result.alreadyCompressed {
                    rows[index].stage = .skipped
                } else if result.compressed != nil {
                    rows[index].stage = .ready
                    rows[index].finishedAt = Date()
                } else {
                    rows[index].stage = .unchanged
                }
                removeCache(for: [previous.output, previous.applied, output], keeping: [result, applied])
            } catch is CancellationError {
                removeCache(for: [candidate], keeping: [previous.output, previous.applied])
                rows[index].stage = previous.output == nil ? .cancelled : previous.stage
            } catch {
                removeCache(for: [candidate], keeping: [previous.output, previous.applied])
                rows[index].stage = .failed(error.localizedDescription)
            }
        }
        if Task.isCancelled { notice = "已取消，已完成的结果仍可使用" }
    }

    func cancel() { task?.cancel() }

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
        rows.removeAll()
        known.removeAll()
        clearSelection()
        progress = ""
        notice = ""
        showingExportReport = false
        showingResults = false
        try? FileManager.default.removeItem(at: cache)
    }

    func removeSelection() {
        guard canRemove else { return }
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
        activity = "正在恢复"
        progress = ""
        notice = ""
        Task {
            defer { activity = nil }
            for index in indices {
                let row = rows[index]
                guard let original = row.applied ?? row.output, original.compressed != nil else { continue }
                do {
                    if let applied = row.applied {
                        try await inBackground { try Compression.restore(row.input, from: applied) }
                    }
                    let uncompressed = Output(original: original.original, compressed: nil,
                                              originalSize: original.originalSize, resultSize: original.originalSize,
                                              pngMethod: nil)
                    rows[index].output = uncompressed
                    rows[index].applied = nil
                    rows[index].stage = .restored
                    rows[index].finishedAt = nil
                    rows[index].exportIssue = nil
                    removeCache(for: [row.output, row.applied], keeping: [uncompressed])
                    if let compressed = original.compressed { try? FileManager.default.removeItem(at: compressed) }
                } catch {
                    rows[index].exportIssue = "恢复失败：\(error.localizedDescription)"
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
        UserDefaults.standard.set(directory, forKey: "exportDirectory")
        exporting = true
        notice = ""
        Task {
            var succeeded = 0
            var failed = 0
            for row in work {
                guard let output = row.output, let index = rows.firstIndex(where: { $0.id == row.id }) else { continue }
                do {
                    try await inBackground { try Compression.export(row.input, output: output, to: directory) }
                    rows[index].exportIssue = nil
                    succeeded += 1
                } catch {
                    rows[index].exportIssue = error.localizedDescription
                    failed += 1
                }
            }
            notice = "已导出 \(succeeded) 张" + (failed == 0 ? "" : "，\(failed) 张导出失败")
            showingExportReport = failed > 0
            exporting = false
        }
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
                .frame(minWidth: 780, minHeight: 490)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 980, height: 640)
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
            VStack(alignment: .leading, spacing: 14) {
                Text(workspace.notice).font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(workspace.rows.filter { $0.exportIssue != nil }) { row in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.input.url.lastPathComponent).fontWeight(.medium)
                                Text(row.exportIssue ?? "").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("完成") { workspace.showingExportReport = false }.keyboardShortcut(.defaultAction)
            }
            .padding(24).frame(width: 460, height: 320)
            .presentationBackground(Palette.canvas)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 32) {
            VStack(spacing: 8) {
                Text("拖入图片或文件夹，让我们开始吧")
                    .font(.custom("PingFangSC-Semibold", size: 28))
                    .foregroundStyle(Palette.primary)
                    .frame(height: 40)
                Text("JPEG / PNG / GIF / WebP ...")
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.secondary)
                    .frame(height: 16)
            }
            Button(action: workspace.chooseFiles) {
                Text("添加文件")
                    .font(.custom("PingFangSC-Medium", size: 18))
                    .foregroundStyle(.white)
                    .frame(width: 240, height: 56)
            }
            .buttonStyle(WorkspaceControlStyle(.action))
            .disabled(workspace.busy)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 6) {
                if let activity = workspace.activity {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("\(activity)  \(workspace.progress)")
                        Button("取消", action: workspace.cancel)
                    }
                } else if !workspace.notice.isEmpty {
                    Text(workspace.notice)
                }
                outputModeLabel
            }
            .font(.custom("PingFangSC-Regular", size: 12))
            .foregroundStyle(Palette.secondary)
            .padding(.leading, 20).padding(.bottom, 16)
        }
    }

    private var outputModeLabel: some View {
        Text(workspace.outputMode.rawValue)
            .font(.system(size: 12))
            .foregroundStyle(Palette.secondary)
            .frame(height: 16)
            .accessibilityLabel("输出模式：\(workspace.outputMode.rawValue)")
    }

}
