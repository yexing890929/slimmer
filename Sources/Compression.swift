import AppKit
import CryptoKit
import Darwin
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

    var webPAndAVIFQualities: [Double] {
        switch self {
        case .quality: [quality, 0.88]
        case .balanced: [quality, 0.76, 0.70]
        case .compact: [quality, 0.59, 0.50, 0.42]
        }
    }

    var heicSettings: (qualities: [Double], savingPercent: Int, savingBytes: Int, imagePSNR: Double, tilePSNR: Double) {
        switch self {
        case .quality: ([quality, 0.90, 0.87, 0.82, 0.74, 0.70], 2, 4_096, 46, 40)
        case .balanced: ([quality, 0.78, 0.74, 0.70], 3, 4_096, 43.5, 38)
        case .compact: ([quality, 0.62, 0.55, 0.48, 0.42], 1, 1, 42, 36)
        }
    }
}

enum ImageFormat: String, Sendable {
    case jpeg = "JPEG", png = "PNG", webp = "WebP", avif = "AVIF", gif = "GIF", heic = "HEIC"

    static let conversionTargets: [Self] = [.jpeg, .png, .webp, .avif]
    private static let writableTypes = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])

    var identifier: String {
        switch self {
        case .jpeg: UTType.jpeg.identifier
        case .png: UTType.png.identifier
        case .webp: UTType.webP.identifier
        case .avif: "public.avif"
        case .gif: UTType.gif.identifier
        case .heic: UTType.heic.identifier
        }
    }

    var fileExtension: String { self == .jpeg ? "jpg" : rawValue.lowercased() }
    var canEncode: Bool { self == .webp || Self.writableTypes.contains(identifier) }

    init?(identifier: String) {
        guard let format = (Self.conversionTargets + [.gif, .heic]).first(where: { $0.identifier == identifier })
        else { return nil }
        self = format
    }

    init?(fileExtension: String) {
        let ext = fileExtension.lowercased()
        self.init(rawValue: ext == "webp" ? "WebP" : (["jpg", "jpe"].contains(ext) ? "JPEG" : ext.uppercased()))
    }
}

struct FileIssue: LocalizedError {
    static let unreadableImage = FileIssue("无法读取图片，文件可能已损坏")
    static let invalidImageDimensions = FileIssue("图片不完整，或超过 4000 万像素")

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
    var convertedFrom: ImageFormat? = nil
    var convertedTo: ImageFormat? = nil
    var conversionPreset: Preset? = nil
    var sourceFormat: ImageFormat? = nil
    var file: URL { compressed ?? original }

    func replacementURL(for input: Input) -> URL {
        guard let convertedTo,
              input.url.pathExtension.caseInsensitiveCompare(convertedTo.fileExtension) != .orderedSame else {
            return input.url
        }
        return input.url.deletingPathExtension().appendingPathExtension(convertedTo.fileExtension)
    }
}

