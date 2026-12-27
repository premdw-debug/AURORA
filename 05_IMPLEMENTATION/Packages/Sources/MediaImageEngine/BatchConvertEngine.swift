import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Preset maximum pixel edge for batch image resizing.
public enum BatchResizePreset: Int, CaseIterable, Identifiable, Sendable {
    case original = 0
    case uhd4K = 3840
    case qhd2K = 2048
    case hd1280 = 1280
    case web1024 = 1024

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .original: return "Original Size"
        case .uhd4K: return "4K (3840 px)"
        case .qhd2K: return "2K (2048 px)"
        case .hd1280: return "HD (1280 px)"
        case .web1024: return "Web (1024 px)"
        }
    }
}

/// Configuration for batch image conversion and optional resizing.
public struct BatchConvertOptions: Sendable, Equatable {
    public var format: ImageExportFormat
    public var quality: Double
    public var maxPixelSize: Int?
    public var suffix: String

    public init(
        format: ImageExportFormat = .jpeg,
        quality: Double = 0.90,
        maxPixelSize: Int? = nil,
        suffix: String = ""
    ) {
        self.format = format
        self.quality = quality
        self.maxPixelSize = maxPixelSize
        self.suffix = suffix
    }
}

/// Summary report returned after a batch convert operation.
public struct BatchConvertResult: Sendable, Equatable {
    public let convertedURLs: [URL]
    public let failures: [(fileName: String, reason: String)]

    public static func == (lhs: BatchConvertResult, rhs: BatchConvertResult) -> Bool {
        lhs.convertedURLs == rhs.convertedURLs
            && lhs.failures.count == rhs.failures.count
    }

    public init(convertedURLs: [URL], failures: [(fileName: String, reason: String)]) {
        self.convertedURLs = convertedURLs
        self.failures = failures
    }
}

/// Batch image format converter and resizer built on `ImageIO`.
/// Always writes to non-overwriting unique filenames inside the chosen destination folder.
public enum BatchConvertEngine: Sendable {
    public static func convert(
        urls: [URL],
        destinationFolder: URL,
        options: BatchConvertOptions,
        onProgress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) -> BatchConvertResult {
        var converted: [URL] = []
        var failures: [(fileName: String, reason: String)] = []
        let total = urls.count
        let fm = FileManager.default

        if !fm.fileExists(atPath: destinationFolder.path) {
            try? fm.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
        }

        for (idx, sourceURL) in urls.enumerated() {
            let fileName = sourceURL.lastPathComponent
            onProgress?(idx + 1, total, fileName)

            let baseName = sourceURL.deletingPathExtension().lastPathComponent + options.suffix
            let outputURL = uniqueOutputURL(
                in: destinationFolder,
                baseName: baseName,
                fileExtension: options.format.fileExtension
            )

            do {
                try convertSingle(
                    sourceURL: sourceURL,
                    destinationURL: outputURL,
                    options: options
                )
                converted.append(outputURL)
            } catch {
                failures.append((fileName: fileName, reason: error.localizedDescription))
            }
        }

        return BatchConvertResult(convertedURLs: converted, failures: failures)
    }

    public static func uniqueOutputURL(in folder: URL, baseName: String, fileExtension: String) -> URL {
        let fm = FileManager.default
        var candidate = folder.appendingPathComponent("\(baseName).\(fileExtension)")
        var counter = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(baseName) \(counter).\(fileExtension)")
            counter += 1
        }
        return candidate
    }

    private static func convertSingle(
        sourceURL: URL,
        destinationURL: URL,
        options: BatchConvertOptions
    ) throws {
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw ImageEngineError.sourceCreationFailed(path: sourceURL.path)
        }

        let cgImage: CGImage
        if let maxPx = options.maxPixelSize, maxPx > 0 {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPx,
            ]
            guard let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
                throw ImageEngineError.imageDecodeFailed(path: sourceURL.path)
            }
            cgImage = scaled
        } else {
            guard let full = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
                throw ImageEngineError.imageDecodeFailed(path: sourceURL.path)
            }
            cgImage = full
        }

        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            options.format.utType.identifier as CFString,
            1,
            nil
        ) else {
            throw ImageEngineError.destinationCreationFailed(path: destinationURL.path)
        }

        var props: [CFString: Any] = [:]
        if options.format.supportsLossyQuality {
            props[kCGImageDestinationLossyCompressionQuality] = min(max(options.quality, 0.1), 1.0)
        }
        CGImageDestinationAddImage(destination, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ImageEngineError.exportFinalizeFailed(path: destinationURL.path)
        }
    }
}
