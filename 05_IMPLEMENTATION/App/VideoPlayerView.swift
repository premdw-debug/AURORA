//
//  VideoPlayerView.swift
//  AURORA
//
//  AURORA cinema player: an edge-to-edge video stage, one floating control deck,
//  spatial HUDs and a single trailing drawer (Adjustments / Up Next).
//
//  Redraw rule: only `SnapshotBridge` observes `container.videoSnapshot`. It copies
//  the values into `PlayerModel`, property by property and only when they change,
//  so a time tick redraws the timeline and nothing else.
//

import AppKit
import AuroraDesignSystem
import AVFoundation
import MediaVideoEngine
import SwiftUI

// MARK: - Style

private enum Aurora {
    static let mint = Color(red: 0.36, green: 0.93, blue: 0.76)
    static let violet = Color(red: 0.56, green: 0.50, blue: 0.98)
    static let ribbon = LinearGradient(colors: [mint, Color(red: 0.34, green: 0.74, blue: 0.98), violet],
                                       startPoint: .leading, endPoint: .trailing)
    static let surface = Color(red: 0.055, green: 0.062, blue: 0.078)
    /// Fixed, so dragging can be bounded and the top-right pill can sit below a Top bar.
    static let deckHeight: CGFloat = 62
    /// Gap under the Floating deck. The drag bounds and preview direction depend on it.
    static let floatingInset: CGFloat = 14
    /// Shared by the glass, its rim and the drag hit area.
    static let deckShape = Capsule(style: .continuous)
    /// Specular hairline: bright on top, fading toward the bottom.
    static let rim = AppleTVGlassSurface<Capsule>.rim
    /// Keep narrow layouts compact, with a longer seek track on larger displays.
    static func deckWidth(in free: CGFloat) -> CGFloat { max(300, min(520, free - 32)) }
    static let drawerMotion = Animation.snappy(duration: 0.2, extraBounce: 0)
    static let chromeMotion = Animation.easeOut(duration: 0.22)

    static func drawerWidth(_ stored: Double, in total: CGFloat) -> CGFloat {
        min(max(CGFloat(stored), 300), max(300, min(460, total * 0.5)))
    }
}

private enum Keys {
    // The first three keep their old names so saved preferences survive the redesign.
    static let autoPlayNext = "aurora.iina.autoPlayNext"
    static let volume = "aurora.iina.volume"
    static let speed = "aurora.iina.speed"
    static let lockAspect = "aurora.iina.lockAspect"
    static let drawerWidth = "aurora.player.drawerWidth"
    static let drawerTab = "aurora.player.drawerTab"
    static let oscMode = "aurora.player.oscMode"
    static let oscX = "aurora.player.oscOffsetX"
    static let oscY = "aurora.player.oscOffsetY"
}

/// Where the on-screen controller sits. It only ever overlays the video.
private enum OSCMode: String, CaseIterable {
    case floating = "Floating", top = "Top", bottom = "Bottom"
}
private enum DrawerTab: String, CaseIterable { case adjustments = "Adjustments", upNext = "Up Next" }
private enum AdjustmentSection: String, CaseIterable { case video = "Video", audio = "Audio", subtitles = "Subtitles" }
private enum UpNextSection: String, CaseIterable { case queue = "Queue", chapters = "Chapters" }

private func formatSpeed(_ speed: Double) -> String {
    abs(speed.rounded() - speed) < 0.005 ? String(Int(speed.rounded())) : String(format: "%.2f", speed)
}

// MARK: - Snapshot model

private struct TrackRow: Identifiable, Equatable {
    let id: Int
    let name: String
    let isSelected: Bool
}

private struct EqualizerValues: Equatable {
    var brightness = 0.0, contrast = 0.0, saturation = 0.0, gamma = 0.0, hue = 0.0
}

private struct PlayerSnapshot: Equatable {
    var state: VideoPlaybackState
    var timePos, duration, volume, speed, audioDelay, subtitleDelay, subtitleScale: Double
    var isMuted, isLooping, subtitlesVisible, hardwareDecoding, deinterlace, hdrToneMapping, pitchCorrection: Bool
    var subtitlePosition, rotation, width, height: Int
    var aspectRatio, cropRatio, fileName, info: String
    var equalizer: EqualizerValues
    var videoTracks, audioTracks, subtitleTracks: [TrackRow]

    init(_ s: VideoPlaybackSnapshot) {
        state = s.state
        timePos = s.timePos
        duration = s.duration
        volume = s.volume
        speed = s.playbackSpeed
        audioDelay = s.audioDelay
        subtitleDelay = s.subtitleDelay
        subtitleScale = s.subtitleScale
        isMuted = s.isMuted
        isLooping = s.isLooping
        subtitlesVisible = s.areSubtitlesVisible
        hardwareDecoding = s.isHardwareDecodingEnabled
        deinterlace = s.isDeinterlaceEnabled
        hdrToneMapping = s.isHDRToneMappingEnabled
        pitchCorrection = s.isAudioPitchCorrectionEnabled
        subtitlePosition = s.subtitlePosition
        rotation = s.rotationDegrees
        aspectRatio = s.aspectRatio
        cropRatio = s.cropRatio
        width = s.metadata?.width ?? 0
        height = s.metadata?.height ?? 0
        fileName = s.metadata?.fileName ?? ""
        if let meta = s.metadata {
            var parts = [meta.dimensionsLabel]
            if meta.fps > 0 { parts.append(meta.fpsLabel) }
            if meta.isHardwareDecoded { parts.append("HW") }
            info = parts.joined(separator: " · ")
        } else {
            info = ""
        }
        equalizer = EqualizerValues(brightness: s.equalizer.brightness, contrast: s.equalizer.contrast,
                                    saturation: s.equalizer.saturation, gamma: s.equalizer.gamma, hue: s.equalizer.hue)
        videoTracks = s.videoTracks.map { TrackRow(id: $0.id, name: $0.displayName, isSelected: $0.isSelected) }
        audioTracks = s.audioTracks.map { TrackRow(id: $0.id, name: $0.displayName, isSelected: $0.isSelected) }
        subtitleTracks = s.subtitleTracks.map { TrackRow(id: $0.id, name: $0.displayName, isSelected: $0.isSelected) }
    }
}

@MainActor
@Observable
private final class PlayerModel {
    var state: VideoPlaybackState = .idle
    var timePos = 0.0
    var duration = 0.0
    var volume = 100.0
    var speed = 1.0
    var audioDelay = 0.0
    var subtitleDelay = 0.0
    var subtitleScale = 1.0
    var isMuted = false
    var isLooping = false
    var subtitlesVisible = true
    var hardwareDecoding = true
    var deinterlace = false
    var hdrToneMapping = true
    var pitchCorrection = true
    var subtitlePosition = 100
    var rotation = 0
    var width = 0
    var height = 0
    var aspectRatio = "-1"
    var cropRatio = ""
    var fileName = ""
    var info = ""
    var equalizer = EqualizerValues()
    var videoTracks: [TrackRow] = []
    var audioTracks: [TrackRow] = []
    var subtitleTracks: [TrackRow] = []
    var chapters: [VideoChapter] = [] { didSet { updateChapter() } }
    private(set) var currentChapterID: Int?

    private func assign<T: Equatable>(_ path: ReferenceWritableKeyPath<PlayerModel, T>, _ value: T) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    func apply(_ s: PlayerSnapshot) {
        assign(\.state, s.state)
        assign(\.timePos, s.timePos)
        assign(\.duration, s.duration)
        assign(\.volume, s.volume)
        assign(\.speed, s.speed)
        assign(\.audioDelay, s.audioDelay)
        assign(\.subtitleDelay, s.subtitleDelay)
        assign(\.subtitleScale, s.subtitleScale)
        assign(\.isMuted, s.isMuted)
        assign(\.isLooping, s.isLooping)
        assign(\.subtitlesVisible, s.subtitlesVisible)
        assign(\.hardwareDecoding, s.hardwareDecoding)
        assign(\.deinterlace, s.deinterlace)
        assign(\.hdrToneMapping, s.hdrToneMapping)
        assign(\.pitchCorrection, s.pitchCorrection)
        assign(\.subtitlePosition, s.subtitlePosition)
        assign(\.rotation, s.rotation)
        assign(\.width, s.width)
        assign(\.height, s.height)
        assign(\.aspectRatio, s.aspectRatio)
        assign(\.cropRatio, s.cropRatio)
        assign(\.fileName, s.fileName)
        assign(\.info, s.info)
        assign(\.equalizer, s.equalizer)
        assign(\.videoTracks, s.videoTracks)
        assign(\.audioTracks, s.audioTracks)
        assign(\.subtitleTracks, s.subtitleTracks)
        updateChapter()
    }

    private func updateChapter() {
        let id = chapters.last { $0.time <= timePos + 0.25 }?.id
        assign(\.currentChapterID, id)
    }
}

// MARK: - Queue

private struct PlaylistEntry: Identifiable {
    let url: URL
    let name: String
    let item: MediaLibraryItem?
    var id: URL { url }
}

@MainActor
@Observable
private final class PlaylistModel {
    var customOrder: [URL]?
    var removed: Set<URL> = []
    var isShuffled = false
    var repeatAll = false
    var sortAscending = false

    var isUnmodified: Bool { customOrder == nil && removed.isEmpty }

    func queue(_ container: AppContainer) -> [PlaylistEntry] {
        let active = container.activeVideoURL?.standardizedFileURL
        let library = container.activeQueueItems
            .filter { $0.kind == .video }
            .map { PlaylistEntry(url: $0.url, name: $0.fileName, item: $0) }
        if library.contains(where: { $0.url == active }) { return library }
        var urls = container.videoURLs.map(\.standardizedFileURL).filter { !container.isProtectedLibraryURL($0) }
        if let active, !container.isProtectedLibraryURL(active), !urls.contains(active) { urls.insert(active, at: 0) }
        return urls.map { PlaylistEntry(url: $0, name: $0.lastPathComponent, item: nil) }
    }

    func entries(_ container: AppContainer) -> [PlaylistEntry] {
        let active = container.activeVideoURL?.standardizedFileURL
        let visible = queue(container).filter { !removed.contains($0.url) || $0.url == active }
        guard let customOrder else { return visible }
        let rank = Dictionary(customOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return visible.sorted { rank[$0.url, default: .max] < rank[$1.url, default: .max] }
    }
}

// MARK: - System display brightness

/// Built-in and Apple displays, through DisplayServices resolved at run time (no linker dependency).
/// Every call is a no-op when the symbols are missing or the display refuses.
@MainActor
private enum DisplayBrightness {
    private typealias Getter = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias Setter = @convention(c) (UInt32, Float) -> Int32

    private static let functions: (get: Getter, set: Setter)? = {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let handle = dlopen(path, RTLD_NOW),
              let get = dlsym(handle, "DisplayServicesGetBrightness"),
              let set = dlsym(handle, "DisplayServicesSetBrightness")
        else { return nil }
        return (unsafeBitCast(get, to: Getter.self), unsafeBitCast(set, to: Setter.self))
    }()

