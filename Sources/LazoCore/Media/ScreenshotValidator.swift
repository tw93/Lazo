import CoreGraphics
import Foundation
import ImageIO

public struct ScreenshotValidationInfo: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var minLuma: Int
    public var maxLuma: Int
    public var uniqueBuckets: Int

    public init(width: Int, height: Int, minLuma: Int, maxLuma: Int, uniqueBuckets: Int) {
        self.width = width
        self.height = height
        self.minLuma = minLuma
        self.maxLuma = maxLuma
        self.uniqueBuckets = uniqueBuckets
    }
}

public enum ScreenshotValidationError: Error, LocalizedError, Sendable {
    case fileNotFound(String)
    case corrupt(String)
    case blankFrame(String)

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let msg): return msg
        case .corrupt(let msg): return msg
        case .blankFrame(let msg): return msg
        }
    }
}

/// Validates PNG/JPEG screenshots are structurally intact and not blank/black/white frames.
/// Headless (ImageIO + CoreGraphics only, zero AppKit/SwiftUI dependency).
public enum ScreenshotValidator {
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let pngIEND: [UInt8] = [0x49, 0x45, 0x4E, 0x44]
    private static let minDimension = 16

    public static func validate(fileAt url: URL) throws -> ScreenshotValidationInfo {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ScreenshotValidationError.fileNotFound("file not found: \(url.path)")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ScreenshotValidationError.corrupt("cannot read \(url.lastPathComponent): \(error.localizedDescription)")
        }
        return try validate(data: data, name: url.lastPathComponent)
    }

    public static func validate(data: Data, name: String = "screenshot") throws -> ScreenshotValidationInfo {
        guard data.count >= 64 else {
            throw ScreenshotValidationError.corrupt("\(name): file too small (\(data.count) bytes)")
        }
        let bytes = [UInt8](data.prefix(8))
        let isPNG = bytes == pngSignature
        let isJPEG = bytes[0] == 0xFF && bytes[1] == 0xD8

        guard isPNG || isJPEG else {
            throw ScreenshotValidationError.corrupt("\(name): unsupported or corrupt image header")
        }
        if isPNG {
            let tail = data.suffix(min(64, data.count))
            guard tail.range(of: Data(pngIEND)) != nil else {
                throw ScreenshotValidationError.corrupt("\(name): truncated PNG (missing IEND)")
            }
        } else if isJPEG {
            let tail = data.suffix(min(64, data.count))
            guard tail.range(of: Data([0xFF, 0xD9])) != nil else {
                throw ScreenshotValidationError.corrupt("\(name): truncated JPEG (missing EOI)")
            }
        }

        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ScreenshotValidationError.corrupt("\(name): failed to decode image")
        }

        let width = cgImage.width
        let height = cgImage.height
        guard width >= minDimension, height >= minDimension else {
            throw ScreenshotValidationError.corrupt("\(name): image too small (\(width)x\(height))")
        }

        // Downsample to 64x64 RGBA8 grid for fast (<3ms) pixel content check
        let sampleW = min(64, width)
        let sampleH = min(64, height)
        var pixels = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ScreenshotValidationError.corrupt("\(name): failed to create sampling context")
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        var minLuma = 255
        var maxLuma = 0
        var buckets = Set<Int>()
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Int(pixels[i])
            let g = Int(pixels[i + 1])
            let b = Int(pixels[i + 2])
            let luma = (77 * r + 150 * g + 29 * b) >> 8
            if luma < minLuma { minLuma = luma }
            if luma > maxLuma { maxLuma = luma }
            buckets.insert(((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4))
        }

        let span = maxLuma - minLuma
        if maxLuma <= 8 && buckets.count <= 2 {
            throw ScreenshotValidationError.blankFrame("\(name): blank all-black frame (\(width)x\(height), max_luma=\(maxLuma))")
        }
        if minLuma >= 247 && buckets.count <= 2 {
            throw ScreenshotValidationError.blankFrame("\(name): blank all-white frame (\(width)x\(height), min_luma=\(minLuma))")
        }
        if span <= 6 && buckets.count <= 2 {
            throw ScreenshotValidationError.blankFrame("\(name): uniform solid frame (\(width)x\(height), luma=\(minLuma)..\(maxLuma))")
        }

        return ScreenshotValidationInfo(
            width: width,
            height: height,
            minLuma: minLuma,
            maxLuma: maxLuma,
            uniqueBuckets: buckets.count
        )
    }
}
