import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

enum Preset: String, CaseIterable, Identifiable, Sendable {
    case balanced = "均衡"
    case quality = "高画质"
    case compact = "更小体积"

    var id: Self { self }
    var quality: Double {
        switch self {
        case .balanced: 0.82
        case .quality: 0.93
        case .compact: 0.68
        }
    }

    var jpegQualities: [Int] {
        switch self {
        case .quality: [92, 87, 82]
        case .balanced: [78, 72, 66, 60, 54, 48, 42]
        case .compact: [62, 55, 48, 42, 36, 30, 25]
        }
    }

}

struct FileIssue: LocalizedError {
    static let unreadableImage = FileIssue("无法读取图片，文件可能已损坏")

    let message: String
    let unsupportedFormat: Bool
    init(_ message: String, unsupportedFormat: Bool = false) {
        self.message = message
        self.unsupportedFormat = unsupportedFormat
    }
    var errorDescription: String? { message }
}

struct Input: Identifiable, Sendable {
    let url: URL
    let folders: [String]
    var issue: String? = nil
    var id: URL { url }
}

struct Output: Sendable {
    let original: URL
    let compressed: URL?
    let originalSize: Int
    let resultSize: Int
    let pngMethod: PNGMethod?
    var alreadyCompressed = false
    var file: URL { compressed ?? original }
}

