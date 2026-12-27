import Foundation

/// Identifies a video, audio, or subtitle track exposed by the video engine.
public struct VideoTrackInfo: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Equatable {
        case video
        case audio
        case subtitle
    }

    public let id: Int
    public let kind: Kind
    public let title: String?
    public let language: String?
    public let codec: String?
    public let isSelected: Bool
    public let isExternal: Bool
    public let isDefault: Bool
    public let width: Int
    public let height: Int
    public let fps: Double

    public init(
        id: Int,
        kind: Kind,
        title: String? = nil,
        language: String? = nil,
        codec: String? = nil,
        isSelected: Bool = false,
        isExternal: Bool = false,
        isDefault: Bool = false,
        width: Int = 0,
        height: Int = 0,
        fps: Double = 0
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.language = language
        self.codec = codec
        self.isSelected = isSelected
        self.isExternal = isExternal
        self.isDefault = isDefault
        self.width = width
        self.height = height
        self.fps = fps
    }

    public var displayName: String {
        if kind == .video {
            var parts: [String] = []
            if let codec, !codec.isEmpty {
                parts.append(codec.lowercased())
            }
            if width > 0 && height > 0 {
                parts.append("\(width)×\(height)")
            }
            if fps > 0 {
                parts.append(String(format: "%.2ffps", fps))
            }
            var label = "#\(id)"
            if !parts.isEmpty {
                label += "  " + parts.joined(separator: ", ")
            } else if let title, !title.isEmpty {
                label += "  " + title
            } else {
                label += "  Video Track"
            }
            if isDefault {
                label += " (Default)"
            }
            return label
        }

        var parts: [String] = []
        if let title, !title.isEmpty {
            parts.append(title)
        }
        if let language, !language.isEmpty {
            parts.append(language.uppercased())
        }
        if let codec, !codec.isEmpty {
            parts.append(codec.uppercased())
        }
        if isExternal {
            parts.append("External")
        }
        if parts.isEmpty {
            return "\(kind == .audio ? "Audio" : "Subtitle") Track \(id)"
        }
        return parts.joined(separator: " • ")
    }
}

/// Real-time video color equalizer parameters matching `libmpv` (`-100...100`).
public struct VideoEqualizerSettings: Sendable, Equatable {
    public var brightness: Double
    public var contrast: Double
    public var saturation: Double
    public var gamma: Double
    public var hue: Double

    public init(
        brightness: Double = 0,
        contrast: Double = 0,
        saturation: Double = 0,
        gamma: Double = 0,
        hue: Double = 0
    ) {
        self.brightness = brightness
        self.contrast = contrast
        self.saturation = saturation
        self.gamma = gamma
        self.hue = hue
    }

    public var isDefault: Bool {
        brightness == 0 && contrast == 0 && saturation == 0 && gamma == 0 && hue == 0
    }

    public static let neutral = VideoEqualizerSettings()
}

/// Supported aspect ratio override presets for `libmpv`.
public enum VideoAspectRatioPreset: String, CaseIterable, Sendable, Identifiable {
    case original = "-1"
    case ratio4x3 = "4:3"
    case ratio16x9 = "16:9"
    case ratio16x10 = "16:10"
    case ratio21x9 = "21:9"
    case ratio5x4 = "5:4"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .original: return "Default"
        default: return rawValue
        }
    }
}

/// Supported crop presets applied dynamically via `libmpv`.
public enum VideoCropPreset: String, CaseIterable, Sendable, Identifiable {
    case none = ""
    case ratio4x3 = "4:3"
    case ratio16x9 = "16:9"
    case ratio16x10 = "16:10"
    case ratio21x9 = "21:9"
    case ratio5x4 = "5:4"

    public var id: String { rawValue.isEmpty ? "none" : rawValue }

    public var label: String {
        switch self {
        case .none: return "None"
        default: return rawValue
        }
    }
}

/// Immutable metadata snapshot describing the currently loaded video file.
public struct VideoMetadata: Sendable, Equatable {
    public let fileURL: URL
    public let fileName: String
    public let fileSizeBytes: Int64
    public let duration: Double
    public let width: Int
    public let height: Int
    public let fps: Double
    public let videoCodec: String?
    public let audioCodec: String?
    public let hwdecCurrent: String

    public init(
        fileURL: URL,
        fileName: String,
        fileSizeBytes: Int64 = 0,
        duration: Double = 0,
        width: Int = 0,
        height: Int = 0,
        fps: Double = 0,
        videoCodec: String? = nil,
        audioCodec: String? = nil,
        hwdecCurrent: String = "none"
    ) {
        self.fileURL = fileURL
        self.fileName = fileName
        self.fileSizeBytes = fileSizeBytes
        self.duration = duration
        self.width = width
        self.height = height
        self.fps = fps
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
        self.hwdecCurrent = hwdecCurrent
    }

    public var dimensionsLabel: String {
        guard width > 0 && height > 0 else { return "—" }
        return "\(width) × \(height)"
    }

