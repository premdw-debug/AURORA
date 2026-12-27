import Foundation
import MediaVideoEngine
import Testing

@MainActor
private final class MockVideoEngineBackend: VideoEngineBackend {
    private(set) var snapshot: VideoPlaybackSnapshot = .empty
    var onSnapshotUpdate: ((VideoPlaybackSnapshot) -> Void)?

    func load(url: URL) throws {
        guard VideoFormatRegistry.isSupportedVideoURL(url) else {
            throw VideoPlayerError.unsupportedFormat(fileName: url.lastPathComponent)
        }
        snapshot = VideoPlaybackSnapshot(
            state: .playing,
            timePos: 0,
            duration: 120,
            metadata: VideoMetadata(
                fileURL: url,
                fileName: url.lastPathComponent,
                fileSizeBytes: 4096,
                duration: 120,
                width: 1920,
                height: 1080,
                fps: 30,
                videoCodec: "hevc",
                audioCodec: "flac",
                hwdecCurrent: "videotoolbox"
            ),
            videoTracks: [
                VideoTrackInfo(id: 1, kind: .video, codec: "hevc", isSelected: true, isDefault: true, width: 1920, height: 1080, fps: 30),
            ],
            audioTracks: [
                VideoTrackInfo(id: 1, kind: .audio, title: "Main", language: "en", codec: "flac", isSelected: true),
                VideoTrackInfo(id: 2, kind: .audio, title: "Commentary", language: "en", codec: "aac", isSelected: false),
            ],
            subtitleTracks: [
                VideoTrackInfo(id: 1, kind: .subtitle, title: "English", language: "en", codec: "ass", isSelected: true),
            ]
        )
        onSnapshotUpdate?(snapshot)
    }

    func play() {
        snapshot.state = .playing
        onSnapshotUpdate?(snapshot)
    }

    func pause() {
        snapshot.state = .paused
        onSnapshotUpdate?(snapshot)
    }

    func togglePlayPause() {
        snapshot.state = snapshot.state == .playing ? .paused : .playing
        onSnapshotUpdate?(snapshot)
    }

    func seek(to seconds: Double) {
        snapshot.timePos = min(max(seconds, 0), snapshot.duration)
        onSnapshotUpdate?(snapshot)
    }

    func seek(by delta: Double) {
        seek(to: snapshot.timePos + delta)
    }

    func setVolume(_ volume: Double) {
        snapshot.volume = min(max(volume, 0), 150)
        onSnapshotUpdate?(snapshot)
    }

    func toggleMute() {
        snapshot.isMuted.toggle()
        onSnapshotUpdate?(snapshot)
    }

    func setSpeed(_ speed: Double) {
        snapshot.playbackSpeed = min(max(speed, 0.25), 16.0)
        onSnapshotUpdate?(snapshot)
    }

    func setLoop(_ enabled: Bool) {
        snapshot.isLooping = enabled
        onSnapshotUpdate?(snapshot)
    }

    func selectVideoTrack(id: Int?) {
        snapshot.videoTracks = snapshot.videoTracks.map {
            VideoTrackInfo(
                id: $0.id,
                kind: $0.kind,
                title: $0.title,
                language: $0.language,
                codec: $0.codec,
                isSelected: $0.id == id,
                isExternal: $0.isExternal,
                isDefault: $0.isDefault,
                width: $0.width,
                height: $0.height,
                fps: $0.fps
            )
        }
        onSnapshotUpdate?(snapshot)
    }

    func selectAudioTrack(id: Int?) {
        snapshot.audioTracks = snapshot.audioTracks.map {
            VideoTrackInfo(id: $0.id, kind: $0.kind, title: $0.title, language: $0.language, codec: $0.codec, isSelected: $0.id == id, isExternal: $0.isExternal)
        }
        onSnapshotUpdate?(snapshot)
    }

    func selectSubtitleTrack(id: Int?) {
        snapshot.subtitleTracks = snapshot.subtitleTracks.map {
            VideoTrackInfo(id: $0.id, kind: $0.kind, title: $0.title, language: $0.language, codec: $0.codec, isSelected: $0.id == id, isExternal: $0.isExternal)
        }
        onSnapshotUpdate?(snapshot)
    }

    func addExternalSubtitle(url: URL) throws {
        guard VideoFormatRegistry.isSupportedSubtitleURL(url) else {
            throw VideoPlayerError.unsupportedFormat(fileName: url.lastPathComponent)
        }
        let nextID = (snapshot.subtitleTracks.map(\.id).max() ?? 0) + 1
        snapshot.subtitleTracks.append(
            VideoTrackInfo(id: nextID, kind: .subtitle, title: url.lastPathComponent, codec: url.pathExtension, isSelected: true, isExternal: true)
        )
        onSnapshotUpdate?(snapshot)
    }

    func setAspectRatio(_ value: String) {
        snapshot.aspectRatio = value
        onSnapshotUpdate?(snapshot)
    }

    func setCrop(_ value: String) {
        snapshot.cropRatio = value
        onSnapshotUpdate?(snapshot)
    }