    private static var displayID: UInt32 {
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number?.uint32Value ?? CGMainDisplayID()
    }

    static func read() -> Double? {
        guard let functions else { return nil }
        var value: Float = 0
        guard functions.get(displayID, &value) == 0 else { return nil }
        return Double(min(max(value, 0), 1))
    }

    /// Returns the applied value, or nil when this display cannot be adjusted.
    static func write(_ value: Double) -> Double? {
        guard let functions, read() != nil else { return nil }
        let clamped = min(max(value, 0), 1)
        guard functions.set(displayID, Float(clamped)) == 0 else { return nil }
        return clamped
    }
}

// MARK: - Session (actions, chrome visibility, keyboard)

@MainActor
@Observable
private final class PlayerSession {
    let container: AppContainer
    let model = PlayerModel()
    let playlist = PlaylistModel()
    let hud = FeedbackHUDController()

    var drawerOpen = false
    /// Remembered across videos so the single drawer button reopens the last-used tab.
    var drawerTab = DrawerTab(rawValue: UserDefaults.standard.string(forKey: Keys.drawerTab) ?? "") ?? .adjustments {
        didSet { UserDefaults.standard.set(drawerTab.rawValue, forKey: Keys.drawerTab) }
    }
    var adjustmentSection: AdjustmentSection = .video
    var upNextSection: UpNextSection = .queue

    private(set) var chromeVisible = true
    var isFullScreen = false
    var scrubTime: Double?
    var loopStart: Double?
    var loopEnd: Double?

    func clearSegment() {
        if loopStart != nil { container.videoEngine?.clearSegmentLoop() }
        loopStart = nil
        loopEnd = nil
    }
    private(set) var systemBrightness = 0.5

    @ObservationIgnored var isHoveringDeck = false { didSet { isHoveringDeck ? reveal() : scheduleHide() } }
    @ObservationIgnored var isHoveringTopBar = false { didSet { isHoveringTopBar ? reveal() : scheduleHide() } }
    @ObservationIgnored var isHoveringEdge = false { didSet { isHoveringEdge ? reveal() : scheduleHide() } }
    @ObservationIgnored var isMenuTracking = false { didSet { isMenuTracking ? reveal() : scheduleHide() } }
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var lastPoke: CFAbsoluteTime = 0
    @ObservationIgnored private var lastSeekPress: CFAbsoluteTime = 0

    init(container: AppContainer) { self.container = container }

    private var engine: LibMPVEngine? { container.videoEngine }
    /// Read only inside actions, never from a view body.
    private var live: VideoPlaybackSnapshot { container.videoSnapshot }

    // MARK: Chrome

    func poke() {
        let now = CFAbsoluteTimeGetCurrent()
        guard !chromeVisible || now - lastPoke > 0.4 else { return }
        lastPoke = now
        reveal()
        scheduleHide()
    }

    func reveal() {
        hideTask?.cancel()
        if !chromeVisible { chromeVisible = true }
    }

    private var isPinned: Bool { drawerOpen || isHoveringDeck || isHoveringTopBar
        || isHoveringEdge || isMenuTracking || scrubTime != nil }

    func scheduleHide() {
        hideTask?.cancel()
        let delay = UserDefaults.standard.object(forKey: "aurora.controls.delay") as? Int ?? 3
        guard delay > 0, !isPinned, live.state == .playing else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, !self.isPinned, self.live.state == .playing else { return }
            self.chromeVisible = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    func cancelTasks() { hideTask?.cancel() }

    private func toggleChrome() {
        hideTask?.cancel()
        chromeVisible.toggle()
    }

    // MARK: Drawer

    func toggleDrawer(_ tab: DrawerTab) {
        if drawerOpen, drawerTab == tab {
            closeDrawer()
        } else {
            drawerTab = tab
            drawerOpen = true
            reveal()
        }
    }

    /// The top-right button: close, or reopen on the last-used tab.
    func toggleDrawer() { toggleDrawer(drawerTab) }

    func closeDrawer() {
        guard drawerOpen else { return }
        drawerOpen = false
        // Hand the keyboard back if a custom ratio field had focus.
        NSApp.keyWindow?.makeFirstResponder(nil)
        scheduleHide()
    }

    // MARK: Transport

    func togglePlayPause() {
        guard let engine else { return }
        let willPlay = live.state != .playing
        engine.togglePlayPause()
        hud.show(symbol: willPlay ? "play.fill" : "pause.fill", text: willPlay ? "Play" : "Pause",
                 style: .topTransport)
    }

    func seek(by delta: Double) {
        guard let engine else { return }
        lastSeekPress = CFAbsoluteTimeGetCurrent()
        poke()
        engine.seek(by: delta)
        hud.showSeek(by: delta)
    }

    func seek(to time: Double) { engine?.seek(to: time) }

    func canStep(_ delta: Int) -> Bool {
        if playlist.isUnmodified, container.currentQueueIndex != nil {
            return delta < 0 ? container.canStepVideoBackward : container.canStepVideoForward
        }
        let entries = playlist.entries(container)
        let active = container.activeVideoURL?.standardizedFileURL
        guard let index = entries.firstIndex(where: { $0.url == active }) else { return false }
        return entries.indices.contains(index + delta)
    }

    func step(by delta: Int) {
        poke()
        if playlist.isUnmodified, container.currentQueueIndex != nil {
            container.stepMedia(by: delta)
            return
        }
        let entries = playlist.entries(container)
        let active = container.activeVideoURL?.standardizedFileURL
        guard let index = entries.firstIndex(where: { $0.url == active }),
              entries.indices.contains(index + delta) else { return }
        open(entries[index + delta])
    }

    func open(_ entry: PlaylistEntry) {
        if let item = entry.item {
            container.openMediaItem(item)
        } else {
            container.openVideo(url: entry.url)
        }
    }

    func playbackEnded() {
        let autoNext = UserDefaults.standard.object(forKey: Keys.autoPlayNext) as? Bool ?? true
        guard !live.isLooping, autoNext || playlist.repeatAll || playlist.isShuffled else { return }
        let entries = playlist.entries(container)
        let active = container.activeVideoURL?.standardizedFileURL
        guard let index = entries.firstIndex(where: { $0.url == active }) else { return }
        if index + 1 < entries.count {
            open(entries[index + 1])
        } else if playlist.repeatAll {
            if entries.count == 1 {
                engine?.seek(to: 0)
                engine?.play()
            } else {
                open(entries[0])
            }
        }
    }

    func toggleFullScreen() { NSApp.keyWindow?.toggleFullScreen(nil) }

    // MARK: Loop, speed, subtitles

    func setLoop(_ enabled: Bool) {
        engine?.setLoop(enabled)
        if enabled { playlist.repeatAll = false }
        hud.show(symbol: "repeat.1", text: enabled ? "Loop File" : "Loop Off")
    }

    func cycleRepeat() {
        if live.isLooping {
            engine?.setLoop(false)
            playlist.repeatAll = true
            hud.show(symbol: "repeat", text: "Loop Queue")
        } else if playlist.repeatAll {
            playlist.repeatAll = false
            hud.show(symbol: "repeat", text: "Loop Off")
        } else {
            setLoop(true)
        }
    }

    func setSpeed(_ speed: Double, announce: Bool = true) {
        let clamped = min(max(speed, 0.25), 16)
        engine?.setSpeed(clamped)
        if announce { hud.show(symbol: "gauge.with.dots.needle.67percent", text: "\(formatSpeed(clamped))×") }
    }

    func nudgeSpeed(_ delta: Double) {
        let current = live.playbackSpeed
        let step = current >= 4 ? delta * 4 : (current >= 2 ? delta * 2 : delta)
        setSpeed(((current + step) * 4).rounded() / 4)
    }

    /// Quarter turns; positive is clockwise.
    func rotate(by degrees: Int) {
        guard let engine else { return }
        poke()
        engine.setRotation(live.rotationDegrees + degrees)
        let now = live.rotationDegrees
        hud.show(symbol: degrees > 0 ? "rotate.right" : "rotate.left", text: now == 0 ? "Rotation Off" : "\(now)°")
    }

    private func toggleSubtitles() {
        let visible = !live.areSubtitlesVisible
        engine?.setSubtitlesVisible(visible)
        hud.show(symbol: "captions.bubble", text: visible ? "Subtitles On" : "Subtitles Off")
    }

    private func nudgeSubtitleDelay(_ delta: Double?) {
        let next = delta.map { live.subtitleDelay + $0 } ?? 0
        engine?.setSubtitleDelay(next)
        hud.show(symbol: "captions.bubble", text: String(format: "Delay %+.1fs", next))
    }

    // MARK: Levels

    /// Silent: used by the level bar itself, whose hover/drag hold must not be restarted.
    func setVolume(_ volume: Double) {
        engine?.setVolume(min(max(volume, 0), 150))
    }

    /// Deck and Adjustments sliders: shows the bar only if the value really changes.
    func changeVolume(to volume: Double) {
        let clamped = min(max(volume, 0), 150)
        guard abs(clamped - live.volume) > 0.05 else { return }
        setVolume(clamped)
        hud.showLevel(.volume)
    }

    func adjustVolume(_ delta: Double) {
        setVolume(live.volume + delta)
        hud.showLevel(.volume)
    }

    func toggleMute() {
        engine?.toggleMute()
        hud.showLevel(.volume)
    }

    /// Reads the live value first so hardware brightness keys stay in sync.
    @discardableResult
    func syncBrightness() -> Bool {
        guard let value = DisplayBrightness.read() else { return false }
        systemBrightness = value
        return true
    }

    func setBrightness(_ value: Double) {
        if let applied = DisplayBrightness.write(value) { systemBrightness = applied }
    }

    func adjustBrightness(_ steps: Double) {
        guard syncBrightness() else { return }
        setBrightness(systemBrightness + steps / 16)
        hud.showLevel(.brightness)
    }

    // MARK: Keyboard

    func handleKey(_ event: NSEvent) -> Bool {
        guard container.activeMediaKind == .video else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // A held seek key repeats faster than video can follow.
        if event.isARepeat, flags.isEmpty || flags == .shift,
           [123, 124].contains(event.keyCode) || key == "j" || key == "l",
           CFAbsoluteTimeGetCurrent() - lastSeekPress < 0.15 {
            return true
        }

        switch event.keyCode {
        case 122, 120: // F1, F2 (delivered only when they act as standard function keys)
            guard flags.isEmpty else { return false }
            adjustBrightness(event.keyCode == 120 ? 1 : -1)
            return true
        case 53: // Escape
            guard flags.isEmpty else { return false }
            if drawerOpen {
                closeDrawer()
            } else if container.isViewerExpanded {
                container.toggleViewerExpanded()
            } else if isFullScreen {
                toggleFullScreen()
            } else {
                container.returnToGrid()
            }
            return true
        case 49: // Space
            guard flags.isEmpty else { return false }
            guard !event.isARepeat else { return true }
            poke()
            togglePlayPause()
            return true
        case 123, 124: // Left, Right
            let sign = event.keyCode == 124 ? 1.0 : -1.0
            if flags == .command {
                step(by: Int(sign))
            } else if flags == .shift {
                seek(by: 15 * sign)
            } else if flags.isEmpty {
                seek(by: 5 * sign)
            } else {
                return false
            }
            return true
        case 126, 125: // Up, Down
            let sign = event.keyCode == 126 ? 1.0 : -1.0
            if flags == .option {
                adjustBrightness(sign)
            } else if flags.isEmpty {
                adjustVolume(5 * sign)
            } else {
                return false
            }
            return true
        case 116, 121: // Page Up, Page Down
            step(by: event.keyCode == 116 ? -1 : 1)
            return true
        default:
            break
        }

        if flags == .command, key == "r" { rotate(by: -90); return true }
        if flags == [.command, .option], key == "r" { rotate(by: 90); return true }
        if flags == .command, key == "i" { toggleDrawer(.adjustments); return true }
        if flags == [.command, .option], key == "s" { toggleDrawer(.adjustments); return true }
        if flags == [.command, .shift] || flags == [.command, .option], key == "p" {
            toggleDrawer(.upNext)
            return true
        }
        if flags == .option, key == "0" {
            engine?.setBrightness(0)
            hud.show(symbol: "sun.max", text: "Video Brightness 0")
            return true
        }
        if flags == .command {
            switch key {
            case "[": setSpeed(live.playbackSpeed * 0.5)
            case "]": setSpeed(live.playbackSpeed * 2)
            case "\\": setSpeed(1)
            default: return false
            }
            return true
        }
        guard flags.isEmpty else { return false }

        switch key {
        case "g": toggleDrawer(.adjustments)
        case "v": toggleSubtitles()
        case "k": togglePlayPause()
        case "j": seek(by: -5)
        case "l": seek(by: 5)
        case "n": step(by: 1)
        case "p": step(by: -1)
        case "m": toggleMute()
        case "f": container.toggleViewerExpanded()
        case "r": setLoop(!live.isLooping)
        case "[": nudgeSpeed(-0.25)
        case "]": nudgeSpeed(0.25)
        case "z": nudgeSubtitleDelay(-0.5)
        case "x": nudgeSubtitleDelay(0.5)
        case "c": nudgeSubtitleDelay(nil)
        case "o":
            hud.show(symbol: "clock",
                     text: "\(VideoMetadata.formatTime(live.timePos)) / \(VideoMetadata.formatTime(live.duration))")
        case "h": toggleChrome()
        default: return false
        }
        return true
    }
}

// MARK: - Player

struct VideoPlayerView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var container: AppContainer
    @AppStorage("aurora.controls.delay") private var controlsDelay = 3
    @State private var session: PlayerSession
    @State private var keyMonitor = WindowKeyMonitor()
    @State private var expandedForFullScreen = false

