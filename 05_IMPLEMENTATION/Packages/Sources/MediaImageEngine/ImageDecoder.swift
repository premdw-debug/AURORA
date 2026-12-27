import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Export container formats supported by Phase 2.
public enum ImageExportFormat: String, CaseIterable, Identifiable, Sendable {
    case jpeg
    case png
    case heic
    case tiff

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .jpeg: return "JPEG"
        case .png: return "PNG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        }
    }

    public var utType: UTType {
        switch self {
        case .jpeg: return .jpeg
        case .png: return .png
        case .heic: return .heic
        case .tiff: return .tiff
        }
    }

    public var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .png: return "png"
        case .heic: return "heic"
        case .tiff: return "tiff"
        }
    }

    public var supportsLossyQuality: Bool {
        self == .jpeg || self == .heic
    }
}

/// Errors thrown by `ImageDecoder`.
public enum ImageEngineError: Error, Sendable, Equatable, LocalizedError {
    case unsupportedFormat(extension: String)
    case deferredFormat(extension: String)
    case sourceCreationFailed(path: String)
    case imageDecodeFailed(path: String)
    case frameOutOfBounds(index: Int, frameCount: Int)
    case exportWouldReplaceSource
    case destinationCreationFailed(path: String)
    case exportFinalizeFailed(path: String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedFormat(ext):
            return "Unsupported image format: .\(ext)"
        case let .deferredFormat(ext):
            return "Format .\(ext) is currently disabled pending security review."
        case let .sourceCreationFailed(path):
            return "Unable to open image source at \(path)"
        case let .imageDecodeFailed(path):
            return "Unable to decode image data from \(path)"
        case let .frameOutOfBounds(index, frameCount):
            return "Frame index \(index) out of bounds (count: \(frameCount))"
        case .exportWouldReplaceSource:
            return "Choose a different export destination to preserve the original photo."
        case let .destinationCreationFailed(path):
            return "Unable to create export destination at \(path)"
        case let .exportFinalizeFailed(path):
            return "Failed to finalize exported image at \(path)"
        }
    }
}

/// Decoded image payload returned by `ImageDecoder`.
/// `CGImage` is immutable and thread-safe on Apple platforms.
public struct DecodedImage: @unchecked Sendable {
    public let cgImage: CGImage
    public let metadata: ImageMetadata
    public let isSubsampled: Bool
    public let frameIndex: Int
    public let frameDurations: [TimeInterval]

    public init(
        cgImage: CGImage,
        metadata: ImageMetadata,
        isSubsampled: Bool,
        frameIndex: Int = 0,
        frameDurations: [TimeInterval] = []
    ) {
        self.cgImage = cgImage
        self.metadata = metadata
        self.isSubsampled = isSubsampled
        self.frameIndex = frameIndex
        self.frameDurations = frameDurations
    }
}