enum Compression {
    static func discover(_ urls: [URL]) throws -> [Input] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var inputs: [Input] = []
        for url in urls {
            try Task.checkCancellation()
            do {
                let values = try url.resourceValues(forKeys: keys)
                if values.isSymbolicLink == true {
                    inputs.append(Input(url: url, folders: [], issue: "已跳过符号链接"))
                } else if values.isDirectory == true {
                    let root = url.resolvingSymlinksInPath()
                    if let files = FileManager.default.enumerator(
                        at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles],
                        errorHandler: { file, error in
                            inputs.append(Input(url: file, folders: [], issue: error.localizedDescription))
                            return true
                        }
                    ) {
                        for case let file as URL in files {
                            try Task.checkCancellation()
                            do {
                                let values = try file.resourceValues(forKeys: keys)
                                let folders = [url.lastPathComponent] + file.pathComponents.suffix(files.level).dropLast()
                                if values.isSymbolicLink == true {
                                    inputs.append(Input(url: file, folders: folders, issue: "已跳过符号链接"))
                                } else if values.isRegularFile == true {
                                    inputs.append(Input(url: file, folders: folders))
                                }
                            } catch {
                                inputs.append(Input(url: file, folders: [], issue: error.localizedDescription))
                            }
                        }
                    } else {
                        inputs.append(Input(url: url, folders: [], issue: "无法读取文件夹"))
                    }
                } else if values.isRegularFile == true {
                    inputs.append(Input(url: url, folders: []))
                } else {
                    inputs.append(Input(url: url, folders: [], issue: "无法读取此文件"))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                inputs.append(Input(url: url, folders: [], issue: error.localizedDescription))
            }
        }
        return inputs
    }

    static func process(_ input: Input, preset: Preset, cache: URL,
                        tools: Bundle = .main, previous: Output? = nil,
                        knownResults: Set<Data> = []) throws -> Output {
        try Task.checkCancellation()
        if let issue = input.issue { throw FileIssue(issue) }
        let values = try input.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw FileIssue("源文件已不可用")
        }
        let bytes = try Data(contentsOf: previous?.file ?? input.url)
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String? else {
            let expectedImage = ["jpg", "jpeg", "jpe", "png", "webp", "gif"].contains(input.url.pathExtension.lowercased())
            throw expectedImage ? FileIssue.unreadableImage
                : FileIssue("仅支持 JPEG、PNG、静态 WebP 和 GIF", unsupportedFormat: true)
        }
        guard [UTType.jpeg.identifier, UTType.png.identifier, UTType.webP.identifier, UTType.gif.identifier].contains(identifier) else {
            throw FileIssue("仅支持 JPEG、PNG、静态 WebP 和 GIF", unsupportedFormat: true)
        }
        let isGIF = identifier == UTType.gif.identifier
        let animatedWebP = identifier == UTType.webP.identifier && bytes.count >= 30 &&
            bytes[12..<16].elementsEqual("VP8X".utf8) && (bytes[20] & 0x02) != 0
        guard !animatedWebP, isGIF || CGImageSourceGetCount(source) == 1 else {
            throw FileIssue("动图压缩目前仅支持 GIF", unsupportedFormat: true)
        }
        guard CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 40_000_000 / height,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw FileIssue("图片不完整，或超过 4000 万像素")
        }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let alreadyCompressed = previous == nil && !knownResults.isEmpty &&
            knownResults.contains(Data(SHA256.hash(data: bytes)))
        let encoded: Data
        var pngMethod: PNGMethod?
        if alreadyCompressed {
            encoded = bytes
        } else if isGIF {
            encoded = try gif(bytes, encoder: tools.url(forAuxiliaryExecutable: "gifsicle"), preset: preset)
        } else if identifier == UTType.webP.identifier {
            // Keep the original bytes when re-encoding would discard display orientation.
            encoded = orientation == 1 ? try webP(image, originalSize: bytes.count, preset: preset) : bytes
        } else if identifier == UTType.jpeg.identifier {
            encoded = try jpeg(image, original: bytes, orientation: orientation, preset: preset)
        } else {
            let result = try PNGCompression.optimize(bytes, image: image, properties: properties, preset: preset, tools: tools)
            encoded = result.bytes
            pngMethod = result.method
        }
        try Task.checkCancellation()
        let smaller = encoded.count < bytes.count
        if let previous, !smaller { return previous }
        let folder = cache.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let original = folder.appendingPathComponent("original")
            if let previous {
                try FileManager.default.copyItem(at: previous.original, to: original)
            } else {
                try bytes.write(to: original)
            }
            let compressed = folder.appendingPathComponent("compressed")
            if smaller { try encoded.write(to: compressed) }
            return Output(original: original, compressed: smaller ? compressed : nil,
                          originalSize: previous?.originalSize ?? bytes.count,
                          resultSize: smaller ? encoded.count : bytes.count,
                          pngMethod: pngMethod, alreadyCompressed: alreadyCompressed)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private static func gif(_ bytes: Data, encoder: URL?, preset: Preset) throws -> Data {
        guard let encoder else { throw FileIssue("应用内的 GIF 编码器不可用") }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("SlimmerGIF-" + UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }
        let source = directory.appendingPathComponent("input.gif")
        let destination = directory.appendingPathComponent("output.gif")
        try bytes.write(to: source)

        let level: String
        switch preset {
        case .quality: level = "-O1"
        case .balanced: level = "-O2"
        case .compact: level = "-O3"
        }
        let process = Process()
        process.executableURL = encoder
        process.arguments = [level, "-Okeep-empty", "--output", destination.path, source.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try process.run()
        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else { throw FileIssue("GIF 压缩失败，文件可能已损坏") }
        return try Data(contentsOf: destination)
    }

    private static func jpeg(_ image: CGImage, original: Data, orientation: Int, preset: Preset) throws -> Data {
        var result: UnsafeMutablePointer<UInt8>?
        let count = original.withUnsafeBytes { bytes in
            SlimmerOptimizeJPEG(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &result)
        }
        var best = original
        if count > 0, let result {
            if count < original.count { best = Data(bytes: result, count: count) }
            free(result)
        }
        let saving: Int
        switch preset {
        case .quality: saving = 5
        case .balanced: saving = 10
        case .compact: saving = 30
        }
        let target = original.count - max(1, original.count * saving / 100)
        if best.count <= target { return best }

        let context = try rgbaContext(image)
        defer { withExtendedLifetime(context) {} }
        let rgba = context.data!.assumingMemoryBound(to: UInt8.self)
        for quality in preset.jpegQualities {
            try Task.checkCancellation()
            result = nil
            let count = SlimmerEncodeJPEG(rgba, Int32(image.width), Int32(image.height), Int32(quality),
                                          Int32(clamping: orientation), &result)
            if count > 0, let result {
                if count < best.count { best = Data(bytes: result, count: count) }
                free(result)
                if best.count <= target { break }
            }
        }
        return best
    }

    private static func rgbaContext(_ image: CGImage) throws -> CGContext {
        let width = image.width
        let height = image.height
        guard let profile = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: profile,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                          CGBitmapInfo.byteOrder32Big.rawValue),
              context.data != nil else {
            throw FileIssue("无法分配图像内存")
        }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    private static func webP(_ image: CGImage, originalSize: Int, preset: Preset) throws -> Data {
        let width = image.width
        let height = image.height
        guard width <= 16_383, height <= 16_383 else {
            throw FileIssue("WebP 尺寸超过编码限制")
        }
        let context = try rgbaContext(image)
        defer { withExtendedLifetime(context) {} }
        let rgba = context.data!.bindMemory(to: UInt8.self, capacity: width * height * 4)
        // Core Graphics renders premultiplied alpha. libwebp expects straight RGBA.
        for offset in stride(from: 0, to: width * height * 4, by: 4) {
            let alpha = Int(rgba[offset + 3])
            if alpha > 0 && alpha < 255 {
                for channel in 0..<3 {
                    rgba[offset + channel] = UInt8(min(255, (Int(rgba[offset + channel]) * 255 + alpha / 2) / alpha))
                }
            }
        }
        let w = Int32(width)
        let h = Int32(height)
        let stride = w * 4
        if preset == .quality, width * height <= 4_000_000 {
            var result: UnsafeMutablePointer<UInt8>?
            let count = WebPEncodeLosslessRGBA(rgba, w, h, stride, &result)
            if let result {
                defer { WebPFree(result) }
                if count > 0, count <= originalSize - max(1, originalSize / 20) {
                    return Data(bytes: result, count: count)
                }
            }
        }

        let qualities: [Double]
        switch preset {
        case .quality: qualities = [preset.quality, 0.88]
        case .balanced: qualities = [preset.quality, 0.76, 0.70]
        case .compact: qualities = [preset.quality, 0.59, 0.50, 0.42]
        }
        var best: Data?
        for quality in qualities {
            try Task.checkCancellation()
            var result: UnsafeMutablePointer<UInt8>?
            let count = WebPEncodeRGBA(rgba, w, h, stride, Float(quality * 100), &result)
            guard count > 0, let result else { throw FileIssue("WebP 编码失败") }
            if count < (best?.count ?? Int.max) { best = Data(bytes: result, count: count) }
            WebPFree(result)
            if count < originalSize { break }
        }
        guard let best else { throw FileIssue("WebP 编码失败") }
        return best
    }

    static func preview(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ] as CFDictionary)
    }

    @discardableResult
    static func export(_ input: Input, output: Output, to root: URL) throws -> URL {
        let fm = FileManager.default
        var directory = root.resolvingSymlinksInPath()
        for folder in input.folders {
            directory.appendPathComponent(folder, isDirectory: true)
            let values = try? directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            if values?.isSymbolicLink == true { throw FileIssue("目标子目录是符号链接") }
            if values?.isDirectory != true {
                try fm.createDirectory(at: directory, withIntermediateDirectories: false)
            }
        }
        let temp = directory.appendingPathComponent(".slimmer-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        try fm.copyItem(at: output.file, to: temp)
        let base = input.url.deletingPathExtension().lastPathComponent
        let ext = input.url.pathExtension
        var index = 1
        while true {
            let stem = index == 1 ? base : "\(base) (\(index))"
            let candidate = directory.appendingPathComponent(ext.isEmpty ? stem : "\(stem).\(ext)")
            do {
                try fm.moveItem(at: temp, to: candidate)
                return candidate
            } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                error.code == NSFileWriteFileExistsError {
                index += 1
            }
        }
    }

    // Only replace the source whose bytes were used to produce this result.
    static func overwrite(_ input: Input, output: Output, replacing previous: Output? = nil) throws -> Bool {
        guard let compressed = output.compressed else { return false }
        return try replaceSource(input, expected: previous?.file ?? output.original, with: compressed)
    }

    static func restore(_ input: Input, from output: Output) throws {
        try replaceSource(input, expected: output.file, with: output.original)
    }

    @discardableResult
    private static func replaceSource(_ input: Input, expected: URL, with replacement: URL) throws -> Bool {
        let values = try input.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw FileIssue("源文件已不可用")
        }
        let current = try Data(contentsOf: input.url)
        let result = try Data(contentsOf: replacement)
        if current == result { return false }
        guard current == (try Data(contentsOf: expected)) else {
            throw FileIssue("源文件自压缩后已修改，请重新导入")
        }
        guard FileManager.default.isWritableFile(atPath: input.url.path) else {
            throw FileIssue("源文件不可写")
        }
        try result.write(to: input.url, options: .atomic)
        return true
    }
}