    init(container: AppContainer) {
        self.container = container
        _session = State(initialValue: PlayerSession(container: container))
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                Color.black
                // Never padded or animated: resizing a CAOpenGLLayer reallocates its drawable.
                VideoStage(session: session)
                    .transaction { $0.animation = nil }
                if !container.isMiniPlayerPresented {
                    ChromeLayer(session: session, size: size)
                    EdgeChevrons(session: session, totalWidth: size.width)
                    DrawerView(session: session, totalWidth: size.width)
                }
                // Outside the check above so Mini Player can be exited from the same button.
                TopRightControls(session: session, totalWidth: size.width)
            }
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    session.poke()
                case .ended:
                    session.scheduleHide()
                }
            }
        }
        .background(Color.black)
        .background(SnapshotBridge(session: session))
        .modifier(FilmstripInset(container: container))
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .onChange(of: controlsDelay) { _, _ in
            session.reveal()
            session.scheduleHide()
        }
        .onChange(of: container.activeVideoURL) { _, _ in
            session.scrubTime = nil
            session.clearSegment()
        }
        .modifier(PlayerWindowModifier(session: session))
        .environment(\.colorScheme, .dark)
        .tint(Aurora.mint)
        .clipped()
        .toolbar { VideoViewerToolbar(container: container) }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            session.isMenuTracking = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            session.isMenuTracking = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            session.isFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            session.isFullScreen = false
            expandedForFullScreen = false
        }
        .onAppear {
            let defaults = UserDefaults.standard
            // Each set is a synchronous mpv call, so skip the ones that change nothing.
            let volume = defaults.object(forKey: Keys.volume) as? Double ?? 100
            if abs(container.videoSnapshot.volume - volume) > 0.05 { container.videoEngine?.setVolume(volume) }
            let speed = defaults.object(forKey: Keys.speed) as? Double ?? 1
            if abs(container.videoSnapshot.playbackSpeed - speed) > 0.005 { container.videoEngine?.setSpeed(speed) }
            session.isFullScreen = NSApp.keyWindow?.styleMask.contains(.fullScreen) == true
            session.poke()
            // A search field left focused behind the player would swallow every shortcut.
            NSApp.keyWindow?.makeFirstResponder(nil)
            keyMonitor.start { [session] in session.handleKey($0) }
        }
        .onDisappear {
            session.clearSegment()
            session.cancelTasks()
            keyMonitor.stop()
            Task { await DurationStore.shared.flush() }
        }
    }
}

/// The only view that observes the high-frequency snapshot.
private struct SnapshotBridge: View {
    let session: PlayerSession

    private struct ChapterKey: Equatable {
        let url: URL?
        let loaded: Bool
    }

    var body: some View {
        let snapshot = PlayerSnapshot(session.container.videoSnapshot)
        let isLoaded = snapshot.duration > 0
        Color.clear
            .onChange(of: snapshot, initial: true) { _, next in session.model.apply(next) }
            .onChange(of: snapshot.state) { _, state in
                switch state {
                case .playing, .loading:
                    session.scheduleHide()
                case .ended:
                    session.reveal()
                    session.playbackEnded()
                default:
                    session.reveal()
                }
            }
            // Persist only; HUDs come from user actions, so file switches stay quiet.
            .onChange(of: snapshot.volume) { _, value in
                if snapshot.state != .idle { UserDefaults.standard.set(value, forKey: Keys.volume) }
            }
            .onChange(of: snapshot.speed) { _, value in
                if snapshot.state != .idle { UserDefaults.standard.set(value, forKey: Keys.speed) }
            }
            .task(id: ChapterKey(url: session.container.activeVideoURL, loaded: isLoaded)) {
                if !session.model.chapters.isEmpty { session.model.chapters = [] }
                guard isLoaded else { return }
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                session.model.chapters = session.container.videoEngine?.chapters() ?? []
            }
    }
}

private struct PlayerWindowModifier: ViewModifier {
    let session: PlayerSession
    @AppStorage(Keys.lockAspect) private var lockAspect = true

    func body(content: Content) -> some View {
        content
            .navigationTitle(session.model.fileName)
            .navigationSubtitle(subtitle)
            .background(WindowAspectLock(ratio: ratio))
    }

    private var ratio: CGSize? {
        let model = session.model
        guard lockAspect, session.container.isViewerExpanded, model.width > 0, model.height > 0 else { return nil }
        let turned = model.rotation % 180 != 0
        return CGSize(width: turned ? model.height : model.width, height: turned ? model.width : model.height)
    }

