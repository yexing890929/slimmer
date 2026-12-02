import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum Stage: Equatable {
    case queued, running, ready, unchanged, cancelled, failed(String)

    var label: String {
        switch self {
        case .queued: "等待中"
        case .running: "压缩中"
        case .ready: "已压缩"
        case .unchanged: "未缩小 · 保留原图"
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
    var thumbnail: CGImage?
    var exportIssue: String?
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
    @Published var rows: [Row] = []
    @Published var selection: Set<URL> = []
    @Published var preset = Preset(rawValue: UserDefaults.standard.string(forKey: "preset") ?? "") ?? .balanced {
        didSet { UserDefaults.standard.set(preset.rawValue, forKey: "preset") }
    }
    @Published var activity: String?
    @Published var progress = ""
    @Published var exporting = false
    @Published var notice = ""
    @Published var showingExportReport = false
    private var task: Task<Void, Never>?
    private let cache = FileManager.default.temporaryDirectory.appendingPathComponent("Slimmer-" + UUID().uuidString)
    private var known: Set<URL> = []

    deinit { try? FileManager.default.removeItem(at: cache) }

    var ready: [Row] { rows.filter { $0.output != nil } }
    var failures: Int { rows.filter { if case .failed = $0.stage { return true }; return false }.count }
    var saved: Int { ready.reduce(0) { $0 + ($1.output.map { $0.originalSize - $0.resultSize } ?? 0) } }
    var targets: [Row] { selection.isEmpty ? ready : ready.filter { selection.contains($0.id) } }
    var busy: Bool { activity != nil || exporting }
    var canRetry: Bool { failures > 0 || rows.contains { $0.stage == .cancelled } }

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
        guard !busy, !urls.isEmpty else { return }
        notice = ""
        progress = ""
        activity = "正在扫描文件"
        task = Task {
            defer { activity = nil; task = nil }
            do {
                let inputs = try await inBackground { try Compression.discover(urls) }
                try Task.checkCancellation()
                let start = rows.count
                for input in inputs {
                    let key = input.issue == nil ? input.url.resolvingSymlinksInPath() : input.url.standardizedFileURL
                    if known.insert(key).inserted {
                        rows.append(Row(input: input))
                    }
                }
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

    func restart(onlyFailed: Bool) {
        guard !busy else { return }
        let indices = rows.indices.filter {
            guard onlyFailed else { return true }
            if case .failed = rows[$0].stage { return true }
            return rows[$0].stage == .cancelled
        }
        guard !indices.isEmpty else { return }
        notice = ""
        progress = ""
        activity = "正在压缩"
        task = Task {
            defer { activity = nil; task = nil }
            await process(Array(indices))
        }
    }

    private func process(_ indices: [Int]) async {
        activity = "正在压缩"
        let preset = self.preset
        let cache = self.cache
        progress = "0/\(indices.count)"
        for (position, index) in indices.enumerated() {
            if Task.isCancelled {
                if rows[index].output == nil { rows[index].stage = .cancelled }
                continue
            }
            defer { progress = "\(position + 1)/\(indices.count)" }
            let previous = rows[index]
            rows[index].stage = .running
            do {
                let result = try await inBackground {
                    try autoreleasepool {
                        let output = try Compression.process(previous.input, preset: preset, cache: cache)
                        return (output, Compression.preview(output.file, maxPixels: 96))
                    }
                }
                if let old = previous.output { try? FileManager.default.removeItem(at: old.original.deletingLastPathComponent()) }
                rows[index].output = result.0
                rows[index].thumbnail = result.1
                rows[index].stage = result.0.compressed == nil ? .unchanged : .ready
                rows[index].exportIssue = nil
            } catch is CancellationError {
                rows[index].stage = previous.output == nil ? .cancelled : previous.stage
            } catch {
                rows[index].stage = .failed(error.localizedDescription)
            }
        }
        if Task.isCancelled { notice = "已取消，已完成的结果仍可导出" }
    }

    func cancel() { task?.cancel() }

    func clear() {
        guard !busy else { return }
        rows.removeAll()
        selection.removeAll()
        known.removeAll()
        notice = ""
        try? FileManager.default.removeItem(at: cache)
    }

    func export() {
        guard !busy, !targets.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "导出到此处"
        panel.directoryURL = UserDefaults.standard.url(forKey: "exportDirectory")
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        UserDefaults.standard.set(directory, forKey: "exportDirectory")
        let work = targets
        exporting = true
        notice = ""
        Task {
            var succeeded = 0
            var errors: [String] = []
            for row in work {
                guard let output = row.output, let index = rows.firstIndex(where: { $0.id == row.id }) else { continue }
                do {
                    try await inBackground { try Compression.export(row.input, output: output, to: directory) }
                    rows[index].exportIssue = nil
                    succeeded += 1
                } catch {
                    rows[index].exportIssue = error.localizedDescription
                    errors.append("\(row.input.url.lastPathComponent)  \(error.localizedDescription)")
                }
            }
            notice = "已导出 \(succeeded) 张" + (errors.isEmpty ? "" : "，\(errors.count) 张导出失败")
            showingExportReport = !errors.isEmpty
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
        .defaultSize(width: 980, height: 620)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("添加文件…", action: workspace.chooseFiles)
                    .keyboardShortcut("o")
                    .disabled(workspace.busy)
                Button("导出…", action: workspace.export)
                    .keyboardShortcut("e")
                    .disabled(workspace.busy || workspace.targets.isEmpty)
            }
        }
    }
}

struct WorkspaceView: View {
    @ObservedObject var workspace: Workspace
    @State private var emptyPointer: CGPoint?
    @State private var bloubCenter: CGPoint?
    private let emptySpace = "Slimmer.empty"
    @State private var dropTarget = false
    @State private var compared: Row?
    private let accent = Color(red: 0.17, green: 0.34, blue: 0.78)

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if workspace.rows.isEmpty { emptyState } else { results }
            Divider()
            footer
        }
        .tint(accent)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay {
            if dropTarget {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(accent, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                    .padding(7).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !workspace.busy else { return false }
            let files = urls.filter(\.isFileURL)
            workspace.add(files)
            return !files.isEmpty
        } isTargeted: { dropTarget = $0 && !workspace.busy }
        .sheet(item: $compared) { row in ComparisonView(row: row) }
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
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Button(action: workspace.chooseFiles) { Label("添加文件", systemImage: "plus") }
                .disabled(workspace.busy)
            Spacer()
            Picker("压缩模式", selection: $workspace.preset) {
                ForEach(Preset.allCases) { Text($0.rawValue).tag($0) }
            }
            .fixedSize().disabled(workspace.busy)
            .onChange(of: workspace.preset) { _, _ in workspace.restart(onlyFailed: false) }
            if workspace.activity != nil {
                Button("取消", action: workspace.cancel)
            } else {
                Button("清空", action: workspace.clear).disabled(workspace.busy || workspace.rows.isEmpty)
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 14)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            BloubPlaceholder(color: accent, isDropTarget: dropTarget, gaze: bloubGaze)
                .onGeometryChange(for: CGPoint.self) { geometry in
                    let frame = geometry.frame(in: .named(emptySpace))
                    return CGPoint(x: frame.midX, y: frame.midY)
                } action: { center in
                    bloubCenter = center
                }
            Text("拖入图片或文件夹").font(.system(size: 29, weight: .semibold))
            Text("JPEG、PNG、静态 WebP、GIF").foregroundStyle(.secondary)
            Button("选择文件…", action: workspace.chooseFiles)
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(workspace.busy)
                .padding(.top, 7)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .coordinateSpace(name: emptySpace)
        .onContinuousHover(coordinateSpace: .named(emptySpace)) { phase in
            switch phase {
            case .active(let location): emptyPointer = location
            case .ended: emptyPointer = nil
            }
        }
        .onDisappear { emptyPointer = nil }

    }

    private var bloubGaze: CGSize {
        guard let pointer = emptyPointer, let center = bloubCenter else { return .zero }
        let x = pointer.x - center.x
        let y = pointer.y - center.y
        let distance = max(95, hypot(x, y))
        return CGSize(width: x / distance, height: y / distance)
    }

    private var results: some View {
        Table(workspace.rows, selection: $workspace.selection) {
            TableColumn("文件") { row in
                HStack(spacing: 9) {
                    Button { compared = row } label: {
                        Group {
                            if let thumbnail = row.thumbnail {
                                Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
                            } else {
                                Image(systemName: "photo").foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 34, height: 27)
                    }
                    .buttonStyle(.plain).disabled(row.output == nil || workspace.busy)
                    .accessibilityLabel("对比 \(row.input.url.lastPathComponent)")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.input.url.lastPathComponent).lineLimit(1)
                        if !row.input.folders.isEmpty {
                            Text(row.input.folders.joined(separator: "/"))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .padding(.vertical, 3).help(row.input.url.path)
            }
            .width(min: 200, ideal: 320)
            TableColumn("原始大小") { row in size(row.output?.originalSize) }.width(86)
            TableColumn("结果大小") { row in size(row.output?.resultSize) }.width(86)
            TableColumn("节省") { row in
                if let output = row.output {
                    Text((1 - Double(output.resultSize) / Double(output.originalSize)).formatted(.percent.precision(.fractionLength(0...1))))
                        .monospacedDigit()
                } else { Text("—").foregroundStyle(.secondary) }
            }.width(55)
            TableColumn("状态") { row in
                if case let .failed(message) = row.stage {
                    Label(message, systemImage: "exclamationmark.circle")
                        .lineLimit(1).foregroundStyle(.orange).help(message)
                } else if let issue = row.exportIssue {
                    Label("导出失败", systemImage: "exclamationmark.circle").foregroundStyle(.orange).help(issue)
                } else {
                    let label = row.stage == .ready
                        ? (row.output?.pngMethod?.label ?? row.stage.label)
                        : row.stage.label
                    Text(label).foregroundStyle(row.stage == .ready ? accent : .secondary)
                        .help(row.stage == .unchanged ? "当前模式未生成更小的文件，导出时使用原图。" : label)
                }
            }.width(min: 135, ideal: 170)
        }
    }

    private func size(_ bytes: Int?) -> some View {
        Text(bytes.map(fileSize) ?? "—").monospacedDigit()
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if workspace.busy { ProgressView().controlSize(.small) }
            VStack(alignment: .leading, spacing: 3) {
                if workspace.exporting {
                    Text("正在导出")
                } else if let activity = workspace.activity {
                    Text("\(activity)  \(workspace.progress)").monospacedDigit()
                } else if !workspace.notice.isEmpty {
                    Text(workspace.notice)
                } else if workspace.rows.isEmpty {
                    Text("本地处理，保留原图")
                }
                if !workspace.rows.isEmpty {
                    Text("\(workspace.ready.count) / \(workspace.rows.count) 张可导出   ·   节省 \(fileSize(workspace.saved))   ·   \(workspace.failures) 项异常")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .font(.callout)
            Spacer()
            if workspace.preset != .compact && workspace.rows.contains(where: {
                $0.stage == .unchanged && ["jpg", "jpeg"].contains($0.input.url.pathExtension.lowercased())
            }) {
                Button("试用更小体积") { workspace.preset = .compact }
                    .disabled(workspace.busy)
                    .help("切换压缩模式并重新处理全部图片")
            }
            if workspace.canRetry {
                Button("重试", action: { workspace.restart(onlyFailed: true) }).disabled(workspace.busy)
            }
            if workspace.selection.count == 1 {
                Button("对比") { compared = workspace.targets.first }.disabled(workspace.targets.isEmpty || workspace.busy)
            }
            Button(workspace.selection.isEmpty ? "导出全部" : "导出所选", action: workspace.export)
                .buttonStyle(.borderedProminent)
                .disabled(workspace.busy || workspace.targets.isEmpty)
        }
        .padding(.horizontal, 24).padding(.vertical, 13)
    }
}