    public var fpsLabel: String {
        guard fps > 0 else { return "—" }
        return String(format: "%.2f fps", fps)
    }

    public var fileSizeLabel: String {
        guard fileSizeBytes > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    public var isHardwareDecoded: Bool {
        hwdecCurrent != "no" && hwdecCurrent != "none" && !hwdecCurrent.isEmpty
    }

    public static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

/// High-level playback lifecycle state.
public enum VideoPlaybackState: Sendable, Equatable {
    case idle
    case loading
    case playing
    case paused
    case ended
    case error(String)
}

/// Snapshot of live playback telemetry published by the video engine.
public struct VideoPlaybackSnapshot: Sendable, Equatable {
    public var state: VideoPlaybackState
    public var timePos: Double
    public var duration: Double
    public var volume: Double
    public var isMuted: Bool
    public var playbackSpeed: Double
    public var dropFrameCount: Int
    public var isLooping: Bool
    public var metadata: VideoMetadata?
    public var videoTracks: [VideoTrackInfo]
    public var audioTracks: [VideoTrackInfo]
    public var subtitleTracks: [VideoTrackInfo]

    // Quick Settings (IINA-parity controls)
    public var aspectRatio: String
    public var cropRatio: String
    public var rotationDegrees: Int
    public var isHardwareDecodingEnabled: Bool
    public var isDeinterlaceEnabled: Bool
    public var isHDRToneMappingEnabled: Bool
    public var equalizer: VideoEqualizerSettings
    public var audioDelay: Double
    public var isAudioPitchCorrectionEnabled: Bool
    public var subtitleDelay: Double
    public var subtitleScale: Double
    public var subtitlePosition: Int
    public var areSubtitlesVisible: Bool

    public init(
        state: VideoPlaybackState = .idle,
        timePos: Double = 0,
        duration: Double = 0,
        volume: Double = 100,
        isMuted: Bool = false,
        playbackSpeed: Double = 1.0,
        dropFrameCount: Int = 0,
        isLooping: Bool = false,
        metadata: VideoMetadata? = nil,
        videoTracks: [VideoTrackInfo] = [],
        audioTracks: [VideoTrackInfo] = [],
        subtitleTracks: [VideoTrackInfo] = [],
        aspectRatio: String = "-1",
        cropRatio: String = "",
        rotationDegrees: Int = 0,
        isHardwareDecodingEnabled: Bool = true,
        isDeinterlaceEnabled: Bool = false,
        isHDRToneMappingEnabled: Bool = true,
        equalizer: VideoEqualizerSettings = .neutral,
        audioDelay: Double = 0,
        isAudioPitchCorrectionEnabled: Bool = true,
        subtitleDelay: Double = 0,
        subtitleScale: Double = 1.0,
        subtitlePosition: Int = 100,
        areSubtitlesVisible: Bool = true
    ) {
        self.state = state
        self.timePos = timePos
        self.duration = duration
        self.volume = volume
        self.isMuted = isMuted
        self.playbackSpeed = playbackSpeed
        self.dropFrameCount = dropFrameCount
        self.isLooping = isLooping
        self.metadata = metadata
        self.videoTracks = videoTracks
        self.audioTracks = audioTracks
        self.subtitleTracks = subtitleTracks
        self.aspectRatio = aspectRatio
        self.cropRatio = cropRatio
        self.rotationDegrees = rotationDegrees
        self.isHardwareDecodingEnabled = isHardwareDecodingEnabled
        self.isDeinterlaceEnabled = isDeinterlaceEnabled
        self.isHDRToneMappingEnabled = isHDRToneMappingEnabled
        self.equalizer = equalizer
        self.audioDelay = audioDelay
        self.isAudioPitchCorrectionEnabled = isAudioPitchCorrectionEnabled
        self.subtitleDelay = subtitleDelay
        self.subtitleScale = subtitleScale
        self.subtitlePosition = subtitlePosition
        self.areSubtitlesVisible = areSubtitlesVisible
    }

    public var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(timePos / duration, 0), 1)
    }

    public var remainingSeconds: Double {
        max(0, duration - timePos)
    }

    public var elapsedLabel: String {
        VideoMetadata.formatTime(timePos)
    }

    public var remainingLabel: String {
        "-" + VideoMetadata.formatTime(remainingSeconds)
    }

    public var durationLabel: String {
        VideoMetadata.formatTime(duration)
    }

    public static let empty = VideoPlaybackSnapshot()
}

/// Errors thrown by `MediaVideoEngine`.
public enum VideoPlayerError: Error, Sendable, Equatable, LocalizedError {
    case unsupportedFormat(fileName: String)
    case initializationFailed(reason: String)
    case renderContextFailed(reason: String)
    case playbackFailed(reason: String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedFormat(fileName):
            return "Unsupported video format: \(fileName)"
        case let .initializationFailed(reason):
            return "Video engine failed to initialize: \(reason)"
        case let .renderContextFailed(reason):
            return "Video render surface failed to initialize: \(reason)"
        case let .playbackFailed(reason):
            return "Playback error: \(reason)"
        }
    }
}