    private var subtitle: String {
        let container = session.container
        var parts: [String] = []
        if let index = container.currentQueueIndex, container.activeQueueItems.count > 1,
           container.activeQueueItems.indices.contains(index),
           container.activeQueueItems[index].url == container.activeVideoURL {
            parts.append("\(index + 1) of \(container.activeQueueItems.count)")
        }
        if !session.model.info.isEmpty { parts.append(session.model.info) }
        if session.model.isLooping { parts.append("Loop") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Video stage

private struct VideoStage: View {
    let session: PlayerSession

    var body: some View {
        let container = session.container
        if let engine = container.videoEngine {
            ZStack {
                VideoSurfaceRepresentable(engine: engine, isDetachedToMiniPlayer: container.isMiniPlayerPresented)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        session.poke()
                        let clicks = NSApp.currentEvent?.clickCount ?? 1
                        if clicks == 1 {
                            session.togglePlayPause()
                        } else if clicks == 2 {
                            // Undo the first click's toggle, then toggle expanded video player.
                            session.togglePlayPause()
                            container.toggleViewerExpanded()
                        }
                    }

                if container.isMiniPlayerPresented {
                    VStack(spacing: AuroraDesignTokens.Spacing.medium) {
                        Image(systemName: "pip.exit").font(.system(size: 36, weight: .light))
                        Text("video.mini_player.active", bundle: .main).font(AuroraDesignTokens.Typography.headline)
                        Button { container.toggleMiniPlayer() } label: {
                            Text("video.mini_player.return", bundle: .main)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .foregroundStyle(.white.opacity(0.9))
                } else if case let .error(message) = session.model.state {
                    AuroraEmptyStateView(
                        systemImage: "exclamationmark.triangle",
                        title: String(localized: "video.error.title", bundle: .main),
                        message: message
                    )
                } else if session.model.state == .loading {
                    DelayedSpinner()
                }
            }
        } else {
            AuroraEmptyStateView(
                systemImage: "film.stack",
                title: String(localized: "video.error.engine_unavailable", bundle: .main),
                message: container.lastErrorMessage ?? String(localized: "empty.videos.message", bundle: .main)
            )
        }
    }
}

// MARK: - Chrome overlay (HUDs + deck)

private struct ChromeLayer: View {
    let session: PlayerSession
    let size: CGSize
    @AppStorage(Keys.drawerWidth) private var storedWidth = 360.0
    @AppStorage(Keys.oscMode) private var mode = OSCMode.floating
    // Where the floating deck was left, measured from bottom centre.
    @AppStorage(Keys.oscX) private var storedX = 0.0
    @AppStorage(Keys.oscY) private var storedY = 0.0
    @State private var dragStart: CGSize?
    @State private var dragOffset: CGSize?

    var body: some View {
        let inset = session.drawerOpen ? Aurora.drawerWidth(storedWidth, in: size.width) : 0
        let isDocked = mode != .floating
        let freeWidth = size.width - inset
        let deckWidth = Aurora.deckWidth(in: freeWidth)
        let position: CGSize = isDocked ? .zero
            : clamped(dragOffset ?? CGSize(width: storedX, height: storedY), deckWidth: deckWidth, freeWidth: freeWidth)
        // Near the top edge, the timeline preview has to open downward.
        let deckTopY = size.height - Aurora.deckHeight - Aurora.floatingInset + position.height
        let nearTop = !isDocked && deckTopY < 160
        // Keep the top HUD clear of a Top-docked deck or a Floating deck dragged near the top.
        let topHUDPadding: CGFloat = mode == .top
            ? Aurora.deckHeight + 20
            : (!isDocked && deckTopY < 64 ? max(16, deckTopY + Aurora.deckHeight + 12) : 16)

        ZStack {
            HUDLayer(session: session, topPadding: topHUDPadding)
                .padding(.trailing, inset)

            VStack(spacing: 0) {
                if mode != .top { Spacer(minLength: 0) }
                ControlDeck(session: session, width: deckWidth, mode: mode, previewBelow: mode == .top || nearTop)
                    .frame(width: deckWidth)
                    // Empty parts of the bar take the drag; buttons and sliders keep their own.
                    .contentShape(Aurora.deckShape)
                    .gesture(drag(from: position, deckWidth: deckWidth, freeWidth: freeWidth),
                             including: isDocked ? .subviews : .all)
                    .onTapGesture(count: 2) {
                        storedX = 0
                        storedY = 0
                    }
                    .onHover { session.isHoveringDeck = $0 }
                    .padding(.top, mode == .top ? 8 : 0)
                    .padding(.bottom, mode == .floating ? Aurora.floatingInset : (mode == .bottom ? 8 : 0))
                if mode == .top { Spacer(minLength: 0) }
            }
            .frame(maxWidth: .infinity)
            // Width snaps once; only the offset slides.
            .animation(nil, value: deckWidth)
            .offset(x: -inset / 2 + position.width, y: position.height)
            .animation(Aurora.drawerMotion, value: session.drawerOpen)
            .opacity(session.chromeVisible ? 1 : 0)
            .allowsHitTesting(session.chromeVisible)
            .accessibilityHidden(!session.chromeVisible)
            .animation(Aurora.chromeMotion, value: session.chromeVisible)
        }
    }

    /// Keeps the whole deck on screen, also after the window or drawer changes size.
    private func clamped(_ offset: CGSize, deckWidth: CGFloat, freeWidth: CGFloat) -> CGSize {
        let sideRoom = max(0, (freeWidth - deckWidth) / 2 - 8)
        let upRoom = max(0, size.height - Aurora.deckHeight - Aurora.floatingInset - 8)
        return CGSize(width: min(max(offset.width, -sideRoom), sideRoom),
                      height: min(max(offset.height, -upRoom), Aurora.floatingInset - 8))
    }

    private func drag(from position: CGSize, deckWidth: CGFloat, freeWidth: CGFloat) -> some Gesture {
        // Global space, because the view being dragged moves under the pointer.
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { value in
                let start = dragStart ?? position
                dragStart = start
                dragOffset = clamped(CGSize(width: start.width + value.translation.width,
                                            height: start.height + value.translation.height),
                                     deckWidth: deckWidth, freeWidth: freeWidth)
            }
            .onEnded { _ in
                if let dragOffset {
                    storedX = dragOffset.width
                    storedY = dragOffset.height
                }
                dragStart = nil
                dragOffset = nil
                session.scheduleHide()
            }
    }
}

/// Previous / Next video on the canvas edges. Only offset and opacity animate.
private struct EdgeChevrons: View {
    let session: PlayerSession
    let totalWidth: CGFloat
    @AppStorage(Keys.drawerWidth) private var storedWidth = 360.0

    var body: some View {
        let inset = session.drawerOpen ? Aurora.drawerWidth(storedWidth, in: totalWidth) : 0

        HStack {
            EdgeStepButton(session: session, delta: -1)
            Spacer()
            EdgeStepButton(session: session, delta: 1)
                .offset(x: -inset)
                .animation(Aurora.drawerMotion, value: session.drawerOpen)
        }
        // Inboard of the brightness and volume bars, which use the outer 64 points.
        .padding(.horizontal, 72)
        .opacity(session.chromeVisible ? 1 : 0)
        .allowsHitTesting(session.chromeVisible)
        .accessibilityHidden(!session.chromeVisible)
        .animation(Aurora.chromeMotion, value: session.chromeVisible)
    }
}

/// Its own view, so showing or hiding the chrome does not re-check the queue.
private struct EdgeStepButton: View {
    let session: PlayerSession
    let delta: Int

    var body: some View {
        ZStack {
            if session.canStep(delta) {
                AppleTVEdgeChevron(systemImage: delta < 0 ? "chevron.left" : "chevron.right",
                                   helpText: delta < 0 ? "Previous video (⌘←)" : "Next video (⌘→)") {
                    session.step(by: delta)
                }
                .onHover { session.isHoveringEdge = $0 }
                // A removed button reports no hover exit, which would keep the controls pinned.
                .onDisappear { session.isHoveringEdge = false }
            }
        }
        .frame(width: 40, height: 40)
    }
}

/// Mini Player, Full Screen and Drawer. A flat fill (no blur) keeps it cheap over live video.
private struct TopRightControls: View {
    let session: PlayerSession
    let totalWidth: CGFloat
    @AppStorage(Keys.drawerWidth) private var storedWidth = 360.0
    @AppStorage(Keys.oscMode) private var mode = OSCMode.floating

    var body: some View {
        let container = session.container
        let isMini = container.isMiniPlayerPresented
        let inset = session.drawerOpen && !isMini ? Aurora.drawerWidth(storedWidth, in: totalWidth) : 0

        // The pill moves down only when a Top bar is wide enough to reach it.
        let free = totalWidth - inset
        let collides = mode == .top && !isMini && (free - Aurora.deckWidth(in: free)) / 2 < 126

        HStack(spacing: 2) {
            button(isMini ? "pip.exit" : "pip.enter", "Mini Player") { container.toggleMiniPlayer() }
            button(container.isViewerExpanded ? "arrow.down.right.and.arrow.up.left"
                                              : "arrow.up.left.and.arrow.down.right",
                   container.isViewerExpanded ? "Exit Video Full Screen (F)" : "Video Full Screen (F)") {
                container.toggleViewerExpanded()
            }
            if !isMini {
                button("sidebar.right", "Adjustments and Up Next", active: session.drawerOpen) {
                    session.toggleDrawer()
                }
            }
        }
        .padding(3)
        .background {
            Capsule().fill(Aurora.surface.opacity(0.72))
                .overlay(Capsule().strokeBorder(Aurora.rim, lineWidth: 0.6))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        }
        .onHover { session.isHoveringTopBar = $0 }
        .padding(.top, collides ? Aurora.deckHeight + 18 : 14)
        .padding(.trailing, 16)
        .offset(x: -inset)
        .animation(Aurora.drawerMotion, value: session.drawerOpen)
        .opacity(session.chromeVisible ? 1 : 0)
        .allowsHitTesting(session.chromeVisible)
        .accessibilityHidden(!session.chromeVisible)
        .animation(Aurora.chromeMotion, value: session.chromeVisible)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    private func button(_ symbol: String, _ help: LocalizedStringKey, active: Bool = false,
                        action: @escaping () -> Void) -> some View {
        AppleTVIconButton(systemImage: symbol, font: .system(size: 12, weight: .semibold), size: 26,
                          isActive: active, helpText: help, action: action)
            .accessibilityLabel(Text(help))
    }
}

private struct HUDLayer: View {
    let session: PlayerSession
    let topPadding: CGFloat

    var body: some View {
        ZStack {
            AppleTVSeekLayer(hud: session.hud)
            CenterHUD(hud: session.hud, topPadding: topPadding)
            LevelLayer(session: session)
        }
    }
}

private struct CenterHUD: View {
    let hud: FeedbackHUDController
    let topPadding: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Scale is anchored at the top, because the transitioning frame fills the stage.
    private var topTransition: AnyTransition {
        reduceMotion ? .opacity
            : .opacity.combined(with: .scale(scale: 0.96, anchor: .top)).combined(with: .offset(y: -6))
    }

    var body: some View {
        ZStack {
            if let payload = hud.payload {
                switch payload.style {
                case .center:
                    AppleTVFeedbackHUD(symbol: payload.symbol, text: payload.text)
                        .transition(.opacity)
                case .topTransport:
                    AppleTVTransportCapsuleHUD(symbol: payload.symbol, text: payload.text)
                        .padding(.top, topPadding)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .transition(topTransition)
                case let .topCapsule(isForward):
                    AppleTVNavigationCapsuleHUD(symbol: payload.symbol, text: payload.text,
                                                isForward: isForward)
                        .padding(.top, topPadding)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .transition(topTransition)
                }
            }
        }
        // Keeps centred HUDs centred while no top capsule is stretching the stack.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

private struct LevelLayer: View {
    let session: PlayerSession

    var body: some View {
        let model = session.model
        let hud = session.hud
        HStack {
            if hud.levels.contains(.brightness) {
                AppleTVLevelHUD(
                    symbol: session.systemBrightness < 0.5 ? "sun.min.fill" : "sun.max.fill",
                    fraction: session.systemBrightness,
                    label: "\(Int((session.systemBrightness * 100).rounded()))%",
                    neutral: nil,
                    accessibilityName: "Display brightness",
                    onChange: { session.setBrightness($0) },
                    onStep: { session.adjustBrightness($0) },
                    onReset: nil,
                    onHold: { hud.holdLevel(.brightness, $0) }
                )
                .transition(.opacity)
            }
            Spacer()
            if hud.levels.contains(.volume) {
                AppleTVLevelHUD(
                    symbol: volumeSymbol(model.volume, muted: model.isMuted),
                    fraction: model.isMuted ? 0 : model.volume / 150,
                    label: model.isMuted ? "Mute" : "\(Int(model.volume.rounded()))%",
                    neutral: 100.0 / 150.0,
                    accessibilityName: "Volume",
                    onChange: { session.setVolume($0 * 150) },
                    onStep: { session.adjustVolume($0 * 5) },
                    onReset: { session.setVolume(100) },
                    onHold: { hud.holdLevel(.volume, $0) }
                )
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 20)
    }
}

private func volumeSymbol(_ volume: Double, muted: Bool) -> String {
    if muted || volume <= 0 { return "speaker.slash.fill" }
    if volume < 40 { return "speaker.wave.1.fill" }
    if volume < 90 { return "speaker.wave.2.fill" }
    return "speaker.wave.3.fill"
}

// MARK: - Control deck

private struct ControlDeck: View {
    let session: PlayerSession
    let width: CGFloat
    let mode: OSCMode
    let previewBelow: Bool

    var body: some View {
        VStack(spacing: 4) {
            // In Top mode the timeline goes underneath, so its preview drops over the video.
            if mode == .top {
                controls
                timeline
            } else {
                timeline
                controls
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(height: Aurora.deckHeight)
        .modifier(DeckSurface(mode: mode))
    }

    private var timeline: some View {
        HStack(spacing: 8) {
            ElapsedLabel(session: session)
            PlayerTimeline(session: session, previewBelow: previewBelow)
            DurationLabel(session: session)
        }
        // Keeps the time labels clear of the capsule's curved ends.
        .padding(.horizontal, 8)
        // The hover preview must draw above the buttons when it opens downward.
        .zIndex(1)
    }

    private var controls: some View {
        HStack(spacing: 0) {
            VolumePill(session: session, showsSlider: width >= 400)
                .frame(maxWidth: .infinity, alignment: .leading)
            TransportButtons(session: session)
                .fixedSize()
            UtilityButtons(session: session)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

/// Liquid Glass on macOS 26 and later; a frosted material on macOS 15.
private struct DeckSurface: ViewModifier {
    let mode: OSCMode

    private var shape: Capsule { Aurora.deckShape }

    func body(content: Content) -> some View {
        let glassed = content.modifier(AppleTVGlassSurface(shape: shape))
        // The compiler check keeps the file building with pre-26 SDKs.
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            glassed
        } else {
            glassed.overlay(alignment: mode == .top ? .bottom : .top) { ribbonAccent }
        }
        #else
        glassed.overlay(alignment: mode == .top ? .bottom : .top) { ribbonAccent }
        #endif
    }

    private var ribbonAccent: some View {
        Capsule().fill(Aurora.ribbon)
            .frame(height: 1)
            .padding(.horizontal, 48)
            .opacity(0.35)
            .allowsHitTesting(false)
    }
}

private struct ElapsedLabel: View {
    let session: PlayerSession
    var body: some View { TimeText(time: session.scrubTime ?? session.model.timePos) }
}

private struct DurationLabel: View {
    let session: PlayerSession
    @AppStorage("aurora.timeline.remaining") private var remaining = false

    var body: some View {
        let duration = session.model.duration
        let time = remaining ? max(0, duration - (session.scrubTime ?? session.model.timePos)) : duration
        Button { remaining.toggle() } label: {
            HStack(spacing: 1) {
                if remaining && duration > 0 { Text("−").foregroundStyle(.secondary) }
                TimeText(time: time)
            }.frame(minHeight: 16).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(duration <= 0)
        .help(remaining ? "Show duration" : "Show time remaining")
        .accessibilityLabel(remaining ? "Time remaining" : "Duration")
        .accessibilityValue(VideoMetadata.formatTime(time))
    }
}

private struct TimeText: View {
    let time: Double
    var body: some View {
        Text(VideoMetadata.formatTime(time))
            .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(.white.opacity(0.82))
            .fixedSize()
    }
}

private struct PlayerTimeline: View {
    let session: PlayerSession
    let previewBelow: Bool
    @State private var hover: Double?
    @State private var fineOrigin: Double?

    private func target(_ drag: DragGesture.Value, width: CGFloat) -> Double {
        let duration = session.model.duration
        let position: Double
        if let fineOrigin {
            // Option-drag spans at most a minute across the entire timeline.
            position = fineOrigin + Double(drag.translation.width / width) * min(60, duration / 5)
        } else {
            position = Double(drag.location.x / width) * duration
        }
        return min(duration, max(0, position))
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let fraction: (CGFloat) -> Double = { Double(min(max($0 / width, 0), 1)) }
            TimelineTrack(session: session, width: width, expanded: hover != nil)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case let .active(point) = phase { hover = fraction(point.x) } else { hover = nil }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let duration = session.model.duration
                            guard duration > 0 else { return }
                            if session.scrubTime == nil {
                                session.reveal()
                                fineOrigin = NSEvent.modifierFlags.contains(.option) ? session.model.timePos : nil
                            }
                            session.scrubTime = target(value, width: width)
                        }
                        .onEnded { value in
                            let duration = session.model.duration
                            if duration > 0, session.scrubTime != nil { session.seek(to: target(value, width: width)) }
                            fineOrigin = nil
                            hover = nil
                            session.scrubTime = nil
                            session.scheduleHide()
                        }
                )
                .overlay(alignment: .topLeading) {
                    if let time = session.scrubTime, session.model.duration > 0 {
                        HoverPreview(session: session, fraction: time / session.model.duration,
                                     width: width, below: previewBelow, precise: fineOrigin != nil)
                    } else if let hover {
                        HoverPreview(session: session, fraction: hover, width: width, below: previewBelow)
                    }
                }
        }
        .frame(height: 16)
        .help("Drag to seek. Option-drag for fine control. Right-click for chapters.")
        .contextMenu {
            Button("Back 10 Seconds") { session.seek(by: -10) }
            Button("Forward 10 Seconds") { session.seek(by: 10) }
            if !session.model.chapters.isEmpty {
                Divider()
                ForEach(session.model.chapters) { chapter in
                    Button("\(VideoMetadata.formatTime(chapter.time))   \(chapter.title)") {
                        session.seek(to: chapter.time)
                    }
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(VideoMetadata.formatTime(session.scrubTime ?? session.model.timePos)) of \(VideoMetadata.formatTime(session.model.duration))")
        .accessibilityAdjustableAction { session.seek(by: $0 == .increment ? 10 : -10) }
    }
}

private struct TimelineTrack: View {
    let session: PlayerSession
    let width: CGFloat
    let expanded: Bool

    var body: some View {
        let model = session.model
        let duration = model.duration
        let time = session.scrubTime ?? model.timePos
        let fill = duration > 0 ? width * min(max(time / duration, 0), 1) : 0
        let height: CGFloat = expanded ? 5.5 : 3

        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.26)).frame(height: height)
            // Full-width gradient revealed by a mask, so colours do not stretch as it plays.
            Capsule().fill(Aurora.ribbon).frame(width: width, height: height)
                .mask(alignment: .leading) { Rectangle().frame(width: fill) }
            if let start = session.loopStart, let end = session.loopEnd, duration > 0 {
                Capsule().fill(Aurora.mint.opacity(0.75))
                    .frame(width: width * (end - start) / duration, height: height + 3)
                    .offset(x: width * start / duration)
            }
            ForEach(model.chapters.filter { $0.time > 0 && $0.time < duration }) { chapter in
                Rectangle().fill(Aurora.surface)
                    .frame(width: 1.5, height: height)
                    .offset(x: width * chapter.time / duration)
            }
            let diameter: CGFloat = expanded ? 11 : 8
            Circle().fill(Color.white)
                .frame(width: diameter, height: diameter)
                .offset(x: max(0, min(width - diameter, fill - diameter / 2)))
        }
    }
}

private struct HoverPreview: View {
    let session: PlayerSession
    let fraction: Double
    let width: CGFloat
    let below: Bool
    var precise = false

    var body: some View {
        let duration = session.model.duration
        if duration > 0 {
            let time = fraction * duration
            let chapter = session.model.chapters.last { $0.time <= time }?.title
            VStack(spacing: 5) {
                if let url = session.container.activeVideoURL, url.isFileURL {
                    ThumbnailPreview(url: url, second: Int(time)).id(url)
                }
                Text([precise ? "Fine" : nil, VideoMetadata.formatTime(time), chapter].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.82), in: Capsule())
            }
            .frame(width: 170, height: 150, alignment: below ? .top : .bottom)
            .position(x: min(max(width * fraction, 70), max(70, width - 70)), y: below ? 98 : -82)
            .allowsHitTesting(false)
        }
    }
}

private func videoThumbnail(_ url: URL, second: Int) async -> CGImage? {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 280, height: 210)
    generator.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600)
    generator.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
    return try? await generator.image(at: CMTime(seconds: Double(second), preferredTimescale: 600)).image
}

/// A newer hover position cancels the older request. The parent applies `.id(url)`,
/// so a file switch drops the old frame and its task.
private struct ThumbnailPreview: View {
    let url: URL
    let second: Int
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 2)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            }
        }
        .frame(width: 160, height: 110, alignment: .bottom)
        .task(id: second) {
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            let next = await videoThumbnail(url, second: second)
            if !Task.isCancelled, let next { image = next }
        }
    }
}

private struct VolumePill: View {
    let session: PlayerSession
    let showsSlider: Bool

    var body: some View {
        let model = session.model
        HStack(spacing: 4) {
            AppleTVIconButton(systemImage: volumeSymbol(model.volume, muted: model.isMuted),
                              font: .system(size: 13, weight: .semibold), size: 26,
                              helpText: "Mute (M)") { session.toggleMute() }
                .accessibilityLabel("Mute")
            if showsSlider {
                AppleTVVolumeSlider(value: model.isMuted ? 0 : model.volume, maxValue: 150,
                                    width: 60, height: 16) { session.changeVolume(to: $0) }
                    .accessibilityElement()
                    .accessibilityLabel("Volume")
                    .accessibilityValue("\(Int(model.volume.rounded())) percent")
                    .accessibilityAdjustableAction { session.adjustVolume($0 == .increment ? 5 : -5) }
            }
        }
    }
}

private struct TransportButtons: View {
    let session: PlayerSession

    var body: some View {
        let isPlaying = session.model.state == .playing || session.model.state == .loading
        HStack(spacing: 5) {
            AppleTVIconButton(systemImage: "tortoise.fill", font: .system(size: 13, weight: .semibold),
                              size: 28, helpText: "Decrease speed ([)") {
                session.poke()
                session.nudgeSpeed(-0.25)
            }
            .accessibilityLabel("Decrease speed")
            AppleTVIconButton(systemImage: isPlaying ? "pause.fill" : "play.fill",
                              font: .system(size: 15, weight: .bold), size: 32,
                              helpText: "Play/Pause (Space)") { session.togglePlayPause() }
                .background(Circle().fill(Color.white.opacity(0.12)))
                .accessibilityLabel(isPlaying ? "Pause" : "Play")
            AppleTVIconButton(systemImage: "hare.fill", font: .system(size: 13, weight: .semibold),
                              size: 28, helpText: "Increase speed (])") {
                session.poke()
                session.nudgeSpeed(0.25)
            }
            .accessibilityLabel("Increase speed")
        }
        .disabled(session.container.videoEngine == nil)
    }
}

private struct UtilityButtons: View {
    let session: PlayerSession

    var body: some View {
        let container = session.container
        HStack(spacing: 2) {
            if container.streamRecorder.isRecording, let engine = container.videoEngine {
                NativeRecordButton(recorder: container.streamRecorder, engine: engine)
            }
            AppleTVIconButton(systemImage: "rotate.right", font: .system(size: 13, weight: .semibold),
                              size: 26, isActive: session.model.rotation != 0,
                              helpText: "Rotate 90° (⌥⌘R)") { session.rotate(by: 90) }
                .accessibilityLabel("Rotate video")
                .accessibilityValue("\(session.model.rotation) degrees")
                .disabled(container.videoEngine == nil)
            TrackMenu(session: session)
        }
    }
}

private struct TrackMenu: View {
    let session: PlayerSession
    @State private var isHovering = false

    var body: some View {
        let model = session.model
        let engine = session.container.videoEngine
        Menu {
            Section("Subtitles") {
                item("Off", selected: !model.subtitleTracks.contains(where: \.isSelected)) {
                    engine?.selectSubtitleTrack(id: nil)
                }
                ForEach(model.subtitleTracks) { track in
                    item(track.name, selected: track.isSelected) {
                        engine?.selectSubtitleTrack(id: track.id)
                        engine?.setSubtitlesVisible(true)
                    }
                }
                Button("Load External Subtitle…") { session.container.openSubtitleFromPanel() }
            }
            Section("Audio") {
                ForEach(model.audioTracks) { track in
                    item(track.name, selected: track.isSelected) { engine?.selectAudioTrack(id: track.id) }
                }
            }
        } label: {
            Image(systemName: "captions.bubble")
                .font(.system(size: 13, weight: .semibold))
                // Mint only while a subtitle track is selected.
                .foregroundStyle(model.subtitleTracks.contains(where: \.isSelected)
                                 ? Aurora.mint : Color.white.opacity(0.88))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.white.opacity(isHovering ? 0.18 : 0)))
                .contentShape(Circle())
        }
        // A plain button style keeps the label's own size and colour.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        // Same hover bloom as the neighbouring icon buttons.
        .scaleEffect(isHovering ? 1.08 : 1)
        .animation(.snappy(duration: 0.18), value: isHovering)
        .onHover { isHovering = $0 }
        .help("Subtitles and Audio")
        .accessibilityLabel("Subtitles and Audio")
    }

    private func item(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

// MARK: - Drawer

private struct DrawerView: View {
    let session: PlayerSession
    let totalWidth: CGFloat

    @AppStorage(Keys.drawerWidth) private var storedWidth = 360.0
    @State private var dragWidth: CGFloat?
    @State private var dragStart: CGFloat?

    var body: some View {
        let width = dragWidth ?? Aurora.drawerWidth(storedWidth, in: totalWidth)
        let isOpen = session.drawerOpen

        VStack(spacing: 14) {
            HStack(spacing: 10) {
                SegmentBar(options: DrawerTab.allCases.map { ($0, $0.rawValue) }, selected: session.drawerTab) {
                    session.drawerTab = $0
                }
                AppleTVIconButton(systemImage: "xmark", font: .system(size: 11, weight: .bold), size: 26,
                                  helpText: "Close (Esc)") { session.closeDrawer() }
                    .accessibilityLabel("Close panel")
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            switch session.drawerTab {
            case .adjustments: AdjustmentsView(session: session)
            case .upNext: UpNextView(session: session)
            }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Aurora.surface.opacity(0.95))
        .overlay(alignment: .leading) { Color.white.opacity(0.16).frame(width: 0.5) }
        .overlay(alignment: .leading) { resizeHandle(width: width) }
        .contentShape(Rectangle())
        .offset(x: isOpen ? 0 : width + 1)
        .opacity(isOpen ? 1 : 0)
        .allowsHitTesting(isOpen)
        .accessibilityHidden(!isOpen)
        .animation(Aurora.drawerMotion, value: isOpen)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func resizeHandle(width: CGFloat) -> some View {
        Color.clear
            .frame(width: 8)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStart ?? width
                        dragStart = start
                        dragWidth = Aurora.drawerWidth(Double(start - value.translation.width), in: totalWidth)
                    }
                    .onEnded { _ in
                        if let dragWidth { storedWidth = Double(dragWidth) }
                        dragWidth = nil
                        dragStart = nil
                    }
            )
    }
}

private struct SegmentBar<Value: Hashable>: View {
    let options: [(Value, String)]
    let selected: Value
    let onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, label in
                Button { onSelect(value) } label: {
                    Text(label)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .foregroundStyle(value == selected ? Color.black : Color.white.opacity(0.75))
                        .background(value == selected ? Color.white.opacity(0.92) : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(value == selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color.white.opacity(0.08), in: Capsule())
    }
}

private struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SliderRow: View {
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    let neutral: Double
    var format = "%.0f"
    let set: @MainActor (Double) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 12)).frame(width: 72, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { set($0) }), in: range)
                .controlSize(.small)
                .accessibilityLabel(label)
            Text(String(format: format, value))
                .font(.system(size: 11).monospacedDigit())
                .frame(width: 44, alignment: .trailing)
            Button { set(neutral) } label: { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Reset \(label)")
        }
    }
}