enum Compression {
    private static let unsupportedImageFormat = FileIssue(
        "仅支持 JPEG、PNG、静态 WebP、GIF 和静态 HEIC", unsupportedFormat: true
    )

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
                        knownResults: Set<Data> = [], convertingTo target: ImageFormat? = nil,
                        originalSource: URL? = nil) throws -> Output {
        try Task.checkCancellation()
        if let issue = input.issue { throw FileIssue(issue) }
        let bytes: Data
        if let originalSource {
            bytes = try regularFileBytes(at: originalSource)
        } else {
            let values = try input.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw FileIssue("源文件已不可用")
            }
            bytes = try Data(contentsOf: (target == nil ? previous?.file : previous?.original) ?? input.url)
        }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String? else {
            let expectedImage = ImageFormat(fileExtension: input.url.pathExtension)
            throw expectedImage != nil && (expectedImage != .avif || target != nil)
                ? FileIssue.unreadableImage : unsupportedImageFormat
        }
        guard let sourceFormat = ImageFormat(identifier: identifier), sourceFormat != .avif || target != nil else {
            if target != nil {
                throw FileIssue("仅支持 JPEG、PNG、静态 WebP、AVIF、GIF 和 HEIC 图片转换", unsupportedFormat: true)
            }
            throw unsupportedImageFormat
        }
        let isGIF = identifier == UTType.gif.identifier
        let isHEIC = identifier == UTType.heic.identifier
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0 else { throw FileIssue.unreadableImage }
        if isHEIC && target == nil {
            guard frameCount == 1 else {
                throw FileIssue("HEIC 仅支持单张静态图片", unsupportedFormat: true)
            }
        }
        let animatedWebP = identifier == UTType.webP.identifier && bytes.count >= 30 &&
            bytes[12..<16].elementsEqual("VP8X".utf8) && (bytes[20] & 0x02) != 0
        if target != nil, animatedWebP || frameCount > 1 {
            throw FileIssue("暂不支持动图转换", unsupportedFormat: true)
        }
        guard !animatedWebP, isGIF || frameCount == 1 else {
            throw FileIssue("动图压缩目前仅支持 GIF", unsupportedFormat: true)
        }
        guard CGImageSourceGetStatus(source) == .statusComplete else { throw FileIssue.unreadableImage }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 40_000_000 / height else {
            throw FileIssue.invalidImageDimensions
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw FileIssue.unreadableImage
        }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let converted = target.map { $0 != sourceFormat } ?? false
        let alreadyCompressed = !converted && previous == nil && !knownResults.isEmpty &&
            knownResults.contains(Data(SHA256.hash(data: bytes)))
        let encoded: Data
        var pngMethod: PNGMethod?
        if alreadyCompressed {
            encoded = bytes
        } else if let target, converted || target == .avif {
            (encoded, pngMethod) = try convert(source, image: image, orientation: orientation,
                                               target: target, preset: preset, originalSize: bytes.count, tools: tools)
        } else if isGIF {
            encoded = try gif(bytes, encoder: tools.url(forAuxiliaryExecutable: "gifsicle"), preset: preset)
        } else if identifier == UTType.webP.identifier {
            // Keep the original bytes when re-encoding would discard display orientation.
            encoded = orientation == 1 ? try webP(image, originalSize: bytes.count, preset: preset) : bytes
        } else if identifier == UTType.jpeg.identifier {
            encoded = try jpeg(image, original: bytes, orientation: orientation, preset: preset)
        } else if isHEIC {
            encoded = try heic(source, original: bytes, properties: properties, preset: preset)
        } else {
            let result = try PNGCompression.optimize(bytes, image: image, properties: properties, preset: preset, tools: tools)
            encoded = result.bytes
            pngMethod = result.method
        }
        try Task.checkCancellation()
        let writesResult = converted || encoded.count < bytes.count
        if let previous, !writesResult || (target != nil && previous.compressed != nil
            && encoded.count >= previous.resultSize && (!converted || previous.conversionPreset == preset)) {
            return previous
        }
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
            if writesResult { try encoded.write(to: compressed) }
            return Output(original: original, compressed: writesResult ? compressed : nil,
                          originalSize: previous?.originalSize ?? bytes.count,
                          resultSize: writesResult ? encoded.count : bytes.count,
                          pngMethod: pngMethod, alreadyCompressed: alreadyCompressed,
                          convertedFrom: converted ? sourceFormat : nil, convertedTo: converted ? target : nil,
                          conversionPreset: converted ? preset : nil, sourceFormat: sourceFormat)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private static func convert(_ source: CGImageSource, image: CGImage, orientation: Int,
                                target: ImageFormat, preset: Preset, originalSize: Int,
                                tools: Bundle) throws -> (Data, PNGMethod?) {
        let oriented: CGImage
        if orientation == 1 {
            oriented = image
        } else {
            guard let transformed = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(image.width, image.height)
            ] as CFDictionary) else { throw FileIssue("无法读取图片方向") }
            oriented = transformed
        }

        let encoded: Data
        if target == .webp {
            encoded = try webP(oriented, originalSize: originalSize, preset: preset, converting: true)
        } else if target == .jpeg {
            guard let result = try encodeJPEG(oriented, orientation: 1, preset: preset,
                                              targetSize: originalSize - 1, flattenOnWhite: true) else {
                throw FileIssue("无法编码为 JPEG")
            }
            encoded = result
        } else if target == .avif {
            encoded = try encodeAVIF(oriented, preset: preset, originalSize: originalSize)
        } else {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, target.identifier as CFString, 1, nil)
            else { throw FileIssue("当前系统不支持 \(target.rawValue) 编码") }
            CGImageDestinationAddImage(destination, oriented, nil)
            guard CGImageDestinationFinalize(destination) else { throw FileIssue("无法编码为 \(target.rawValue)") }
            encoded = data as Data
        }

        try Task.checkCancellation()
        guard let output = CGImageSourceCreateWithData(encoded as CFData, nil),
              (CGImageSourceGetType(output) as String?) == target.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(output, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == oriented.width,
              properties[kCGImagePropertyPixelHeight] as? Int == oriented.height else {
            throw FileIssue("无法验证转换后的 \(target.rawValue) 图片")
        }
        if target == .png {
            let result = try PNGCompression.optimize(encoded, image: oriented, properties: properties, preset: preset,
                                                     tools: tools, conversionSourceSize: originalSize)
            return (result.bytes, result.method)
        }
        return (encoded, nil)
    }

    private static func encodeAVIF(_ image: CGImage, preset: Preset, originalSize: Int) throws -> Data {
        var best: Data?
        for quality in preset.webPAndAVIFQualities {
            try Task.checkCancellation()
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, ImageFormat.avif.identifier as CFString,
                                                                     1, nil) else {
                throw FileIssue("当前系统不支持 AVIF 编码")
            }
            let options = [kCGImageDestinationLossyCompressionQuality: quality]
            CGImageDestinationAddImage(destination, image, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { continue }
            if data.length < (best?.count ?? Int.max) { best = data as Data }
            if data.length < originalSize { break }
        }
        guard let best else { throw FileIssue("无法编码为 AVIF") }
        return best
    }

    private static func heic(_ source: CGImageSource, original: Data, properties: [CFString: Any],
                             preset: Preset) throws -> Data {
        // Re-encoding the primary image alone can lose portrait and depth data.
        let portraitTypes = [
            kCGImageAuxiliaryDataTypeDepth, kCGImageAuxiliaryDataTypeDisparity,
            kCGImageAuxiliaryDataTypePortraitEffectsMatte,
            kCGImageAuxiliaryDataTypeSemanticSegmentationSkinMatte,
            kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte,
            kCGImageAuxiliaryDataTypeSemanticSegmentationTeethMatte,
            kCGImageAuxiliaryDataTypeSemanticSegmentationGlassesMatte,
            kCGImageAuxiliaryDataTypeSemanticSegmentationSkyMatte
        ]
        guard !portraitTypes.contains(where: { CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, $0) != nil }) else {
            return original
        }
        var gainMapTypes = [kCGImageAuxiliaryDataTypeHDRGainMap]
        if #available(macOS 15, *) { gainMapTypes.append(kCGImageAuxiliaryDataTypeISOGainMap) }
        let gainMaps = gainMapTypes.filter { CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, $0) != nil }

        let keys = [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight, kCGImagePropertyDepth,
                    kCGImagePropertyOrientation, kCGImagePropertyHasAlpha]
        let settings = preset.heicSettings
        let minimumSaving = max(settings.savingBytes, original.count * settings.savingPercent / 100)
        let maximumSize = original.count - minimumSaving
        guard maximumSize > 0 else { return original }
        var reference: CGContext?
        var smallest: Data?
        for quality in settings.qualities {
            try Task.checkCancellation()
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil) else {
                throw FileIssue("HEIC 编码器不可用")
            }
            CGImageDestinationAddImageFromSource(destination, source, 0, [
                kCGImageDestinationLossyCompressionQuality: quality,
                kCGImageDestinationPreserveGainMap: true
            ] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw FileIssue("HEIC 压缩失败") }
            try Task.checkCancellation()
            guard data.length <= maximumSize, data.length < (smallest?.count ?? original.count) else { continue }
            let result = data as Data
            guard let output = CGImageSourceCreateWithData(result as CFData, nil),
                  CGImageSourceGetType(output) as String? == UTType.heic.identifier,
                  CGImageSourceGetCount(output) == 1, CGImageSourceGetStatus(output) == .statusComplete,
                  let outputProperties = CGImageSourceCopyPropertiesAtIndex(output, 0, nil) as? [CFString: Any] else {
                throw FileIssue("无法读取压缩后的 HEIC")
            }
            guard keys.allSatisfy({ key in
                let defaultValue = key == kCGImagePropertyOrientation ? 1 : 0
                return ((properties[key] as? NSNumber)?.intValue ?? defaultValue)
                    == ((outputProperties[key] as? NSNumber)?.intValue ?? defaultValue)
            }), gainMaps.allSatisfy({ CGImageSourceCopyAuxiliaryDataInfoAtIndex(output, 0, $0) != nil }) else {
                continue
            }
            if reference == nil {
                guard let preview = heicQualityPreview(source) else { return original }
                reference = try rgbaContext(preview)
            }
            guard let reference, let preview = heicQualityPreview(output),
                  try preservesHEICQuality(reference, candidate: rgbaContext(preview),
                                           imagePSNR: settings.imagePSNR, tilePSNR: settings.tilePSNR) else {
                continue
            }
            smallest = result
        }
        return smallest ?? original
    }

    private static func heicQualityPreview(_ source: CGImageSource) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 2_048
        ] as CFDictionary)
    }

    private static func preservesHEICQuality(_ reference: CGContext, candidate: CGContext,
                                             imagePSNR: Double, tilePSNR: Double) throws -> Bool {
        let width = reference.width
        let height = reference.height
        guard candidate.width == width, candidate.height == height else { return false }
        let before = reference.data!.assumingMemoryBound(to: UInt8.self)
        let after = candidate.data!.assumingMemoryBound(to: UInt8.self)
        defer { withExtendedLifetime((reference, candidate)) {} }

        // Check small regions as well as the whole image so local changes cannot be averaged away.
        let tileSize = 64
        let maximumTileError = 255.0 * 255 / pow(10, tilePSNR / 10)
        let maximumImageError = 255.0 * 255 / pow(10, imagePSNR / 10)
        var totalError = 0
        for y in stride(from: 0, to: height, by: tileSize) {
            try Task.checkCancellation()
            let endY = min(y + tileSize, height)
            for x in stride(from: 0, to: width, by: tileSize) {
                let endX = min(x + tileSize, width)
                var tileError = 0
                for row in y..<endY {
                    for offset in (row * width + x) * 4..<(row * width + endX) * 4 {
                        let difference = Int(before[offset]) - Int(after[offset])
                        tileError += difference * difference
                    }
                }
                let colorSamples = (endX - x) * (endY - y) * 3
                // Penalize alpha differences without diluting RGB error for opaque images.
                guard Double(tileError) <= maximumTileError * Double(colorSamples) else { return false }
                totalError += tileError
            }
        }
        return Double(totalError) <= maximumImageError * Double(width * height * 3)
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

        return try encodeJPEG(image, orientation: orientation, preset: preset, targetSize: target,
                              startingWith: best) ?? best
    }

    private static func encodeJPEG(_ image: CGImage, orientation: Int, preset: Preset, targetSize: Int,
                                   startingWith initial: Data? = nil, flattenOnWhite: Bool = false) throws -> Data? {
        let context = try rgbaContext(image, flattenOnWhite: flattenOnWhite)
        defer { withExtendedLifetime(context) {} }
        let rgba = context.data!.assumingMemoryBound(to: UInt8.self)
        var best = initial
        for quality in preset.jpegQualities {
            try Task.checkCancellation()
            var result: UnsafeMutablePointer<UInt8>?
            let count = SlimmerEncodeJPEG(rgba, Int32(image.width), Int32(image.height), Int32(quality),
                                          Int32(clamping: orientation), &result)
            if count > 0, let result {
                if count < (best?.count ?? Int.max) { best = Data(bytes: result, count: count) }
                free(result)
                if let best, best.count <= targetSize { break }
            }
        }
        return best
    }

    private static func rgbaContext(_ image: CGImage, flattenOnWhite: Bool = false) throws -> CGContext {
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
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        if flattenOnWhite {
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(bounds)
        } else {
            context.setBlendMode(.copy)
        }
        context.draw(image, in: bounds)
        return context
    }

    private static func webP(_ image: CGImage, originalSize: Int, preset: Preset,
                             converting: Bool = false) throws -> Data {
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
        var best: Data?
        if preset == .quality, width * height <= 4_000_000 {
            var result: UnsafeMutablePointer<UInt8>?
            let count = WebPEncodeLosslessRGBA(rgba, w, h, stride, &result)
            if let result {
                defer { WebPFree(result) }
                let minSaving = converting ? 1 : max(1, originalSize / 20)
                if count > 0, count <= originalSize - minSaving {
                    return Data(bytes: result, count: count)
                }
                if count > 0, converting { best = Data(bytes: result, count: count) }
            }
        }

        for quality in preset.webPAndAVIFQualities {
            try Task.checkCancellation()
            var result: UnsafeMutablePointer<UInt8>?
            let count = WebPEncodeRGBA(rgba, w, h, stride, Float(quality * 100), &result)
            guard count > 0, let result else { break }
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
        let ext = output.convertedTo?.fileExtension ?? input.url.pathExtension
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
        return try replaceSource(at: previous?.replacementURL(for: input) ?? input.url,
                                 expected: previous?.file ?? output.original, with: compressed,
                                 at: output.replacementURL(for: input))
    }

    static func restore(_ input: Input, from output: Output) throws {
        try replaceSource(at: output.replacementURL(for: input), expected: output.file,
                          with: output.original, at: input.url)
    }

    @discardableResult
    private static func replaceSource(at source: URL, expected: URL, with replacement: URL,
                                      at destination: URL) throws -> Bool {
        let fm = FileManager.default
        let result = try Data(contentsOf: replacement)
        let current = try regularFileBytes(at: source)
        if source == destination && current == result { return false }
        guard current == (try Data(contentsOf: expected)) else {
            throw FileIssue("源文件自压缩后已修改，请重新导入")
        }
        guard fm.isWritableFile(atPath: source.path) else { throw FileIssue("源文件不可写") }
        if source == destination {
            try result.write(to: source, options: .atomic)
            return true
        }

        let directory = source.deletingLastPathComponent()
        let staged = directory.appendingPathComponent(".slimmer-" + UUID().uuidString)
        try result.write(to: staged, options: [.withoutOverwriting])
        defer { try? fm.removeItem(at: staged) }
        if let permissions = try fm.attributesOfItem(atPath: source.path)[.posixPermissions] {
            try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: staged.path)
        }
        let stagedIdentifier = try staged.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        // Publish the new name exclusively before removing the old one. An interruption can leave
        // both files on disk, but it cannot leave neither file or overwrite an unrelated destination.
        guard renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            if code == EEXIST { throw FileIssue("已存在同名文件：\(destination.lastPathComponent)") }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: destination.path])
        }
        do {
            guard try regularFileBytes(at: source) == current else {
                throw FileIssue("文件已被修改，请重新导入")
            }
            guard try regularFileBytes(at: destination) == result else {
                throw FileIssue("写入的文件已被修改")
            }
            try fm.removeItem(at: source)
        } catch {
            let values = try? destination.resourceValues(forKeys: [.fileResourceIdentifierKey, .isSymbolicLinkKey])
            if let stagedIdentifier, let publishedIdentifier = values?.fileResourceIdentifier,
               values?.isSymbolicLink != true, stagedIdentifier.isEqual(publishedIdentifier),
               (try? regularFileBytes(at: destination)) == result {
                try? fm.removeItem(at: destination)
            }
            throw error
        }
        return true
    }

    private static func regularFileBytes(at url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw FileIssue("源文件已不可用")
        }
        return try Data(contentsOf: url)
    }
}