    func setRotation(_ degrees: Int) {
        snapshot.rotationDegrees = degrees
        onSnapshotUpdate?(snapshot)
    }

    func setHardwareDecoding(_ enabled: Bool) {
        snapshot.isHardwareDecodingEnabled = enabled
        onSnapshotUpdate?(snapshot)
    }

    func setDeinterlace(_ enabled: Bool) {
        snapshot.isDeinterlaceEnabled = enabled
        onSnapshotUpdate?(snapshot)
    }

    func setHDRToneMapping(_ enabled: Bool) {
        snapshot.isHDRToneMappingEnabled = enabled
        onSnapshotUpdate?(snapshot)
    }

    func setBrightness(_ value: Double) {
        snapshot.equalizer.brightness = min(max(value, -100), 100)
        onSnapshotUpdate?(snapshot)
    }

    func setContrast(_ value: Double) {
        snapshot.equalizer.contrast = min(max(value, -100), 100)
        onSnapshotUpdate?(snapshot)
    }

    func setSaturation(_ value: Double) {
        snapshot.equalizer.saturation = min(max(value, -100), 100)
        onSnapshotUpdate?(snapshot)
    }

    func setGamma(_ value: Double) {
        snapshot.equalizer.gamma = min(max(value, -100), 100)
        onSnapshotUpdate?(snapshot)
    }

    func setHue(_ value: Double) {
        snapshot.equalizer.hue = min(max(value, -100), 100)
        onSnapshotUpdate?(snapshot)
    }

    func resetEqualizer() {
        snapshot.equalizer = .neutral
        onSnapshotUpdate?(snapshot)
    }

    func setAudioDelay(_ seconds: Double) {
        snapshot.audioDelay = min(max(seconds, -10), 10)
        onSnapshotUpdate?(snapshot)
    }

    func setAudioPitchCorrection(_ enabled: Bool) {
        snapshot.isAudioPitchCorrectionEnabled = enabled
        onSnapshotUpdate?(snapshot)
    }

    func setSubtitlesVisible(_ visible: Bool) {
        snapshot.areSubtitlesVisible = visible
        onSnapshotUpdate?(snapshot)
    }

    func setSubtitleDelay(_ seconds: Double) {
        snapshot.subtitleDelay = min(max(seconds, -30), 30)
        onSnapshotUpdate?(snapshot)
    }

    func setSubtitleScale(_ scale: Double) {
        snapshot.subtitleScale = min(max(scale, 0.25), 3.0)
        onSnapshotUpdate?(snapshot)
    }

    func setSubtitlePosition(_ position: Int) {
        snapshot.subtitlePosition = min(max(position, 0), 100)
        onSnapshotUpdate?(snapshot)
    }

    func stop() {
        snapshot = .empty
        onSnapshotUpdate?(snapshot)
    }

    func teardown() {
        stop()
    }
}

@Suite("MediaVideoEngine")
struct MediaVideoEngineTests {
    @Test func formatRegistryClassifiesTier1Tier2AndUnsupported() {
        #expect(VideoFormatRegistry.tier(for: URL(fileURLWithPath: "/tmp/a.mp4")) == .tier1)
        #expect(VideoFormatRegistry.tier(for: URL(fileURLWithPath: "/tmp/a.mkv")) == .tier1)
        #expect(VideoFormatRegistry.tier(for: URL(fileURLWithPath: "/tmp/a.webm")) == .tier1)
        #expect(VideoFormatRegistry.tier(for: URL(fileURLWithPath: "/tmp/a.avi")) == .tier2)
        #expect(VideoFormatRegistry.tier(for: URL(fileURLWithPath: "/tmp/a.ts")) == .tier2)
        #expect(VideoFormatRegistry.tier(for: URL(fileURLWithPath: "/tmp/a.flv")) == .tier2)
        #expect(VideoFormatRegistry.tier(for: URL(fileURLWithPath: "/tmp/a.txt")) == .unsupported)
        #expect(VideoFormatRegistry.isSupportedSubtitleURL(URL(fileURLWithPath: "/tmp/sub.srt")))
        #expect(VideoFormatRegistry.isSupportedSubtitleURL(URL(fileURLWithPath: "/tmp/sub.ass")))
        #expect(!VideoFormatRegistry.isSupportedSubtitleURL(URL(fileURLWithPath: "/tmp/sub.pdf")))
        #expect(!VideoFormatRegistry.allowedVideoContentTypes().isEmpty)
        #expect(!VideoFormatRegistry.allowedSubtitleContentTypes().isEmpty)
    }

