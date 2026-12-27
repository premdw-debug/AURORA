import Foundation
import UniformTypeIdentifiers

/// Tier classification for AURORA video container support.
public enum VideoFormatTier: String, Sendable, Equatable {
    case tier1
    case tier2
    case unsupported
}

/// Canonical registry of supported video and subtitle formats for AURORA Phase 3.
public enum VideoFormatRegistry: Sendable {
    public static let tier1Extensions: Set<String> = [
        "mp4", "mov", "m4v", "mkv", "webm",
    ]

    public static let tier2Extensions: Set<String> = [
        "avi", "mpeg", "mpg", "ts", "m2ts", "flv",
    ]

    public static let supportedVideoExtensions: Set<String> = tier1Extensions.union(tier2Extensions)

    public static let supportedSubtitleExtensions: Set<String> = [
        "srt", "vtt", "ass", "ssa", "sub",
    ]

    public static func tier(for url: URL) -> VideoFormatTier {
        let ext = url.pathExtension.lowercased()
        if tier1Extensions.contains(ext) {
            return .tier1
        }
        if tier2Extensions.contains(ext) {
            return .tier2
        }
        return .unsupported
    }

    public static func isSupportedVideoURL(_ url: URL) -> Bool {
        supportedVideoExtensions.contains(url.pathExtension.lowercased())
    }

    public static func isSupportedSubtitleURL(_ url: URL) -> Bool {
        supportedSubtitleExtensions.contains(url.pathExtension.lowercased())
    }

    public static func allowedVideoContentTypes() -> [UTType] {
        var types: [UTType] = [.movie, .mpeg4Movie, .quickTimeMovie, .avi]
        for ext in ["mkv", "webm", "m4v", "mpeg", "mpg", "ts", "m2ts", "flv"] {
            if let ut = UTType(filenameExtension: ext), !types.contains(ut) {
                types.append(ut)
            }
        }
        return types
    }

    public static func allowedSubtitleContentTypes() -> [UTType] {
        var types: [UTType] = []
        for ext in ["srt", "vtt", "ass", "ssa", "sub"] {
            if let ut = UTType(filenameExtension: ext), !types.contains(ut) {
                types.append(ut)
            }
        }
        if types.isEmpty {
            return [.plainText]
        }
        return types
    }
}
