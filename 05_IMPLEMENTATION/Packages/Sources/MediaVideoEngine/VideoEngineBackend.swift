import Foundation

/// Abstraction isolating `libmpv` behind `MediaVideoEngine` so backends remain swappable and testable.
@MainActor
public protocol VideoEngineBackend: AnyObject {
    var snapshot: VideoPlaybackSnapshot { get }
    var onSnapshotUpdate: ((VideoPlaybackSnapshot) -> Void)? { get set }

    func load(url: URL) throws
    func play()
    func pause()
    func togglePlayPause()
    func seek(to seconds: Double)
    func seek(by delta: Double)
    func setVolume(_ volume: Double)
    func toggleMute()
    func setSpeed(_ speed: Double)
    func setLoop(_ enabled: Bool)

    // Tracks
    func selectVideoTrack(id: Int?)
    func selectAudioTrack(id: Int?)
    func selectSubtitleTrack(id: Int?)
    func addExternalSubtitle(url: URL) throws

    // Video quick settings
    func setAspectRatio(_ value: String)
    func setCrop(_ value: String)
    func setRotation(_ degrees: Int)
    func setHardwareDecoding(_ enabled: Bool)
    func setDeinterlace(_ enabled: Bool)
    func setHDRToneMapping(_ enabled: Bool)
    func setBrightness(_ value: Double)
    func setContrast(_ value: Double)
    func setSaturation(_ value: Double)
    func setGamma(_ value: Double)
    func setHue(_ value: Double)
    func resetEqualizer()

    // Audio quick settings
    func setAudioDelay(_ seconds: Double)
    func setAudioPitchCorrection(_ enabled: Bool)

    // Subtitle quick settings
    func setSubtitlesVisible(_ visible: Bool)
    func setSubtitleDelay(_ seconds: Double)
    func setSubtitleScale(_ scale: Double)
    func setSubtitlePosition(_ position: Int)

    func stop()
    func teardown()
}