    @Test func videoMetadataFormatsTimeDimensionsAndHWDecode() {
        #expect(VideoMetadata.formatTime(0) == "00:00")
        #expect(VideoMetadata.formatTime(65.9) == "01:05")
        #expect(VideoMetadata.formatTime(3661) == "1:01:01")
        #expect(VideoMetadata.formatTime(-5) == "00:00")

        let hwMeta = VideoMetadata(
            fileURL: URL(fileURLWithPath: "/tmp/movie.mkv"),
            fileName: "movie.mkv",
            fileSizeBytes: 1024 * 1024,
            duration: 120,
            width: 3840,
            height: 2160,
            fps: 59.94,
            videoCodec: "hevc",
            audioCodec: "flac",
            hwdecCurrent: "videotoolbox"
        )
        #expect(hwMeta.dimensionsLabel == "3840 × 2160")
        #expect(hwMeta.fpsLabel == "59.94 fps")
        #expect(hwMeta.isHardwareDecoded)

        let swMeta = VideoMetadata(
            fileURL: URL(fileURLWithPath: "/tmp/old.avi"),
            fileName: "old.avi",
            hwdecCurrent: "no"
        )
        #expect(!swMeta.isHardwareDecoded)
    }

    @Test @MainActor func mockBackendExercisesPlaybackControlsAndTracks() throws {
        let engine = MockVideoEngineBackend()
        try engine.load(url: URL(fileURLWithPath: "/tmp/sample.mkv"))
        #expect(engine.snapshot.state == .playing)
        #expect(engine.snapshot.duration == 120)

        engine.seek(to: 45)
        #expect(engine.snapshot.elapsedLabel == "00:45")
        #expect(engine.snapshot.remainingLabel == "-01:15")

        engine.seek(by: 15)
        #expect(engine.snapshot.progress == 0.5)

        engine.togglePlayPause()
        #expect(engine.snapshot.state == .paused)

        engine.setVolume(200)
        #expect(engine.snapshot.volume == 150)
        engine.toggleMute()
        #expect(engine.snapshot.isMuted)

        engine.setSpeed(1.5)
        #expect(engine.snapshot.playbackSpeed == 1.5)
        engine.setLoop(true)
        #expect(engine.snapshot.isLooping)

        engine.selectAudioTrack(id: 2)
        #expect(engine.snapshot.audioTracks.first(where: { $0.id == 2 })?.isSelected == true)

        try engine.addExternalSubtitle(url: URL(fileURLWithPath: "/tmp/extra.vtt"))
        #expect(engine.snapshot.subtitleTracks.count == 2)
        #expect(engine.snapshot.subtitleTracks.last?.isExternal == true)

        #expect(throws: VideoPlayerError.self) {
            try engine.load(url: URL(fileURLWithPath: "/tmp/notes.txt"))
        }

        engine.stop()
        #expect(engine.snapshot == .empty)
    }

    @Test @MainActor func mockBackendExercisesQuickSettingsControls() throws {
        let engine = MockVideoEngineBackend()
        try engine.load(url: URL(fileURLWithPath: "/tmp/sample.mkv"))

        #expect(engine.snapshot.videoTracks.first?.displayName == "#1  hevc, 1920×1080, 30.00fps (Default)")
        engine.selectVideoTrack(id: nil)
        #expect(engine.snapshot.videoTracks.allSatisfy { !$0.isSelected })

        engine.setAspectRatio("21:9")
        #expect(engine.snapshot.aspectRatio == "21:9")
        engine.setCrop("16:9")
        #expect(engine.snapshot.cropRatio == "16:9")
        engine.setRotation(90)
        #expect(engine.snapshot.rotationDegrees == 90)
        engine.setSpeed(8.0)
        #expect(engine.snapshot.playbackSpeed == 8.0)

        engine.setHardwareDecoding(false)
        engine.setDeinterlace(true)
        engine.setHDRToneMapping(false)
        #expect(!engine.snapshot.isHardwareDecodingEnabled)
        #expect(engine.snapshot.isDeinterlaceEnabled)
        #expect(!engine.snapshot.isHDRToneMappingEnabled)

        engine.setBrightness(15)
        engine.setContrast(-10)
        engine.setSaturation(25)
        engine.setGamma(5)
        engine.setHue(-20)
        #expect(!engine.snapshot.equalizer.isDefault)
        engine.resetEqualizer()
        #expect(engine.snapshot.equalizer.isDefault)

        engine.setAudioDelay(0.25)
        engine.setAudioPitchCorrection(false)
        #expect(engine.snapshot.audioDelay == 0.25)
        #expect(!engine.snapshot.isAudioPitchCorrectionEnabled)

        engine.setSubtitlesVisible(false)
        engine.setSubtitleDelay(-0.5)
        engine.setSubtitleScale(1.4)
        engine.setSubtitlePosition(85)
        #expect(!engine.snapshot.areSubtitlesVisible)
        #expect(engine.snapshot.subtitleDelay == -0.5)
        #expect(engine.snapshot.subtitleScale == 1.4)
        #expect(engine.snapshot.subtitlePosition == 85)
    }

    @Test @MainActor func libMPVEngineInitializesAndTearsDownCleanlyWhenInstalled() throws {
        guard FileManager.default.fileExists(atPath: "/opt/homebrew/lib/libmpv.2.dylib") else {
            return
        }
        let engine = try LibMPVEngine()
        #expect(engine.clientAPIVersion.hasPrefix("2."))
        engine.setVolume(80)
        #expect(engine.snapshot.volume == 80)
        engine.setLoop(true)
        #expect(engine.snapshot.isLooping)
        engine.teardown()
    }
}
