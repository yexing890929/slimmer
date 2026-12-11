import Foundation
import ImageIO
import UniformTypeIdentifiers

enum PNGMethod: Sendable {
    case lossless, subtleColor, palette

    var label: String {
        switch self {
        case .lossless: "无损优化"
        case .subtleColor: "轻微有损"
        case .palette: "调色板压缩"
        }
    }
}

enum PNGCompression {
    static func optimize(_ original: Data, image: CGImage, properties: [CFString: Any], preset: Preset,
                         tools: Bundle, conversionSourceSize: Int? = nil) throws -> (bytes: Data, method: PNGMethod) {
        guard let optimizer = tools.url(forAuxiliaryExecutable: "oxipng") else {
            throw FileIssue.pngOptimizerUnavailable
        }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("SlimmerPNG-" + UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }

        let input = directory.appendingPathComponent("original.png")
        try original.write(to: input)
        let lossless = directory.appendingPathComponent("lossless.png")
        let level = preset == .compact ? "3" : "2"
        let arguments = ["-o", level, "--threads", "2", "--timeout", "4", "--quiet", "--out"]
        var best = original
        if try run(optimizer, arguments + [lossless.path, "--", input.path]) == 0,
           let bytes = try? Data(contentsOf: lossless), bytes.count < best.count {
            best = bytes
        }

        // ImageIO can attach color descriptors and generated EXIF to standard sRGB conversions.
        let generatedSRGB = conversionSourceSize != nil && image.colorSpace?.name == CGColorSpace.sRGB
        guard allowsColorReduction(original, opaqueRGBOnly: preset == .quality, generatedSRGB: generatedSRGB)
        else { return (best, .lossless) }
        func optimizeTrueColor() throws -> (Data, PNGMethod) {
            guard allowsColorReduction(original, opaqueRGBOnly: true, generatedSRGB: generatedSRGB) else {
                return (best, .lossless)
            }
            let savingPercent = switch preset {
            case .quality: 18
            case .balanced: 32
            case .compact: 48
            }
            let target = original.count - original.count * savingPercent / 100
            guard best.count > target else { return (best, .lossless) }
            let density = properties.filter { $0.key == kCGImagePropertyDPIWidth || $0.key == kCGImagePropertyDPIHeight }
            return try optimizeSubtleColor(image, density: density, lossless: best, target: target, directory: directory,
                                           optimizer: optimizer, arguments: arguments, preset: preset)
        }
        if preset == .quality { return try optimizeTrueColor() }
        guard let quantizer = tools.url(forAuxiliaryExecutable: "pngquant") else {
            throw FileIssue("应用内的 PNG 调色板编码器不可用")
        }
        let palette = directory.appendingPathComponent("palette.png")
        let quality = preset == .compact ? "68-85" : "80-94"
        let options = ["--output", palette.path, "--", input.path]
        var status = try run(quantizer, ["--speed", "3", "--quality", quality, "--nofs"] + options)
        let usesPhotographicFallback = status == 99

        // Exit 99 means the image exceeded the palette error threshold.
        // Photographic input often needs a fuller palette and a lower threshold than UI artwork.
        if usesPhotographicFallback {
            let fallback = preset == .compact
                ? ["--speed", "3", "--quality", "30-94", "--floyd=0.15"]
                : ["--speed", "1", "--quality", "40-94", "--floyd=0.65"]
            status = try run(quantizer, fallback + options)
        }
        guard status == 0, let paletteBytes = try? Data(contentsOf: palette) else {
            return generatedSRGB ? try optimizeTrueColor() : (best, .lossless)
        }

        var paletteArguments = arguments
        if usesPhotographicFallback, preset == .balanced {
            // Recover some of the size cost of smoother dithering.
            paletteArguments[1] = "3"
        }
        func optimizePalette(_ url: URL, bytes: Data) throws -> Data {
            let optimized = directory.appendingPathComponent("optimized-" + url.lastPathComponent)
            if try run(optimizer, paletteArguments + [optimized.path, "--", url.path]) == 0,
               let result = try? Data(contentsOf: optimized), result.count < bytes.count {
                return result
            }
            return bytes
        }
        var candidate = try optimizePalette(palette, bytes: paletteBytes)
        if preset == .compact, let conversionSourceSize, candidate.count >= conversionSourceSize {
            // Try fewer colors without lowering the first pass's minimum quality.
            let smaller = directory.appendingPathComponent("smaller-palette.png")
            let options = ["--speed", "1", "--quality", "68-75", "--nofs", "--output", smaller.path, "--", input.path]
            if try run(quantizer, options) == 0, let bytes = try? Data(contentsOf: smaller) {
                let optimized = try optimizePalette(smaller, bytes: bytes)
                if optimized.count < candidate.count { candidate = optimized }
            }
        }
        // Keep exact pixels when quantization would offer little additional savings.
        if candidate.count < best.count - max(1, best.count / 20) { return (candidate, .palette) }
        return generatedSRGB ? try optimizeTrueColor() : (best, .lossless)
    }

