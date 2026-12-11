import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
enum Smoke {
    static func require(_ passed: Bool, _ message: String) throws {
        if !passed { throw FileIssue(message) }
    }

    static func psnr(_ original: CGImage, _ result: CGImage) -> Double {
        func rgba(_ image: CGImage) -> [UInt8] {
            let context = CGContext(data: nil, width: image.width, height: image.height,
                                    bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self),
                                             count: image.width * image.height * 4))
        }
        let lhs = rgba(original)
        let rhs = rgba(result)
        let sum = zip(lhs, rhs).reduce(0.0) { total, pair in
            let difference = Double(pair.0) - Double(pair.1)
            return total + difference * difference
        }
        return sum == 0 ? .infinity : 10 * log10(255 * 255 * Double(lhs.count) / sum)
    }

    static func verifyGIF(original: URL, result: URL) throws {
        let source = CGImageSourceCreateWithURL(original as CFURL, nil)!
        let output = CGImageSourceCreateWithURL(result as CFURL, nil)!
        let count = CGImageSourceGetCount(source)
        try require(count == 2 && CGImageSourceGetCount(output) == count, "GIF frame count")
        func gifProperties(_ properties: CFDictionary?) -> [CFString: Any] {
            (properties as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any] ?? [:]
        }
        let inputLoop = gifProperties(CGImageSourceCopyProperties(source, nil))[kCGImagePropertyGIFLoopCount] as? NSNumber
        let outputLoop = gifProperties(CGImageSourceCopyProperties(output, nil))[kCGImagePropertyGIFLoopCount] as? NSNumber
        try require(inputLoop == 3 && inputLoop == outputLoop, "GIF loop count: \(String(describing: inputLoop)) to \(String(describing: outputLoop))")
        for frame in 0..<count {
            let before = gifProperties(CGImageSourceCopyPropertiesAtIndex(source, frame, nil))
            let after = gifProperties(CGImageSourceCopyPropertiesAtIndex(output, frame, nil))
            let delay = kCGImagePropertyGIFUnclampedDelayTime
            try require(before[delay] as? NSNumber != nil && before[delay] as? NSNumber == after[delay] as? NSNumber, "GIF frame delay")
        }
        let before = Compression.preview(original, maxPixels: 1000)!
        let after = Compression.preview(result, maxPixels: 1000)!
        try require(before.width == after.width && before.height == after.height, "GIF dimensions")
        try require([.first, .last, .premultipliedFirst, .premultipliedLast].contains(after.alphaInfo) &&
                    psnr(before, after) == .infinity, "GIF transparent first frame retained")
    }

    static func main() async throws {
        let tools = Bundle(path: CommandLine.arguments[1])!
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Slimmer-test-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let assets = root.appendingPathComponent("素材")
        let nested = assets.appendingPathComponent("界面/图标")
        let cache = root.appendingPathComponent("cache")
        let export = root.appendingPathComponent("export")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try fm.createDirectory(at: export, withIntermediateDirectories: false)

        let width = 320
        let height = 160
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        var seed: UInt32 = 53
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                pixels[offset] = UInt8((x + y) % 256)
                pixels[offset + 1] = UInt8((7 * x + 3 * y) % 256)
                seed = 1_664_525 &* seed &+ 1_013_904_223
                let noise = Int(seed >> 27)
                pixels[offset + 2] = UInt8((3 * x + 5 * y + noise) % 256)
                pixels[offset + 3] = x < 80 ? 72 : 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        var fixtures: [String: Data] = [:]
        for (ext, type, orientation) in [("jpg", UTType.jpeg, 6), ("png", UTType.png, 1)] {
            let data = NSMutableData()
            let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, image, [
                kCGImageDestinationLossyCompressionQuality: 1.0,
                kCGImagePropertyOrientation: orientation,
                kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: String(repeating: "Fixture details. ", count: 800)]
            ] as CFDictionary)
            try require(CGImageDestinationFinalize(dest), "fixture encoding")
            fixtures[ext] = data as Data
        }
        var encoded: UnsafeMutablePointer<UInt8>?
        let count = WebPEncodeLosslessRGBA(pixels, Int32(width), Int32(height), Int32(width * 4), &encoded)
        try require(count > 0 && encoded != nil, "WebP fixture encoding")
        fixtures["webp"] = Data(bytes: encoded!, count: count)
        WebPFree(encoded!)
        let tinyURL = assets.appendingPathComponent("tiny.png")
        let tinyImage = image.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1))!
        let tinyData = NSMutableData()
        let tinyDestination = CGImageDestinationCreateWithData(tinyData, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(tinyDestination, tinyImage, nil)
        try require(CGImageDestinationFinalize(tinyDestination), "tiny PNG fixture")
        let tiny = tinyData as Data
        try tiny.write(to: tinyURL)
        for i in 0..<99 {
            let ext = ["jpg", "png", "webp"][i % 3]
            let name = i == 0 || i == 3 ? "same" : "sample-\(i)"
            let dir = i % 2 == 0 ? nested : assets
            try fixtures[ext]!.write(to: dir.appendingPathComponent("\(name).\(ext)"))
        }
        let bad = assets.appendingPathComponent("broken.png")
        try Data([1, 2, 3]).write(to: bad)
        let gifData = NSMutableData()
        let gif = CGImageDestinationCreateWithData(gifData, UTType.gif.identifier as CFString, 2, nil)!
        CGImageDestinationSetProperties(gif, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 3]
        ] as CFDictionary)
        for delay in [0.12, 0.27] {
            CGImageDestinationAddImage(gif, image, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: delay]
            ] as CFDictionary)
        }
        try require(CGImageDestinationFinalize(gif), "GIF fixture encoding")
        let animation = assets.appendingPathComponent("motion.gif")
        try (gifData as Data).write(to: animation)

        let inputs = try Compression.discover([assets])
        try require(inputs.count == 102, "nested discovery")
        var completed = 0
        for input in inputs {
            let output: Output
            do {
                output = try Compression.process(input, preset: .balanced, cache: cache, tools: tools)
            } catch where input.url.lastPathComponent == bad.lastPathComponent {
                continue
            } catch {
                throw FileIssue("\(input.url.lastPathComponent): \(error.localizedDescription)")
            }
            try require(input.url.lastPathComponent != bad.lastPathComponent, "unsupported input accepted")
            let before = try Data(contentsOf: input.url)
            let decoded = Compression.preview(output.file, maxPixels: 1000)
            try require(decoded != nil && output.resultSize <= before.count, "valid smaller output")
            if input.url.pathExtension == "webp" {
                try require(output.compressed != nil, "WebP was re-encoded")
            }
            switch input.url.pathExtension {
            case "jpg":
                try require(decoded?.width == height && decoded?.height == width, "JPEG orientation")
            case "gif":
                try require(output.compressed != nil, "animation shrank")
                try verifyGIF(original: input.url, result: output.file)
            case "png", "webp":
                let alpha = decoded?.alphaInfo
                try require(alpha == .first || alpha == .last || alpha == .premultipliedFirst ||
                            alpha == .premultipliedLast, "transparent image alpha")
                if input.url.lastPathComponent != tinyURL.lastPathComponent {
                    try require(decoded?.width == width && decoded?.height == height, "image dimensions: \(input.url.path), \(decoded?.width ?? 0)x\(decoded?.height ?? 0)")
                }
            default: break
            }
            if input.url.lastPathComponent == tinyURL.lastPathComponent {
                let unchanged = try Data(contentsOf: output.file)
                try require(output.compressed == nil && unchanged == tiny, "unchanged original bytes")
            }
            try Compression.export(input, output: output, to: export)
            if input.url.lastPathComponent == "same.jpg", input.folders.count == 3 {
                let second = try Compression.export(input, output: output, to: export)
                let third = try Compression.export(input, output: output, to: export)
                let collision = export.appendingPathComponent("素材/界面/图标/same (3).jpg")
                try require(fm.fileExists(atPath: collision.path), "non-overwriting collision handling")
                try require(second.lastPathComponent == "same (2).jpg" && third.path == collision.path,
                            "export returns the actual collision-resolved destination")
            }
            let after = try Data(contentsOf: input.url)
            try require(before == after, "original changed")
            completed += 1
        }
        try require(completed == 101, "101 images processed and exported")
        let staticGIF = root.appendingPathComponent("still.gif")
        let stillDestination = CGImageDestinationCreateWithURL(staticGIF as CFURL,
                                                               UTType.gif.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(stillDestination, image, nil)
        try require(CGImageDestinationFinalize(stillDestination), "static GIF fixture")
        let still = try Compression.process(Input(url: staticGIF, folders: []), preset: .compact,
                                            cache: cache, tools: tools)
        let stillResult = CGImageSourceCreateWithURL(still.file as CFURL, nil)!
        try require(CGImageSourceGetCount(stillResult) == 1 && still.resultSize <= still.originalSize,
                    "static GIF processing")
        let representative = inputs.first { $0.url.lastPathComponent == "same.jpg" }!
        let output = try Compression.process(representative, preset: .balanced, cache: cache, tools: tools)
        var exportFailed = false
        do {
            try Compression.export(representative, output: output, to: URL(fileURLWithPath: "/dev/null"))
        } catch {
            exportFailed = true
        }
        try require(exportFailed, "invalid destination accepted")

        let replacementURL = root.appendingPathComponent("replace.jpg")
        let original = try Data(contentsOf: output.original)
        let replacement = Input(url: replacementURL, folders: [])
        try original.write(to: replacementURL)
        try require(output.compressed != nil, "overwrite requires a smaller fixture")
        let expected = try Data(contentsOf: output.file)
        let replaced = try Compression.overwrite(replacement, output: output)
        let replacedBytes = try Data(contentsOf: replacementURL)
        try require(replaced && replacedBytes == expected, "overwrite writes the compressed bytes")
        let repeated = try Compression.overwrite(replacement, output: output)
        try require(!repeated, "already written result is skipped")
        let skipped = try Compression.process(replacement, preset: .balanced, cache: cache, tools: tools,
                                              knownResults: [Data(SHA256.hash(data: expected))])
        let skippedBytes = try Data(contentsOf: skipped.file)
        try require(skipped.alreadyCompressed && skipped.compressed == nil && skippedBytes == expected,
                    "recognised compressed input keeps its bytes")
        let direct = try Compression.process(replacement, preset: .compact, cache: cache, tools: tools)
        let recompressed = try Compression.process(representative, preset: .compact, cache: cache, tools: tools,
                                                   previous: output)
        let directBytes = try Data(contentsOf: direct.file)
        let recompressedBytes = try Data(contentsOf: recompressed.file)
        try require(recompressedBytes == directBytes && recompressed.resultSize < output.resultSize,
                    "recompression uses the previous result even when the source is still the original")
        try require(recompressed.originalSize == original.count, "recompression preserves the original baseline")
        _ = try Compression.overwrite(replacement, output: recompressed, replacing: output)
        let minimum = try Compression.process(replacement, preset: .quality, cache: cache, tools: tools,
                                              previous: recompressed)
        try require(minimum.file == recompressed.file && minimum.resultSize == recompressed.resultSize,
                    "a pass with no further savings keeps the previous result")
        let minimumBytes = try Data(contentsOf: replacementURL)
        try require(minimumBytes == recompressedBytes, "a pass with no further savings keeps source bytes")
        try Compression.restore(replacement, from: recompressed)
        let restored = try Data(contentsOf: replacementURL)
        try require(restored == original, "restoring a recompressed file returns the original bytes")
        let edited = Data([1, 2, 3])
        try edited.write(to: replacementURL)
        do {
            _ = try Compression.overwrite(replacement, output: output)
            throw FileIssue("modified source was overwritten")
        } catch let issue as FileIssue where issue.message == "源文件自压缩后已修改，请重新导入" {}
        let editedBytes = try Data(contentsOf: replacementURL)
        try require(editedBytes == edited, "modified source retained")
        do {
            try Compression.restore(replacement, from: output)
            throw FileIssue("restore overwrote an externally modified file")
        } catch let issue as FileIssue where issue.message == "源文件自压缩后已修改，请重新导入" {}

        let conversionInput = Input(url: root.appendingPathComponent("convert.png"), folders: [])
        let pngBytes = fixtures["png"]!
        try pngBytes.write(to: conversionInput.url)
        let converted = try Compression.process(conversionInput, preset: .balanced, cache: cache,
                                                tools: tools, convertingTo: .jpeg)
        let convertedURL = converted.replacementURL(for: conversionInput)
        try require(convertedURL.lastPathComponent == "convert.jpg", "conversion changes the extension")
        try edited.write(to: convertedURL)
        do {
            _ = try Compression.overwrite(conversionInput, output: converted)
            throw FileIssue("conversion overwrote an existing destination")
        } catch let issue as FileIssue where issue.message.hasPrefix("已存在同名文件") {}
        try require(try Data(contentsOf: conversionInput.url) == pngBytes, "source retained on name collision")
        try require(try Data(contentsOf: convertedURL) == edited, "existing destination retained")
        try fm.removeItem(at: convertedURL)

        let didConvert = try Compression.overwrite(conversionInput, output: converted)
        try require(didConvert && !fm.fileExists(atPath: conversionInput.url.path), "original name removed")
        let convertedBytes = try Data(contentsOf: converted.file)
        try require(try Data(contentsOf: convertedURL) == convertedBytes, "converted file published")
        try edited.write(to: conversionInput.url)
        do {
            try Compression.restore(conversionInput, from: converted)
            throw FileIssue("restore overwrote a new file at the original name")
        } catch let issue as FileIssue where issue.message.hasPrefix("已存在同名文件") {}
        try require(try Data(contentsOf: conversionInput.url) == edited, "restore conflict retained")
        try require(try Data(contentsOf: convertedURL) == convertedBytes, "converted file retained on restore conflict")
        try fm.removeItem(at: conversionInput.url)
        try Compression.restore(conversionInput, from: converted)
        try require(try Data(contentsOf: conversionInput.url) == pngBytes, "original name and bytes restored")
        try require(!fm.fileExists(atPath: convertedURL.path), "converted name removed after restore")

        let cancelled = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try Compression.discover([assets])
        }
        do {
            _ = try await cancelled.value
            throw FileIssue("cancellation did not propagate")
        } catch is CancellationError {}

        let exported = fm.enumerator(at: export, includingPropertiesForKeys: [.isRegularFileKey])!
        let countExported = exported.compactMap { $0 as? URL }.filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.count
        try require(countExported == 103, "all results and collision copies were exported")
        print("101 images exported. GIF timing and loop, orientation, alpha, collisions, unchanged bytes and error handling passed.")
        let photo = inputs.first { $0.url.pathExtension == "jpg" && $0.url != bad }!
        let conversionOnly = try Compression.process(conversionInput, preset: .quality, cache: cache, tools: tools,
                                                       convertingTo: .jpeg, importQuality: ImportQuality.none)
        let qualityConversion = try Compression.process(conversionInput, preset: .balanced, cache: cache, tools: tools,
                                                         convertingTo: .jpeg, importQuality: .preset(.balanced))
        try require(qualityConversion.convertedTo == .jpeg && qualityConversion.resultSize < conversionOnly.resultSize,
                    "custom preset compresses a JPEG conversion")
        try require(conversionOnly.flattenedTransparency, "JPEG conversion reports flattened transparency")

        let originalWithinLimit = try Compression.process(Input(url: tinyURL, folders: []), preset: .compact,
                                                           cache: cache, tools: tools,
                                                           importQuality: .limit(.init(bytes: 1_024, allowsResize: false)))
        if case .alreadyWithin(limit: 1_024)? = originalWithinLimit.sizeLimitResult {
            try require(originalWithinLimit.compressed == nil, "already-small source stays byte-for-byte unchanged")
        } else {
            throw FileIssue("already-small source did not meet the size limit")
        }

        let capped = try Compression.process(conversionInput, preset: .compact, cache: cache, tools: tools,
                                             convertingTo: .jpeg, importQuality: .limit(.init(bytes: 1_024, allowsResize: false)))
        if case .missed(limit: 1_024, resize: .disallowed)? = capped.sizeLimitResult {
            try require(capped.resultSize > 1_024 && capped.resultSize < pngBytes.count,
                        "unmet limit retains the smaller conversion candidate")
            let exportedAttempt = try Compression.export(conversionInput, output: capped, to: export)
            let attemptedBytes = try Data(contentsOf: exportedAttempt)
            let attemptedFormat = CGImageSourceCreateWithData(attemptedBytes as CFData, nil).flatMap {
                CGImageSourceGetType($0) as String?
            }
            try require(exportedAttempt.pathExtension == "jpg" && attemptedFormat == UTType.jpeg.identifier
                        && attemptedBytes.count == capped.resultSize && attemptedBytes == (try Data(contentsOf: capped.file)),
                        "export uses the retained candidate, its size and its format")
            let didOverwrite = try Compression.overwrite(conversionInput, output: capped)
            try require(!didOverwrite && (try Data(contentsOf: conversionInput.url)) == pngBytes,
                        "an unmet size limit preserves the original")
        } else {
            throw FileIssue("fixed dimensions should miss a 1 KB cap on the PNG fixture")
        }

        let resized = try Compression.process(conversionInput, preset: .compact, cache: cache, tools: tools,
                                               convertingTo: .jpeg, importQuality: .limit(.init(bytes: 1_024, allowsResize: true)))
        if case .reached(limit: 1_024, resizedTo: .some(let size))? = resized.sizeLimitResult {
            try require(resized.resultSize <= 1_024 && resized.convertedTo == .jpeg
                        && size.width < CGFloat(width) && size.height < CGFloat(height),
                        "opt-in resizing meets the exact byte cap in the requested format")
        } else {
            throw FileIssue("opt-in resizing did not meet the size limit")
        }

        for target in ImageFormat.conversionTargets where target.canEncode {
            let input = target == .jpeg ? conversionInput : photo
            let compact = try Compression.process(input, preset: .compact, cache: cache, tools: tools, convertingTo: target)
            let balanced = try Compression.process(input, preset: .balanced, cache: cache, tools: tools, convertingTo: target)
            let quality = try Compression.process(input, preset: .quality, cache: cache, tools: tools,
                                                  previous: compact, convertingTo: target)
            try require(quality.conversionPreset == .quality && quality.file != compact.file,
                        "\(target.rawValue) conversion reapplies a changed preset")
            try require(compact.resultSize < balanced.resultSize && balanced.resultSize < quality.resultSize,
                        "\(target.rawValue) fixture sizes: compact \(compact.resultSize), balanced \(balanced.resultSize), quality \(quality.resultSize)")
            try require(balanced.conversionPreset == .balanced, "\(target.rawValue) balanced preset is applied")
            if target == .png {
                try require(compact.pngMethod != .lossless && balanced.pngMethod != .lossless,
                            "converted sRGB PNG can reduce color precision within the selected preset")
                let high = Compression.preview(quality.file, maxPixels: 1000)!
                let reference = Compression.preview(input.url, maxPixels: 1000)!
                let small = Compression.preview(compact.file, maxPixels: 1000)!
                let highPSNR = psnr(reference, high)
                let smallPSNR = psnr(reference, small)
                try require(highPSNR > smallPSNR,
                            "PNG quality preset retains more detail than compact (\(highPSNR) vs \(smallPSNR) dB)")
            }
            print("\(target.rawValue) conversion bytes (compact, balanced, quality):",
                  compact.resultSize, balanced.resultSize, quality.resultSize)
        }
        for preset in Preset.allCases {
            for ext in ["jpg", "png", "webp", "gif"] {
                let sample = inputs.first { $0.url.pathExtension == ext && $0.url.lastPathComponent != tinyURL.lastPathComponent && $0.url.lastPathComponent != bad.lastPathComponent }!
                let start = Date()
                let result = try Compression.process(sample, preset: preset, cache: cache, tools: tools)
                let ms = Date().timeIntervalSince(start) * 1000
                let reference = Compression.preview(result.original, maxPixels: 1000)!
                let candidate = Compression.preview(result.file, maxPixels: 1000)!
                if ext == "png", preset == .quality {
                    try require(psnr(reference, candidate) == .infinity, "high quality PNG retains exact pixels")
                }
                let saved = 100 * (1 - Double(result.resultSize) / Double(result.originalSize))
                print(preset.rawValue, ext, String(format: "%.1f%% saved, %.1f ms, %.1f dB PSNR", saved, ms,
                                                  psnr(reference, candidate)))
            }
        }
    }
}