/// Native `ImageIO` decoder, metadata extractor, transformer, and exporter.
public enum ImageDecoder: Sendable {
    private static let exifDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter
    }()

    /// Extracts header/EXIF metadata without allocating the full decoded bitmap.
    public static func extractMetadata(from url: URL) throws -> ImageMetadata {
        let standardized = url.standardizedFileURL
        try validateFormat(for: standardized)

        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithURL(standardized as CFURL, sourceOptions as CFDictionary) else {
            throw ImageEngineError.sourceCreationFailed(path: standardized.path)
        }
        return makeMetadata(from: source, url: standardized)
    }

    /// Decodes a specific frame of an image file.
    /// When `maxPixelSize` is provided, `ImageIO` creates a memory-safe subsampled image directly.
    public static func decodeImage(
        from url: URL,
        frameIndex: Int = 0,
        maxPixelSize: Int? = nil
    ) throws -> DecodedImage {
        let standardized = url.standardizedFileURL
        try validateFormat(for: standardized)

        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithURL(standardized as CFURL, sourceOptions as CFDictionary) else {
            throw ImageEngineError.sourceCreationFailed(path: standardized.path)
        }

        let metadata = makeMetadata(from: source, url: standardized)
        guard frameIndex >= 0 && frameIndex < metadata.frameCount else {
            throw ImageEngineError.frameOutOfBounds(index: frameIndex, frameCount: metadata.frameCount)
        }

        let maxNativeDim = max(metadata.orientedWidth, metadata.orientedHeight)
        let shouldSubsample = maxPixelSize.map { maxNativeDim > $0 && $0 > 0 } ?? false

        let cgImage: CGImage
        if let maxPixelSize, maxPixelSize > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, frameIndex, options as CFDictionary) else {
                throw ImageEngineError.imageDecodeFailed(path: standardized.path)
            }
            cgImage = thumb
        } else {
            let options: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let full = CGImageSourceCreateImageAtIndex(source, frameIndex, options as CFDictionary) else {
                throw ImageEngineError.imageDecodeFailed(path: standardized.path)
            }
            cgImage = full
        }

        let durations = extractFrameDurations(from: source, frameCount: metadata.frameCount)
        return DecodedImage(
            cgImage: cgImage,
            metadata: metadata,
            isSubsampled: shouldSubsample,
            frameIndex: frameIndex,
            frameDurations: durations
        )
    }

    /// Renders a non-destructive `ImageOrientationTransform` into a new `CGImage`.
    public static func applyTransform(_ transform: ImageOrientationTransform, to image: CGImage) -> CGImage {
        guard !transform.isIdentity else { return image }

        let srcW = image.width
        let srcH = image.height
        let dstW = transform.swapsDimensions ? srcH : srcW
        let dstH = transform.swapsDimensions ? srcW : srcH

        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let targetColorSpace: CGColorSpace = (colorSpace.model == .rgb) ? colorSpace : CGColorSpaceCreateDeviceRGB()

        guard let context = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: targetColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return image
        }

        context.translateBy(x: CGFloat(dstW) / 2.0, y: CGFloat(dstH) / 2.0)
        // Core Graphics Y-axis points upward, so clockwise rotation uses a negative angle.
        let radians = -transform.rotationDegrees * .pi / 180.0
        context.rotate(by: radians)
        context.scaleBy(
            x: transform.flipHorizontal ? -1.0 : 1.0,
            y: transform.flipVertical ? -1.0 : 1.0
        )
        context.draw(
            image,
            in: CGRect(
                x: -CGFloat(srcW) / 2.0,
                y: -CGFloat(srcH) / 2.0,
                width: CGFloat(srcW),
                height: CGFloat(srcH)
            )
        )

        return context.makeImage() ?? image
    }

    /// Exports `sourceURL` to a new file at `destinationURL`, applying the non-destructive transform without modifying `sourceURL`.
    public static func exportImage(
        from sourceURL: URL,
        to destinationURL: URL,
        format: ImageExportFormat,
        transform: ImageOrientationTransform = .identity,
        quality: Double = 0.92,
        frameIndex: Int = 0
    ) throws {
        // Compare file identity as well as paths: Finder aliases aside, two paths can
        // point to the same inode via a hard link or a case-insensitive volume.
        let original = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        let output = destinationURL.standardizedFileURL.resolvingSymlinksInPath()
        guard original != output else { throw ImageEngineError.exportWouldReplaceSource }
        if FileManager.default.fileExists(atPath: output.path) {
            let sourceID = try original.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
            let outputID = try output.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
            guard let sourceID, let outputID, !sourceID.isEqual(outputID) else {
                throw ImageEngineError.exportWouldReplaceSource
            }
        }
        let decoded = try decodeImage(from: sourceURL, frameIndex: frameIndex, maxPixelSize: nil)
        let rendered = applyTransform(transform, to: decoded.cgImage)

        let standardizedDest = destinationURL.standardizedFileURL
        guard let destination = CGImageDestinationCreateWithURL(
            standardizedDest as CFURL,
            format.utType.identifier as CFString,
            1,
            nil
        ) else {
            throw ImageEngineError.destinationCreationFailed(path: standardizedDest.path)
        }

        var properties: [CFString: Any] = [:]
        if format.supportsLossyQuality {
            let clamped = min(max(quality, 0.1), 1.0)
            properties[kCGImageDestinationLossyCompressionQuality] = clamped
        }

        CGImageDestinationAddImage(destination, rendered, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ImageEngineError.exportFinalizeFailed(path: standardizedDest.path)
        }
    }

    private static func validateFormat(for url: URL) throws {
        let ext = url.pathExtension.lowercased()
        if ImageFormatRegistry.isDeferredFormat(url) {
            throw ImageEngineError.deferredFormat(extension: ext)
        }
        guard ImageFormatRegistry.isSupportedImageURL(url) else {
            throw ImageEngineError.unsupportedFormat(extension: ext)
        }
    }

    private static func makeMetadata(from source: CGImageSource, url: URL) -> ImageMetadata {
        let fileValues = try? url.resourceValues(forKeys: [.fileSizeKey])
        let fileSize = Int64(fileValues?.fileSize ?? 0)
        let uti = CGImageSourceGetType(source) as String?
        let formatName = uti
            .flatMap { UTType($0)?.localizedDescription }
            ?? url.pathExtension.uppercased()
        let frameCount = CGImageSourceGetCount(source)

        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let colorModel = props[kCGImagePropertyColorModel] as? String
        let profileName = props[kCGImagePropertyProfileName] as? String
        let bitDepth = (props[kCGImagePropertyDepth] as? NSNumber)?.intValue
        let hasAlpha = (props[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue ?? false
        let dpiWidth = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue
        let dpiHeight = (props[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue

        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]

        let cameraMake = tiff?[kCGImagePropertyTIFFMake] as? String
        let cameraModel = tiff?[kCGImagePropertyTIFFModel] as? String
        let lensModel = exif?[kCGImagePropertyExifLensModel] as? String

        let capturedAtString = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String)
            ?? (tiff?[kCGImagePropertyTIFFDateTime] as? String)
        let capturedAt = capturedAtString.flatMap { exifDateFormatter.date(from: $0) }

        let isoSpeed = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.intValue
        let fNumber = (exif?[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue
        let exposureTime = (exif?[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue
        let focalLength = (exif?[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue

        return ImageMetadata(
            fileURL: url,
            fileName: url.lastPathComponent,
            fileSizeBytes: fileSize,
            uti: uti,
            formatName: formatName,
            width: width,
            height: height,
            orientation: orientation,
            colorSpaceName: profileName ?? colorModel,
            bitDepth: bitDepth,
            hasAlpha: hasAlpha,
            dpiWidth: dpiWidth,
            dpiHeight: dpiHeight,
            frameCount: frameCount,
            cameraMake: cameraMake,
            cameraModel: cameraModel,
            lensModel: lensModel,
            capturedAt: capturedAt,
            isoSpeed: isoSpeed,
            fNumber: fNumber,
            exposureTimeSeconds: exposureTime,
            focalLengthMM: focalLength
        )
    }

    private static func extractFrameDurations(from source: CGImageSource, frameCount: Int) -> [TimeInterval] {
        guard frameCount > 1 else { return [] }
        var durations: [TimeInterval] = []
        durations.reserveCapacity(frameCount)

        for index in 0..<frameCount {
            let props = (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]) ?? [:]
            if let gif = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
                let d = (gif[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)?.doubleValue
                    ?? (gif[kCGImagePropertyGIFDelayTime] as? NSNumber)?.doubleValue
                    ?? 0.1
                durations.append(max(0.02, d))
            } else if let webp = props[kCGImagePropertyWebPDictionary] as? [CFString: Any] {
                let d = (webp[kCGImagePropertyWebPUnclampedDelayTime] as? NSNumber)?.doubleValue
                    ?? (webp[kCGImagePropertyWebPDelayTime] as? NSNumber)?.doubleValue
                    ?? 0.1
                durations.append(max(0.02, d))
            } else {
                durations.append(0.1)
            }
        }
        return durations
    }
}