    private static func optimizeSubtleColor(_ image: CGImage, density: [CFString: Any], lossless: Data, target: Int,
                                           directory: URL, optimizer: URL,
                                           arguments: [String], preset: Preset) throws -> (Data, PNGMethod) {
        let w = image.width
        let h = image.height
        guard let space = image.colorSpace, space.model == .rgb,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue |
                                          CGBitmapInfo.byteOrder32Big.rawValue),
              let pixelData = context.data else { return (lossless, .lossless) }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        defer { withExtendedLifetime(context) {} }
        let reference = UnsafeRawBufferPointer(start: pixelData, count: w * h * 4)
        var best = lossless
        let trials: [(step: Int, roundGreen: Bool)] = switch preset {
        case .quality: [(2, false), (2, true), (4, true)]
        case .balanced: [(4, false), (4, true), (8, true)]
        case .compact: [(8, false), (8, true), (12, true)]
        }
        for (index, trial) in trials.enumerated() {
            let step = trial.step
            try Task.checkCancellation()
            let levels = (0...255).map { value in
                value == 255 ? UInt8(255) : UInt8(min(255, (value + step / 2) / step * step))
            }
            var rounded = Data(count: reference.count)
            rounded.withUnsafeMutableBytes { (pixels: UnsafeMutableRawBufferPointer) in
                for pixel in stride(from: 0, to: pixels.count, by: 4) {
                    pixels[pixel] = levels[Int(reference[pixel])]
                    pixels[pixel + 1] = trial.roundGreen ? levels[Int(reference[pixel + 1])] : reference[pixel + 1]
                    pixels[pixel + 2] = levels[Int(reference[pixel + 2])]
                    pixels[pixel + 3] = 255
                }
            }
            let candidate = directory.appendingPathComponent("subtle-\(index).png")
            let optimized = directory.appendingPathComponent("optimized-subtle-\(index).png")
            guard let provider = CGDataProvider(data: rounded as CFData),
                  let rgb = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: w * 4, space: space,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue |
                                                               CGBitmapInfo.byteOrder32Big.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let writer = CGImageDestinationCreateWithURL(candidate as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { continue }
            CGImageDestinationAddImage(writer, rgb, density as CFDictionary)
            guard CGImageDestinationFinalize(writer),
                  try run(optimizer, arguments + [optimized.path, "--", candidate.path]) == 0,
                  let bytes = try? Data(contentsOf: optimized) else { continue }
            if bytes.count < best.count { best = bytes }
            if best.count <= target { break }
        }
        return best.count < lossless.count - max(1, lossless.count / 20)
            ? (best, .subtleColor) : (lossless, .lossless)
    }

    private static func run(_ executable: URL, _ arguments: [String]) throws -> Int32 {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try Task.checkCancellation()
        return process.terminationStatus
    }

    private static func allowsColorReduction(_ bytes: Data, opaqueRGBOnly: Bool, generatedSRGB: Bool) -> Bool {
        // pngquant's libpng backend doesn't convert custom color profiles.
        var unsupported: Set<String> = ["cICP", "mDCv", "cLLi", "bKGD", "acTL"]
        if !generatedSRGB { unsupported.formUnion(["iCCP", "cHRM", "eXIf"]) }
        if opaqueRGBOnly { unsupported.formUnion(["tRNS", "sBIT", "gAMA"]) }
        guard bytes.count >= 33, bytes[24] <= 8,
              !opaqueRGBOnly || bytes[24] == 8 && bytes[25] == 2 else { return false }
        var index = 8
        while index <= bytes.count - 12 {
            let length = bytes[index..<(index + 4)].reduce(0) { ($0 << 8) | Int($1) }
            guard length <= bytes.count - index - 12 else { return false }
            let tag = String(decoding: bytes[(index + 4)..<(index + 8)], as: UTF8.self)
            if unsupported.contains(tag) { return false }
            if tag == "IEND" { return true }
            index += length + 12
        }
        return false
    }
}