private struct SwitchRow: View {
    let label: String
    let isOn: Bool
    let set: @MainActor (Bool) -> Void

    var body: some View {
        HStack {
            Text(label).font(.system(size: 12))
            Spacer()
            Toggle(label, isOn: Binding(get: { isOn }, set: { set($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

private struct TrackList: View {
    let tracks: [TrackRow]
    let select: (Int?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            row("None", selected: !tracks.contains(where: \.isSelected)) { select(nil) }
            ForEach(tracks) { track in
                row(track.name, selected: track.isSelected) { select(track.id) }
            }
        }
    }

    private func row(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(name).lineLimit(1)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Aurora.mint) }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(Color.white.opacity(selected ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct RatioField: View {
    let prompt: String
    let apply: (String) -> Void
    @State private var text = ""

    var body: some View {
        HStack {
            TextField(prompt, text: $text).textFieldStyle(.roundedBorder).onSubmit { apply(text) }
            Button("Apply") { apply(text) }.controlSize(.small).disabled(text.isEmpty)
        }
    }
}

private struct AdjustmentsView: View {
    let session: PlayerSession

    var body: some View {
        VStack(spacing: 14) {
            SegmentBar(options: AdjustmentSection.allCases.map { ($0, $0.rawValue) },
                       selected: session.adjustmentSection) { session.adjustmentSection = $0 }
                .padding(.horizontal, 16)
            ScrollView {
                VStack(spacing: 22) {
                    switch session.adjustmentSection {
                    case .video: VideoSettings(session: session)
                    case .audio: AudioSettings(session: session)
                    case .subtitles: SubtitleSettings(session: session)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 20)
            }
        }
    }
}

private struct OSCModePicker: View {
    @AppStorage(Keys.oscMode) private var selection = OSCMode.floating

    var body: some View {
        HStack(spacing: 8) {
            ForEach(OSCMode.allCases, id: \.self) { card($0) }
        }
    }

    private func card(_ mode: OSCMode) -> some View {
        let isSelected = selection == mode
        let tint = isSelected ? Aurora.mint : Color.white.opacity(0.65)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        return Button { selection = mode } label: {
            VStack(spacing: 7) {
                // A tiny screen with the bar drawn where it will appear.
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(tint, lineWidth: 1.5)
                    .frame(width: 36, height: 25)
                    .overlay(alignment: mode == .top ? .top : .bottom) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(tint)
                            .frame(width: mode == .floating ? 18 : 28, height: 4)
                            .padding(mode == .floating ? 5 : 3.5)
                    }
                Text(mode.rawValue).font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(isSelected ? 1 : 0.7))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(shape.fill(isSelected ? Aurora.mint.opacity(0.12) : Color.white.opacity(0.05)))
            .overlay(shape.strokeBorder(isSelected ? Aurora.mint : Color.white.opacity(0.1),
                                        lineWidth: isSelected ? 1.5 : 0.5))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct VideoSettings: View {
    let session: PlayerSession
    @AppStorage(Keys.autoPlayNext) private var autoPlayNext = true
    @AppStorage(Keys.lockAspect) private var lockAspect = true

    var body: some View {
        let model = session.model
        let container = session.container
        let engine = container.videoEngine

        SettingsGroup(title: "Speed") {
            SegmentBar(options: [0.5, 1, 1.25, 1.5, 2].map { ($0, "\(formatSpeed($0))×") },
                       selected: model.speed) { session.setSpeed($0) }
            HStack {
                Slider(value: Binding(
                    get: { (log2(min(max(model.speed, 0.25), 16)) + 2) / 6 },
                    set: { session.setSpeed((pow(2, $0 * 6 - 2) * 20).rounded() / 20, announce: false) }
                ))
                .accessibilityLabel("Playback speed")
                Text("\(formatSpeed(model.speed))×").font(.system(size: 11).monospacedDigit()).frame(width: 44)
            }
        }
        if let url = engine?.localFileURL, url == container.activeVideoURL {
            PlaybackMarkers(session: session, url: url).id(url)
        }
        if !model.videoTracks.isEmpty {
            SettingsGroup(title: "Video Track") {
                TrackList(tracks: model.videoTracks) { engine?.selectVideoTrack(id: $0) }
            }
        }
        SettingsGroup(title: "Aspect Ratio") {
            SegmentBar(options: VideoAspectRatioPreset.allCases.map { ($0.rawValue, $0.label) },
                       selected: model.aspectRatio) { engine?.setAspectRatio($0) }
            RatioField(prompt: "Custom, e.g. 2.39:1") { engine?.setAspectRatio($0) }
        }
        SettingsGroup(title: "Crop") {
            SegmentBar(options: VideoCropPreset.allCases.map { ($0.rawValue, $0.label) },
                       selected: model.cropRatio) { engine?.setCrop($0) }
            RatioField(prompt: "Custom, e.g. 16:9") { engine?.setCrop($0) }
        }
        SettingsGroup(title: "Rotation") {
            SegmentBar(options: [0, 90, 180, 270].map { ($0, "\($0)°") }, selected: model.rotation) {
                engine?.setRotation($0)
            }
        }
        EqualizerSettings(session: session)
        SettingsGroup(title: "Playback") {
            SwitchRow(label: "Loop video", isOn: model.isLooping) { session.setLoop($0) }
            SwitchRow(label: "Auto-play next", isOn: autoPlayNext) { autoPlayNext = $0 }
            SwitchRow(label: "Lock window to video shape", isOn: lockAspect) { lockAspect = $0 }
            SwitchRow(label: "Hardware decoding", isOn: model.hardwareDecoding) { engine?.setHardwareDecoding($0) }
            SwitchRow(label: "Deinterlace", isOn: model.deinterlace) { engine?.setDeinterlace($0) }
            SwitchRow(label: "HDR tone mapping", isOn: model.hdrToneMapping) { engine?.setHDRToneMapping($0) }
            if let engine {
                HStack {
                    Text(container.streamRecorder.isRecording ? "Stop recording" : "Record video")
                        .font(.system(size: 12))
                    Spacer()
                    NativeRecordButton(recorder: container.streamRecorder, engine: engine)
                }
            }
        }
        SettingsGroup(title: "On Screen Controller") {
            OSCModePicker()
            Text("In Floating mode, drag the bar to move it. Double-click it to re-centre.")
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
        }
    }
}

private struct EqualizerSettings: View {
    let session: PlayerSession

    var body: some View {
        let engine = session.container.videoEngine
        SettingsGroup(title: "Picture Equalizer") {
            let eq = session.model.equalizer
            SliderRow(label: "Brightness", value: eq.brightness, range: -100...100, neutral: 0) { engine?.setBrightness($0) }
            SliderRow(label: "Contrast", value: eq.contrast, range: -100...100, neutral: 0) { engine?.setContrast($0) }
            SliderRow(label: "Saturation", value: eq.saturation, range: -100...100, neutral: 0) { engine?.setSaturation($0) }
            SliderRow(label: "Gamma", value: eq.gamma, range: -100...100, neutral: 0) { engine?.setGamma($0) }
            SliderRow(label: "Hue", value: eq.hue, range: -100...100, neutral: 0) { engine?.setHue($0) }
            Button("Reset Picture") { engine?.resetEqualizer() }
                .buttonStyle(.link)
                .disabled(eq == EqualizerValues())
            Text("Changes the video picture only. Display brightness is the left bar (⌥↑ / ⌥↓).")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

private struct AudioSettings: View {
    let session: PlayerSession

    var body: some View {
        let model = session.model
        let engine = session.container.videoEngine
        SettingsGroup(title: "Audio Track") {
            TrackList(tracks: model.audioTracks) { engine?.selectAudioTrack(id: $0) }
        }
        SettingsGroup(title: "Sound") {
            SliderRow(label: "Volume", value: model.volume, range: 0...150, neutral: 100, format: "%.0f%%") {
                session.changeVolume(to: $0)
            }
            SliderRow(label: "Delay", value: model.audioDelay, range: -5...5, neutral: 0, format: "%+.1fs") {
                engine?.setAudioDelay($0)
            }
            SwitchRow(label: "Pitch correction", isOn: model.pitchCorrection) { engine?.setAudioPitchCorrection($0) }
        }
    }
}

private struct SubtitleSettings: View {
    let session: PlayerSession

    var body: some View {
        let model = session.model
        let engine = session.container.videoEngine
        SettingsGroup(title: "Subtitle Track") {
            SwitchRow(label: "Show subtitles", isOn: model.subtitlesVisible) { engine?.setSubtitlesVisible($0) }
            TrackList(tracks: model.subtitleTracks) { engine?.selectSubtitleTrack(id: $0) }
            Button("Load External Subtitle…") { session.container.openSubtitleFromPanel() }
        }
        SubtitleAppearanceControls(session: session)
        SettingsGroup(title: "Timing and Layout") {
            SliderRow(label: "Delay", value: model.subtitleDelay, range: -10...10, neutral: 0, format: "%+.1fs") {
                engine?.setSubtitleDelay($0)
            }
            SliderRow(label: "Scale", value: model.subtitleScale, range: 0.5...2.5, neutral: 1, format: "%.2f×") {
                engine?.setSubtitleScale($0)
            }
            SliderRow(label: "Position", value: Double(model.subtitlePosition), range: 0...100, neutral: 100) {
                engine?.setSubtitlePosition(Int($0.rounded()))
            }
        }
    }
}

/// These preferences affect plain text subtitles only. Do not override authored ASS styles.
struct SubtitleAppearance: Codable, Equatable {
    var font = "sans-serif"
    var color = "#FFFFFF"
    var outline = 3.0
    var shadow = 0.0
    var background = 0.0
    static let key = "aurora.subtitleAppearance.v1"

    static func read() -> Self {
        guard let data = UserDefaults.standard.data(forKey: key),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }

    @MainActor
    func apply(to engine: LibMPVEngine) -> Bool {
        let alpha = Int((min(1, max(0, background)) * 255).rounded())
        let properties = [("sub-font", font), ("sub-color", color),
                          ("sub-back-color", String(format: "#%02X000000", alpha)),
                          ("sub-shadow-offset", String(shadow))]
        var success = true
        for (property, value) in properties {
            if !engine.setPropertyString(property, value: value) { success = false }
        }
        let border = engine.setPropertyString("sub-outline-size", value: String(outline))
            || engine.setPropertyString("sub-border-size", value: String(outline))
        return success && border
    }
}

private struct SubtitleAppearanceControls: View {
    let session: PlayerSession
    @State private var style = SubtitleAppearance.read()
    @State private var unsupported = false

    private var previewColor: Color {
        switch style.color {
        case "#FFDF55": return Color(red: 1, green: 0.875, blue: 0.33)
        case "#79EADF": return Color(red: 0.475, green: 0.918, blue: 0.875)
        default: return .white
        }
    }

    private var design: Font.Design {
        switch style.font {
        case "serif": return .serif
        case "monospace": return .monospaced
        default: return .default
        }
    }

    var body: some View {
        SettingsGroup(title: "Text Appearance") {
            Text("A moment in time")
                .font(.system(size: CGFloat(min(23, max(12, 16 * session.model.subtitleScale))), design: design))
                .foregroundStyle(previewColor)
                .shadow(color: .black.opacity(style.outline > 0 ? 1 : 0), radius: CGFloat(style.outline / 2))
                .shadow(color: .black.opacity(style.shadow > 0 ? 1 : 0), radius: 1, x: 0, y: CGFloat(style.shadow))
                .padding(5).background(Color.black.opacity(style.background))
                .frame(maxWidth: .infinity, minHeight: 62)
                .background(LinearGradient(colors: [.indigo, .gray], startPoint: .leading, endPoint: .trailing),
                            in: RoundedRectangle(cornerRadius: 8))
            Picker("Typeface", selection: $style.font) {
                Text("Sans serif").tag("sans-serif")
                Text("Serif").tag("serif")
                Text("Monospace").tag("monospace")
            }
            Picker("Color", selection: $style.color) {
                Text("White").tag("#FFFFFF")
                Text("Yellow").tag("#FFDF55")
                Text("Mint").tag("#79EADF")
            }
            SliderRow(label: "Outline", value: style.outline, range: 0...6, neutral: 3) { style.outline = $0.rounded() }
            SliderRow(label: "Shadow", value: style.shadow, range: 0...5, neutral: 0) { style.shadow = $0.rounded() }
            SliderRow(label: "Backdrop", value: style.background, range: 0...1, neutral: 0, format: "%.2f") {
                style.background = ($0 * 20).rounded() / 20
            }
            Button("Reset Appearance") { style = SubtitleAppearance() }.buttonStyle(.link)
            Text(unsupported ? "The player could not apply every option." : "Approximate preview. Styled and bitmap subtitles may keep their own appearance.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: style) { _, value in
            if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: SubtitleAppearance.key) }
            if let engine = session.container.videoEngine { unsupported = !value.apply(to: engine) }
        }
    }
}

// MARK: - Up Next

private func mediaDuration(_ url: URL) async -> Double? {
    guard let time = try? await AVURLAsset(url: url).load(.duration), time.seconds.isFinite else { return nil }
    return time.seconds
}

/// Duration cache with coalesced disk writes, kept off the main actor.
private actor DurationStore {
    static let shared = DurationStore()

    private var values: [String: Double]?
    private var writeTask: Task<Void, Never>?
    private var isDirty = false

    private var file: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("aurora-durations.json")
    }

    private func loaded() -> [String: Double] {
        if let values { return values }
        var result: [String: Double] = [:]
        if let file, let data = try? Data(contentsOf: file) {
            result = (try? JSONDecoder().decode([String: Double].self, from: data)) ?? [:]
        }
        values = result
        return result
    }

    func lookup(_ urls: [URL]) -> [URL: Double] {
        let all = loaded()
        var found: [URL: Double] = [:]
        for url in urls { found[url] = all[url.path] }
        return found
    }

    func record(_ duration: Double, for url: URL) {
        var all = loaded()
        all[url.path] = duration
        values = all
        isDirty = true
        writeTask?.cancel()
        writeTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self.flush()
        }
    }

    func flush() {
        guard isDirty, let file, let values, let data = try? JSONEncoder().encode(values) else { return }
        try? data.write(to: file, options: .atomic)
        isDirty = false
    }
}

/// Keeps the list out of the view tree while the drawer is closed, so switching files does no list work.
private struct UpNextView: View {
    let session: PlayerSession
    @State private var isMounted = false

    var body: some View {
        ZStack {
            if isMounted || session.drawerOpen {
                UpNextContent(session: session)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: session.drawerOpen) {
            if session.drawerOpen {
                isMounted = true
            } else {
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { isMounted = false }
            }
        }
    }
}

private struct UpNextContent: View {
    let session: PlayerSession
    @State private var durations: [URL: Double] = [:]
    @AppStorage(Keys.autoPlayNext) private var autoPlayNext = true

    var body: some View {
        let entries = session.playlist.entries(session.container)

        VStack(spacing: 10) {
            SegmentBar(options: UpNextSection.allCases.map { ($0, $0.rawValue) },
                       selected: session.upNextSection) { session.upNextSection = $0 }
                .padding(.horizontal, 16)
            if session.upNextSection == .queue {
                queueList(entries)
                footer(entries)
            } else {
                ChapterList(session: session)
            }
        }
        .task(id: entries.map(\.url)) { await loadDurations(entries.map(\.url).filter(\.isFileURL)) }
    }

    private func loadDurations(_ urls: [URL]) async {
        var found = await DurationStore.shared.lookup(urls)
        durations = found
        var unpublished = 0
        for url in urls where found[url] == nil {
            guard !Task.isCancelled else { return }
            guard let value = await mediaDuration(url) else { continue }
            await DurationStore.shared.record(value, for: url)
            found[url] = value
            unpublished += 1
            if unpublished == 12 {
                durations = found
                unpublished = 0
            }
        }
        if !Task.isCancelled { durations = found }
    }

    private func queueList(_ entries: [PlaylistEntry]) -> some View {
        let active = session.container.activeVideoURL?.standardizedFileURL
        return ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(entries) { entry in
                    QueueRow(title: entry.name, time: durations[entry.url], isCurrent: entry.url == active)
                        .onTapGesture { if entry.url != active { session.open(entry) } }
                        .draggable(entry.url)
                        .dropDestination(for: URL.self) { dropped, _ in
                            move(dropped.first, onto: entry.url, in: entries)
                        }
                        .contextMenu {
                            Button("Play") { session.open(entry) }
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
                            Button("Remove from Queue") { session.playlist.removed.insert(entry.url) }
                                .disabled(entry.url == active)
                        }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { session.open(entry) }
                }
            }
            .padding(.horizontal, 10)
        }
    }

    private func move(_ source: URL?, onto target: URL, in entries: [PlaylistEntry]) -> Bool {
        var order = entries.map(\.url)
        guard let source = source?.standardizedFileURL, source != target,
              let from = order.firstIndex(of: source), let to = order.firstIndex(of: target) else { return false }
        order.remove(at: from)
        order.insert(source, at: to)
        session.playlist.customOrder = order
        return true
    }

    private func footer(_ entries: [PlaylistEntry]) -> some View {
        let playlist = session.playlist
        let total = entries.compactMap { durations[$0.url] }.reduce(0, +)
        let active = session.container.activeVideoURL?.standardizedFileURL

        return VStack(spacing: 8) {
            SwitchRow(label: "Auto-play next", isOn: autoPlayNext) { autoPlayNext = $0 }
            HStack(spacing: 4) {
                icon(session.model.isLooping ? "repeat.1" : "repeat", "Repeat",
                     active: session.model.isLooping || playlist.repeatAll) { session.cycleRepeat() }
                icon("shuffle", "Shuffle", active: playlist.isShuffled) {
                    playlist.isShuffled.toggle()
                    if playlist.isShuffled {
                        let rest = entries.map(\.url).filter { $0 != active }.shuffled()
                        playlist.customOrder = (active.map { [$0] } ?? []) + rest
                    } else {
                        playlist.customOrder = nil
                    }
                }
                Spacer()
                Text("\(entries.count) videos · \(VideoMetadata.formatTime(total))")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("Add Videos…") { session.container.openVideosFromPanel() }
                    Button("Sort by Name") {
                        playlist.sortAscending.toggle()
                        playlist.isShuffled = false
                        let order: ComparisonResult = playlist.sortAscending ? .orderedAscending : .orderedDescending
                        playlist.customOrder = playlist.queue(session.container)
                            .sorted { $0.name.localizedStandardCompare($1.name) == order }
                            .map(\.url)
                    }
                    Button("Clear Queue") {
                        playlist.removed.formUnion(entries.map(\.url).filter { $0 != active })
                    }
                    Button("Restore Original Queue") {
                        playlist.removed = []
                        playlist.customOrder = nil
                        playlist.isShuffled = false
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Queue actions")
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    private func icon(_ symbol: String, _ label: String, active: Bool, action: @escaping () -> Void) -> some View {
        AppleTVIconButton(systemImage: symbol, font: .system(size: 12, weight: .semibold), size: 28,
                          isActive: active, action: action)
            .help(label)
            .accessibilityLabel(label)
    }
}

private struct QueueRow: View {
    let title: String
    let time: Double?
    let isCurrent: Bool

    var body: some View {
        HStack(spacing: 10) {
            Capsule().fill(isCurrent ? AnyShapeStyle(Aurora.ribbon) : AnyShapeStyle(Color.clear))
                .frame(width: 3, height: 18)
            Text(title)
                .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(time.map { VideoMetadata.formatTime($0) } ?? "")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
        .frame(height: 34)
        .background(Color.white.opacity(isCurrent ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }
}

private struct ChapterList: View {
    let session: PlayerSession

    var body: some View {
        let model = session.model
        if model.chapters.isEmpty {
            Text("This video has no chapters.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(model.chapters) { chapter in
                        Button { session.seek(to: chapter.time) } label: {
                            QueueRow(title: chapter.title, time: chapter.time,
                                     isCurrent: chapter.id == model.currentChapterID)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
            }
        }
    }
}

// MARK: - AppKit bridges

/// Hosts `LibMPVEngine.surfaceView` and yields it to the Mini-Player window.
private struct VideoSurfaceRepresentable: NSViewRepresentable {
    let engine: LibMPVEngine
    let isDetachedToMiniPlayer: Bool

    func makeNSView(context: Context) -> NSView {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 720))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.black.cgColor
        attachIfNeeded(to: host)
        return host
    }

    func updateNSView(_ host: NSView, context: Context) { attachIfNeeded(to: host) }

    private func attachIfNeeded(to host: NSView) {
        let surface = engine.surfaceView
        if isDetachedToMiniPlayer {
            if surface.superview === host { surface.removeFromSuperview() }
        } else if surface.superview !== host {
            surface.removeFromSuperview()
            surface.frame = host.bounds
            surface.autoresizingMask = [.width, .height]
            host.addSubview(surface)
        }
    }
}

/// Applies "Lock Window Aspect Ratio" and restores free resizing when removed.
private struct WindowAspectLock: NSViewRepresentable {
    let ratio: CGSize?

    final class LockView: NSView {
        var ratio: CGSize? { didSet { if ratio != oldValue { apply() } } }
        private weak var lockedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            if let ratio, let window, !window.styleMask.contains(.fullScreen) {
                window.contentAspectRatio = ratio
                lockedWindow = window
            } else {
                // Setting resize increments is AppKit's way of clearing an aspect lock.
                lockedWindow?.resizeIncrements = NSSize(width: 1, height: 1)
                lockedWindow = nil
            }
        }
    }

    func makeNSView(context: Context) -> LockView { LockView() }
    func updateNSView(_ view: LockView, context: Context) { view.ratio = ratio }
    static func dismantleNSView(_ view: LockView, coordinator: ()) { view.ratio = nil }
}

// MARK: - Controls

/// Appears only when loading is genuinely slow, so normal file changes show no spinner.
private struct DelayedSpinner: View {
    @State private var visible = false

    var body: some View {
        ProgressView()
            .controlSize(.large)
            .tint(.white)
            .opacity(visible ? 1 : 0)
            .task {
                try? await Task.sleep(for: .milliseconds(600))
                if !Task.isCancelled { visible = true }
            }
    }
}

// MARK: - Window Toolbar

/// Library and window actions only. Playback controls live in the floating deck,
/// and `ContentView` supplies the Inspector button.
private struct VideoViewerToolbar: ToolbarContent {
    let container: AppContainer

    /// The library entry behind the video on screen, if there is one.
    private var activeItem: MediaLibraryItem? {
        guard let url = container.activeVideoURL?.standardizedFileURL else { return nil }
        return container.visibleItem(for: url)
            ?? container.allMediaItems.first { $0.url == url }
            ?? container.openedMediaItems.first { $0.url == url }
    }

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                container.returnToGrid()
            } label: {
                Label("Back to Grid", systemImage: "chevron.backward")
            }
            .help("Back to Grid (Esc)")
        }

        ToolbarItem(placement: .automatic) { FilmstripButton() }
        if container.streamRecorder.isRecording || container.streamRecorder.lastSavedURL != nil {
            ToolbarItem(placement: .automatic) {
                recordingStatus
            }
            ToolbarClusterBreak()
        }

        ToolbarItemGroup(placement: .automatic) {
            libraryActions
        }

        ToolbarClusterBreak()
    }

    @ViewBuilder
    private var recordingStatus: some View {
        if container.streamRecorder.isRecording {
            HStack(spacing: 5) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 7, height: 7)
                Text(container.streamRecorder.formattedDuration)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                if let size = container.streamRecorder.formattedFileSize {
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text(size)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.red.opacity(0.24), in: Capsule())
        } else if container.streamRecorder.lastSavedURL != nil {
            HStack(spacing: 6) {
                Button {
                    container.streamRecorder.revealLastRecording()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                        Text("Show in Finder")
                    }
                    .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.plain)
                .help("Reveal last recording in Finder")

                Button {
                    container.streamRecorder.dismissLastSaved()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.14), in: Capsule())
        }
    }

    @ViewBuilder
    private var libraryActions: some View {
        let item = activeItem
        let destination = container.selectedDestination
        let isFavorite = item?.isFavorite ?? false
        let favoriteTitle = isFavorite ? "Remove from Favorites" : "Add to Favorites"

        Button {
            if let item { container.toggleFavorite(for: item.url) }
        } label: {
            Label(favoriteTitle, systemImage: isFavorite ? "heart.fill" : "heart")
                .foregroundStyle(isFavorite ? Color.red : Color.primary)
        }
        .disabled(item?.mediaID == nil || destination.isProtectedVault)
        .help(favoriteTitle)

        if let shareURL = item?.url ?? container.activeVideoURL, shareURL.isFileURL {
            ShareLink(item: shareURL) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .help("Share")
        } else {
            Button {} label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .disabled(true)
            .help("Share")
        }

        if destination != .recentlyDeleted && destination != .openedFiles {
            Button {
                guard let item else { return }
                container.itemToTrash = item
                container.isTrashConfirmPresented = true
            } label: {
                Label("Move to Recently Deleted", systemImage: "trash")
            }
            // Only indexed items can be moved there.
            .disabled(item?.mediaID == nil)
            .help("Move to Recently Deleted")
        }
    }
}


private struct PlaybackMarkers: View {
    let session: PlayerSession
    let url: URL
    @State private var title = ""
    @State private var target = ""
    @AppStorage("aurora.bookmarks.v1") private var stored = Data()

    private struct Marker: Codable, Identifiable {
        let id: UUID
        let mediaID: Int64
        let time: Double
        let title: String
    }

    private var markers: [Marker] {
        (try? JSONDecoder().decode([Marker].self, from: stored)) ?? []
    }

    private func save(_ values: [Marker]) {
        if let data = try? JSONEncoder().encode(values) { stored = data }
    }

    var body: some View {
        let engine = session.container.videoEngine
        SettingsGroup(title: "Precision playback") {
            HStack {
                Button("Previous frame") { engine?.stepFrame(backward: true) }
                Button("Next frame") { engine?.stepFrame(backward: false) }
            }
            HStack {
                TextField("Seconds or mm:ss", text: $target)
                Button("Go") {
                    let parts = target.components(separatedBy: ":")
                    let numbers = parts.compactMap { Double($0) }
                    let time = numbers.reduce(0.0) { $0 * 60 + $1 }
                    guard numbers.count == parts.count, parts.count <= 3,
                          numbers.allSatisfy({ $0 >= 0 }), numbers.dropFirst().allSatisfy({ $0 < 60 }),
                          time.isFinite, time <= session.model.duration else {
                        session.hud.show(symbol: "clock", text: "Invalid time")
                        return
                    }
                    session.seek(to: time)
                }
            }
            HStack {
                Button("Set A") {
                    session.clearSegment()
                    session.loopStart = session.model.timePos
                }
                Button("Loop to B") {
                    let end = session.model.timePos
                    guard let start = session.loopStart, end > start,
                          engine?.repeatSegment(from: start, to: end) == true else {
                        session.hud.show(symbol: "repeat", text: "Set B after A")
                        return
                    }
                    session.loopEnd = end
                }.disabled(session.loopStart == nil)
                Button("Clear") { session.clearSegment() }.disabled(session.loopStart == nil)
            }
            if let start = session.loopStart {
                Text("A: \(VideoMetadata.formatTime(start))    B: \(session.loopEnd.map { VideoMetadata.formatTime($0) } ?? "—")")
                    .font(.caption.monospacedDigit())
            }
        }
        if !session.container.selectedDestination.isProtectedVault,
           let id = session.container.visibleItem(for: url)?.mediaID {
            SettingsGroup(title: "Bookmarks") {
                HStack {
                    TextField("Bookmark name", text: $title)
                    Button("Add") {
                        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        let time = session.model.timePos
                        guard time.isFinite, time >= 0 else { return }
                        save(markers + [Marker(id: UUID(), mediaID: id, time: time,
                                              title: name.isEmpty ? "Bookmark" : String(name.prefix(100)))])
                        title = ""
                    }
                }
                ForEach(markers.filter { $0.mediaID == id }.sorted { $0.time < $1.time }) { marker in
                    HStack {
                        Button { session.seek(to: marker.time) } label: {
                            Text("\(VideoMetadata.formatTime(marker.time))   \(marker.title)").lineLimit(1)
                        }.buttonStyle(.link)
                        Spacer()
                        Button { save(markers.filter { $0.id != marker.id }) } label: {
                            Image(systemName: "minus.circle")
                        }.accessibilityLabel("Remove bookmark")
                    }
                }
            }
        }
    }
}
