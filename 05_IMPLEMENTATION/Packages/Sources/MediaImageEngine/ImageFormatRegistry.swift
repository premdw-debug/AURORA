import Foundation
import UniformTypeIdentifiers

/// Support tier classification matching `02_ARCHITECTURE/FORMAT_SUPPORT.md`.
public enum ImageFormatTier: String, Sendable, Equatable, Codable {
    case tier1
    case tier2
    case deferred
}

/// Authoritative image format registry for AURORA's `ImageIO` pipeline.
/// SVG is explicitly classified as `.deferred` pending security review (`PROV-05`).
public enum ImageFormatRegistry: Sendable {
    public static let tier1Extensions: Set<String> = [
        "jpg", "jpeg",
        "png",
        "heic", "heif",
        "tif", "tiff",
        "gif",
        "webp",
        "bmp",
    ]

    public static let tier2Extensions: Set<String> = [
        "avif",
        "dng", "cr2", "cr3", "nef", "arw", "raf",
    ]

    public static let deferredExtensions: Set<String> = [
        "svg",
    ]

    public static let supportedExtensions: Set<String> = tier1Extensions.union(tier2Extensions)

    /// Returns the support tier for a file URL based on lowercase extension and UTType fallback.
    public static func tier(for url: URL) -> ImageFormatTier? {
        let ext = url.pathExtension.lowercased()
        if deferredExtensions.contains(ext) {
            return .deferred
        }
        if tier1Extensions.contains(ext) {
            return .tier1
        }
        if tier2Extensions.contains(ext) {
            return .tier2
        }
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .svg) {
                return .deferred
            }
            if type.conforms(to: .rawImage) {
                return .tier2
            }
            if type.conforms(to: .jpeg)
                || type.conforms(to: .png)
                || type.conforms(to: .heic)
                || type.conforms(to: .heif)
                || type.conforms(to: .tiff)
                || type.conforms(to: .gif)
                || type.conforms(to: .webP)
                || type.conforms(to: .bmp)
            {
                return .tier1
            }
        }
        return nil
    }

    /// Returns `true` strictly for active Tier 1 and Tier 2 image formats (excludes deferred `.svg`).
    public static func isSupportedImageURL(_ url: URL) -> Bool {
        guard let tier = tier(for: url) else { return false }
        return tier == .tier1 || tier == .tier2
    }

    /// Returns `true` for deferred formats such as SVG.
    public static func isDeferredFormat(_ url: URL) -> Bool {
        tier(for: url) == .deferred
    }

    /// Content types allowed in `NSOpenPanel` for opening supported photos.
    public static func allowedContentTypes() -> [UTType] {
        var types: [UTType] = [
            .jpeg,
            .png,
            .heic,
            .heif,
            .tiff,
            .gif,
            .webP,
            .bmp,
            .rawImage,
        ]
        if let avif = UTType(filenameExtension: "avif") {
            types.append(avif)
        }
        return types
    }
}
