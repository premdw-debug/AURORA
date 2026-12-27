import Foundation

enum StreamRoute: Equatable, Sendable {
    case localFile(URL)
    case directStream(URL)
    case webPlatform(URL)
}

enum StreamURLRouter {
    private static let streamSchemes: Set<String> = [
        "rtsp", "rtsps", "rtmp", "rtmps", "rtmpe", "rtmpt", "srt", "udp", "rtp", "mms", "mmsh"
    ]

    private static let mediaExtensions: Set<String> = [
        "m3u8", "m3u", "mpd", "mp4", "m4v", "mov", "mkv", "webm", "avi",
        "ts", "m2ts", "flv", "mp3", "aac", "m4a", "ogg", "opus", "flac", "wav"
    ]

    /// Returns nil when the input cannot be turned into something playable.
    static func route(_ rawValue: String) -> StreamRoute? {
        let trimmed = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "<>\"'"))
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            return .localFile(URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath))
        }
        if trimmed.lowercased().hasPrefix("file:") {
            return URL(string: trimmed).map { .localFile($0) }
        }

        // Bare hosts such as "twitch.tv/name" or "localhost:8080/live" get https.
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(),
              let host = url.host, !host.isEmpty || scheme == "udp" || scheme == "rtp"
        else {
            // udp://@239.0.0.1:1234 style multicast addresses
            if let url = URL(string: candidate), ["udp", "rtp"].contains(url.scheme?.lowercased() ?? "") {
                return .directStream(url)
            }
            return nil
        }

        if streamSchemes.contains(scheme) { return .directStream(url) }
        guard scheme == "http" || scheme == "https" else { return nil }
        if mediaExtensions.contains(url.pathExtension.lowercased()) { return .directStream(url) }
        return .webPlatform(url)
    }
}
