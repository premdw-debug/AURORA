import AppKit
import CLibMPV
import Foundation
import OpenGL.GL3
import os
import QuartzCore

private let videoLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "AURORA", category: "LibMPVEngine")

private func auroraOpenGLProcAddress(_ ctx: UnsafeMutableRawPointer?, _ name: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? {
    guard let name else { return nil }
    guard let symbol = CFStringCreateWithCString(kCFAllocatorDefault, name, CFStringBuiltInEncodings.ASCII.rawValue) else {
        return nil
    }
    guard let bundle = CFBundleGetBundleWithIdentifier("com.apple.opengl" as CFString) else {
        return nil
    }
    return CFBundleGetFunctionPointerForName(bundle, symbol)
}

private final class MPVUpdateCallbackBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var layer: MPVVideoLayer?
    private var isDispatchScheduled = false

    init(layer: MPVVideoLayer) {
        self.layer = layer
    }

    func invalidate() {
        lock.lock()
        layer = nil
        isDispatchScheduled = false
        lock.unlock()
    }

    func scheduleRedraw() {
        lock.lock()
        if isDispatchScheduled || layer == nil {
            lock.unlock()
            return
        }
        isDispatchScheduled = true
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let targetLayer = self.layer
            self.isDispatchScheduled = false
            self.lock.unlock()
            targetLayer?.markFrameReadyAndDisplay()
        }
    }
}

private func auroraMPVUpdateCallback(_ ctx: UnsafeMutableRawPointer?) {
    guard let ctx else { return }
    let box = Unmanaged<MPVUpdateCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
    box.scheduleRedraw()
}

/// Render state shared by the model `MPVVideoLayer` and any Core Animation copies of it.
/// Sharing one object means teardown is seen by every copy, so none can keep a freed render context.
private final class MPVRenderState: @unchecked Sendable {
    private let lock = NSLock()
    private let mpvHandle: OpaquePointer?
    private var renderContext: OpaquePointer?
    private var glContext: CGLContextObj?
    private var callbackBox: MPVUpdateCallbackBox?
    private var readyHandler: (@Sendable () -> Void)?
    private var needsForcedRedraw = true
    private var didLogCreateFailure = false
    private var isTornDown = false
    /// The layer that redraw callbacks target (never a presentation copy).
    weak var hostLayer: MPVVideoLayer?

    init(mpvHandle: OpaquePointer?) {
        self.mpvHandle = mpvHandle
    }

    func setReadyHandler(_ handler: (@Sendable () -> Void)?) {
        lock.lock()
        readyHandler = handler
        lock.unlock()
    }

    func requestForcedRedraw() {
        lock.lock()
        needsForcedRedraw = true
        lock.unlock()
    }

    func canDraw() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isTornDown else { return false }
        guard let renderContext, !needsForcedRedraw else { return true }
        let flags = mpv_render_context_update(renderContext)
        return (flags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue)) != 0
    }

    /// The caller has made `ctx` current and locked it. Holding `lock` keeps teardown out while rendering.
    func draw(in ctx: CGLContextObj, size: CGSize) {
        lock.lock()
        defer { lock.unlock() }
        guard !isTornDown else { return }
        if renderContext == nil {
            createRenderContext(in: ctx)
        }
        guard let renderContext else { return }
        needsForcedRedraw = false

        var fbo: GLint = 0
        glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &fbo)
        var mpvFBO = mpv_opengl_fbo(
            fbo: fbo,
            w: Int32(max(1, size.width)),
            h: Int32(max(1, size.height)),
            internal_format: 0
        )
        var flipY: Int32 = 1
        var blockForTargetTime: Int32 = 0
        // The pointers are only valid inside these closures, so render inside them.
        withUnsafeMutablePointer(to: &mpvFBO) { fboPtr in
            withUnsafeMutablePointer(to: &flipY) { flipPtr in
                withUnsafeMutablePointer(to: &blockForTargetTime) { blockPtr in
                    var params = [
                        mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: fboPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: flipPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, data: blockPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                    ]
                    params.withUnsafeMutableBufferPointer { buf in
                        _ = mpv_render_context_render(renderContext, buf.baseAddress)
                    }
                }
            }
        }
    }

    /// Call only with `lock` held.
    private func createRenderContext(in ctx: CGLContextObj) {
        guard let mpvHandle, let hostLayer, let apiType = strdup(MPV_RENDER_API_TYPE_OPENGL) else { return }
        defer { free(apiType) }

        var initParams = mpv_opengl_init_params(
            get_proc_address: auroraOpenGLProcAddress,
            get_proc_address_ctx: nil
        )
        var created: OpaquePointer?
        let status: Int32 = withUnsafeMutablePointer(to: &initParams) { initPtr in
            var params = [
                mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: apiType),
                mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, data: initPtr),
                mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
            ]
            return params.withUnsafeMutableBufferPointer { buf in
                mpv_render_context_create(&created, mpvHandle, buf.baseAddress)
            }
        }
        guard status >= 0, let created else {
            if !didLogCreateFailure {
                didLogCreateFailure = true
                videoLog.error("mpv_render_context_create failed: \(status)")
            }
            return
        }

        renderContext = created
        glContext = CGLRetainContext(ctx)
        let box = MPVUpdateCallbackBox(layer: hostLayer)
        callbackBox = box
        mpv_render_context_set_update_callback(
            created,
            auroraMPVUpdateCallback,
            Unmanaged.passUnretained(box).toOpaque()
        )
        if let ready = readyHandler {
            readyHandler = nil
            DispatchQueue.main.async {
                ready()
            }
        }
    }

    /// Idempotent. Must run before `mpv_terminate_destroy`.
    func teardown() {
        lock.lock()
        if isTornDown {
            lock.unlock()
            return
        }
        isTornDown = true
        readyHandler = nil
        let context = renderContext
        let gl = glContext
        let box = callbackBox
        renderContext = nil
        glContext = nil
        callbackBox = nil
        lock.unlock()

        box?.invalidate()
        guard let context, let gl else { return }
        // mpv's OpenGL objects can only be released with their GL context current.
        CGLLockContext(gl)
        let previous = CGLGetCurrentContext()
        CGLSetCurrentContext(gl)
        // The box must outlive the callback registration.
        withExtendedLifetime(box) {
            mpv_render_context_set_update_callback(context, nil, nil)
            mpv_render_context_free(context)
        }
        CGLSetCurrentContext(previous)
        CGLUnlockContext(gl)
        CGLReleaseContext(gl)
    }
}

/// Low-level `CAOpenGLLayer` host verified in Phase 1B (`PROV-04`) to achieve zero-copy `hwdec=videotoolbox` on M4.
/// Driven on-demand by `mpv_render_context_set_update_callback` so paused/idle video consumes zero GPU redraws.
private final class MPVVideoLayer: CAOpenGLLayer {
    let state: MPVRenderState

    init(mpvHandle: OpaquePointer) {
        self.state = MPVRenderState(mpvHandle: mpvHandle)
        super.init()
        self.state.hostLayer = self
        self.isAsynchronous = true
        self.needsDisplayOnBoundsChange = true
        self.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override init(layer: Any) {
        if let other = layer as? MPVVideoLayer {
            self.state = other.state
        } else {
            // An inert copy: with no handle it never creates a render context.
            self.state = MPVRenderState(mpvHandle: nil)
        }
        super.init(layer: layer)
    }

    /// No implicit Core Animation on the video: bounds and contents apply immediately.
    override func action(forKey event: String) -> (any CAAction)? { nil }

    fileprivate func markFrameReadyAndDisplay() {
        setNeedsDisplay()
    }

    fileprivate func requestForcedRedraw() {
        state.requestForcedRedraw()
        setNeedsDisplay()
    }

    override func copyCGLPixelFormat(forDisplayMask mask: UInt32) -> CGLPixelFormatObj {
        let coreProfile = CGLPixelFormatAttribute(kCGLOGLPVersion_3_2_Core.rawValue)
        let candidates: [[CGLPixelFormatAttribute]] = [
            [
                kCGLPFAAccelerated,
                kCGLPFADoubleBuffer,
                kCGLPFAColorSize, CGLPixelFormatAttribute(24),
                kCGLPFAAlphaSize, CGLPixelFormatAttribute(8),
                kCGLPFADepthSize, CGLPixelFormatAttribute(24),
                kCGLPFAOpenGLProfile, coreProfile,
                CGLPixelFormatAttribute(0),
            ],
            // Minimal fallback that also allows the software renderer.
            [
                kCGLPFAColorSize, CGLPixelFormatAttribute(24),
                kCGLPFAOpenGLProfile, coreProfile,
                CGLPixelFormatAttribute(0),
            ],
        ]
        for (index, attrs) in candidates.enumerated() {
            var pix: CGLPixelFormatObj?
            var num: GLint = 0
            let err = CGLChoosePixelFormat(attrs, &pix, &num)
            if err == kCGLNoError, let pix {
                return pix
            }
            videoLog.error("CGLChoosePixelFormat attempt \(index + 1) failed: \(err.rawValue)")
        }
        videoLog.error("Falling back to the CAOpenGLLayer default pixel format")
        return super.copyCGLPixelFormat(forDisplayMask: mask)
    }

    override func canDraw(
        inCGLContext ctx: CGLContextObj,
        pixelFormat pf: CGLPixelFormatObj,
        forLayerTime t: CFTimeInterval,
        displayTime ts: UnsafePointer<CVTimeStamp>?
    ) -> Bool {
        state.canDraw()
    }

    override func draw(
        inCGLContext ctx: CGLContextObj,
        pixelFormat pf: CGLPixelFormatObj,
        forLayerTime t: CFTimeInterval,
        displayTime ts: UnsafePointer<CVTimeStamp>?
    ) {
        CGLLockContext(ctx)
        defer { CGLUnlockContext(ctx) }
        CGLSetCurrentContext(ctx)
        let scale = contentsScale
        state.draw(in: ctx, size: CGSize(width: bounds.width * scale, height: bounds.height * scale))
        glFlush()
    }
}

/// AppKit container view hosting `MPVVideoLayer` and keeping backing scale in sync across displays.
@MainActor
public final class VideoSurfaceView: NSView {
    fileprivate let videoLayer: MPVVideoLayer

    fileprivate init(mpvHandle: OpaquePointer) {
        self.videoLayer = MPVVideoLayer(mpvHandle: mpvHandle)
        super.init(frame: NSRect(x: 0, y: 0, width: 1280, height: 720))
        self.wantsLayer = true
        self.videoLayer.frame = self.bounds
        self.videoLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        self.layer = self.videoLayer
        self.layer?.backgroundColor = NSColor.black.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let scale = window?.backingScaleFactor {
            videoLayer.contentsScale = scale
        }
    }

    public override func layout() {
        super.layout()
        videoLayer.frame = bounds
    }
}

/// One entry of the loaded file's chapter list.
public struct VideoChapter: Sendable, Equatable, Identifiable {
    public let id: Int
    public let title: String
    public let time: Double
}

/// Production `libmpv` video engine isolated behind `MediaVideoEngine` (`CAOpenGLLayer` + `hwdec=auto-safe`).
@MainActor
public final class LibMPVEngine: VideoEngineBackend {
    public private(set) var snapshot: VideoPlaybackSnapshot = .empty
    public var onSnapshotUpdate: ((VideoPlaybackSnapshot) -> Void)?

    public let surfaceView: VideoSurfaceView
    public let clientAPIVersion: String

    nonisolated(unsafe) private var mpv: OpaquePointer?
    nonisolated(unsafe) private var pollTimer: Timer?
    private let renderState: MPVRenderState
    private var fastPollTask: Task<Void, Never>?
    private var needsTrackRefresh = true
    private var lastSeekUptime: TimeInterval = 0
    /// Where the latest relative seek is heading, so quick presses add up exactly.
    private var pendingSeekTarget: Double?
    private var pendingLoadURL: URL?
    private var pendingAutoPlay = true
    private var pendingStartAt: Double?
    /// True between `loadfile` and mpv starting the new file; property reads would describe the old one.
    private var isAwaitingFile = false
    /// The exact string last given to `loadfile`, used to ignore events from a superseded load.
    private var loadingTarget: String?
    private var loadStartedUptime: TimeInterval = 0
    private var currentURL: URL?
    private var currentFileSizeBytes: Int64 = 0
    private var isRenderContextReady = false
    private var isTornDown = false

    public static var availableClientAPIVersion: String {
        let v = mpv_client_api_version()
        return "\(v >> 16).\(v & 0xFFFF)"
    }

    public init(hwdec: String = "auto-safe") throws {
        guard let handle = mpv_create() else {
            throw VideoPlayerError.initializationFailed(reason: "mpv_create() returned nil")
        }

        self.mpv = handle
        self.clientAPIVersion = Self.availableClientAPIVersion
        let surface = VideoSurfaceView(mpvHandle: handle)
        self.surfaceView = surface
        self.renderState = surface.videoLayer.state

        Self.setOption("terminal", "no", on: handle)
        Self.setOption("msg-level", "all=warn", on: handle)
        Self.setOption("vo", "libmpv", on: handle)
        Self.setOption("hwdec", hwdec, on: handle)
        Self.setOption("keep-open", "yes", on: handle)
        // A manual rotation must not carry over to the next video.
        Self.setOption("reset-on-next-file", "video-rotate", on: handle)
        Self.setOption("sub-auto", "fuzzy", on: handle)
        Self.setOption("volume", "100", on: handle)
        Self.setOption("volume-max", "150", on: handle)
        Self.setOption("demuxer-lavf-probesize", "262144", on: handle)
        Self.setOption("demuxer-lavf-analyzeduration", "0.25", on: handle)
        Self.setOption("demuxer-fastseek", "yes", on: handle)
        Self.setOption("demuxer-readahead-secs", "4", on: handle)
        Self.setOption("cache", "yes", on: handle)
        Self.setOption("framedrop", "vo", on: handle)
        Self.setOption("hr-seek-framedrop", "yes", on: handle)
        Self.setOption("vd-lavc-threads", "0", on: handle)
        Self.setOption("audio-display", "no", on: handle)
        Self.setOption("target-colorspace-hint", "yes", on: handle)
        Self.setOption("tone-mapping", "auto", on: handle)
        Self.setOption("audio-pitch-correction", "yes", on: handle)

        let initStatus = mpv_initialize(handle)
        guard initStatus >= 0 else {
            renderState.teardown()
            mpv_terminate_destroy(handle)
            self.mpv = nil
            throw VideoPlayerError.initializationFailed(reason: String(cString: mpv_error_string(initStatus)))
        }

        renderState.setReadyHandler { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isTornDown else { return }
                self.isRenderContextReady = true
                if let url = self.pendingLoadURL {
                    self.pendingLoadURL = nil
                    self.executeLoad(url: url, autoPlay: self.pendingAutoPlay)
                }
            }
        }

        startTelemetryTimer()
    }

    deinit {
        // A timer must be invalidated on the run loop that scheduled it.
        if let pollTimer {
            nonisolated(unsafe) let timer = pollTimer
            DispatchQueue.main.async { timer.invalidate() }
        }
        // The render context must be freed before the mpv core.
        renderState.teardown()
        if let handle = mpv {
            mpv_terminate_destroy(handle)
            mpv = nil
        }
    }

    public func load(url: URL) throws {
        try load(url: url, autoPlay: true)
    }

    public func load(url: URL, autoPlay: Bool, startAt: Double? = nil) throws {
        pendingStartAt = startAt
        let isRemote = !url.isFileURL
        let targetURL = isRemote ? url : url.standardizedFileURL
        if !isRemote && !VideoFormatRegistry.isSupportedVideoURL(targetURL) {
            throw VideoPlayerError.unsupportedFormat(fileName: targetURL.lastPathComponent)
        }

        clearSegmentLoop()
        currentURL = targetURL
        pendingAutoPlay = autoPlay
        if isRemote {
            currentFileSizeBytes = 0
        } else {
            let attrs = try? FileManager.default.attributesOfItem(atPath: targetURL.path)
            currentFileSizeBytes = (attrs?[.size] as? Int64) ?? 0
        }

        let displayName: String
        if isRemote {
            let last = targetURL.lastPathComponent
            displayName = (last.isEmpty || last == "/") ? (targetURL.host ?? targetURL.absoluteString) : last
        } else {
            displayName = targetURL.lastPathComponent
        }

        snapshot.state = .loading
        snapshot.timePos = startAt ?? 0
        snapshot.rotationDegrees = 0
        pendingSeekTarget = nil
        snapshot.duration = 0
        snapshot.videoTracks = []
        snapshot.audioTracks = []
        snapshot.subtitleTracks = []
        snapshot.metadata = VideoMetadata(
            fileURL: targetURL,
            fileName: displayName,
            fileSizeBytes: currentFileSizeBytes
        )
        emitSnapshot()

        if isRenderContextReady {
            executeLoad(url: targetURL, autoPlay: autoPlay)
        } else {
            pendingLoadURL = targetURL
            surfaceView.videoLayer.requestForcedRedraw()
        }
    }

    public func play() {
        setFlag("pause", false)
        snapshot.state = .playing
        emitSnapshot()
    }

    public func pause() {
        setFlag("pause", true)
        snapshot.state = .paused
        emitSnapshot()
    }

    public func togglePlayPause() {
        guard mpv != nil else { return }
        if snapshot.state == .ended {
            seek(to: 0)
            play()
            return
        }
        sendCommand(["cycle", "pause"])
        refreshSnapshot()
    }

    public var localFileURL: URL? {
        guard let currentURL, currentURL.isFileURL else { return nil }
        return currentURL
    }

    public func stepFrame(backward: Bool) {
        guard localFileURL != nil, !isAwaitingFile else { return }
        pause()
        _ = sendCommand([backward ? "frame-back-step" : "frame-step"])
    }

    public func clearSegmentLoop() {
        _ = setPropertyString("ab-loop-b", value: "no")
        _ = setPropertyString("ab-loop-a", value: "no")
    }

    public func repeatSegment(from start: Double, to end: Double) -> Bool {
        guard !isAwaitingFile, localFileURL != nil, start.isFinite, end.isFinite,
              start >= 0, end > start, end <= snapshot.duration else { return false }
        clearSegmentLoop()
        guard setPropertyString("ab-loop-a", value: String(start)),
              setPropertyString("ab-loop-b", value: String(end)) else {
            clearSegmentLoop()
            return false
        }
        seek(to: start)
        return true
    }

    public func seek(to seconds: Double) {
        let clamped = max(0, snapshot.duration > 0 ? min(seconds, snapshot.duration) : seconds)
        sendCommand(["seek", String(format: "%.3f", clamped), "absolute"])
        pendingSeekTarget = nil
        snapshot.timePos = clamped
        emitSnapshot()
    }

    public func seek(by delta: Double) {
        guard let handle = mpv, !isTornDown else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // Polled `timePos` can be half a second old, so read the live position. During a burst,
        // mpv may not have acted on the last request yet, so build on its target instead.
        let base: Double
        if let pendingSeekTarget, now - lastSeekUptime < 0.4 {
            base = pendingSeekTarget
        } else {
            base = getDouble("time-pos", on: handle) ?? snapshot.timePos
        }
        var target = max(0, base + delta)
        if snapshot.duration > 0 { target = min(target, snapshot.duration) }
        lastSeekUptime = now
        pendingSeekTarget = target
        // Always exact: keyframe seeks can jump far more or less than asked.
        sendCommandAsync(["seek", String(format: "%.3f", target), "absolute+exact"])
        snapshot.timePos = target
        emitSnapshot()
    }

    public func setVolume(_ volume: Double) {
        let clamped = min(max(volume, 0), 150)
        setProperty("volume", String(format: "%.1f", clamped))
        snapshot.volume = clamped
        emitSnapshot()
    }

    public func toggleMute() {
        sendCommand(["cycle", "mute"])
        refreshSnapshot()
    }

    public func setSpeed(_ speed: Double) {
        let clamped = min(max(speed, 0.25), 16.0)
        setProperty("speed", String(format: "%.2f", clamped))
        snapshot.playbackSpeed = clamped
        emitSnapshot()
    }

    public func setLoop(_ enabled: Bool) {
        setProperty("loop-file", enabled ? "inf" : "no")
        snapshot.isLooping = enabled
        emitSnapshot()
    }

    // MARK: - Tracks

    public func selectVideoTrack(id: Int?) {
        setProperty("vid", id.map(String.init) ?? "no")
        needsTrackRefresh = true
        refreshSnapshot()
    }

    public func selectAudioTrack(id: Int?) {
        setProperty("aid", id.map(String.init) ?? "no")
        needsTrackRefresh = true
        refreshSnapshot()
    }

    public func selectSubtitleTrack(id: Int?) {
        setProperty("sid", id.map(String.init) ?? "no")
        needsTrackRefresh = true
        refreshSnapshot()
    }

    public func addExternalSubtitle(url: URL) throws {
        let standardized = url.standardizedFileURL
        guard VideoFormatRegistry.isSupportedSubtitleURL(standardized) else {
            throw VideoPlayerError.unsupportedFormat(fileName: standardized.lastPathComponent)
        }
        sendCommand(["sub-add", standardized.path, "select"])
        needsTrackRefresh = true
        refreshSnapshot()
    }

    // MARK: - Video Quick Settings

    public func setAspectRatio(_ value: String) {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let mpvValue = (normalized.isEmpty || normalized == "-1") ? "-1" : normalized
        setProperty("video-aspect-override", mpvValue)
        snapshot.aspectRatio = mpvValue
        surfaceView.videoLayer.requestForcedRedraw()
        emitSnapshot()
    }

    public func setCrop(_ value: String) {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.isEmpty || normalized.lowercased() == "none" {
            setProperty("video-crop", "")
            snapshot.cropRatio = ""
            surfaceView.videoLayer.requestForcedRedraw()
            emitSnapshot()
            return
        }

        // Parse "W:H" ratio and apply a centered crop against native video dimensions.
        let parts = normalized.split(separator: ":").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        if parts.count == 2, parts[0] > 0, parts[1] > 0 {
            let targetRatio = parts[0] / parts[1]
            let vw = snapshot.metadata?.width ?? 0
            let vh = snapshot.metadata?.height ?? 0
            if vw > 0 && vh > 0 {
                let sourceRatio = Double(vw) / Double(vh)
                let cropW: Int
                let cropH: Int
                if targetRatio > sourceRatio {
                    cropW = vw
                    cropH = max(2, Int((Double(vw) / targetRatio).rounded()))
                } else {
                    cropH = vh
                    cropW = max(2, Int((Double(vh) * targetRatio).rounded()))
                }
                setProperty("video-crop", "\(cropW)x\(cropH)")
            } else {
                setProperty("video-crop", normalized)
            }
        } else {
            setProperty("video-crop", normalized)
        }

        snapshot.cropRatio = normalized
        surfaceView.videoLayer.requestForcedRedraw()
        emitSnapshot()
    }

    public func setRotation(_ degrees: Int) {
        let valid = ((degrees % 360) + 360) % 360
        let snapped = [0, 90, 180, 270].min(by: { abs($0 - valid) < abs($1 - valid) }) ?? 0
        setProperty("video-rotate", String(snapped))
        snapshot.rotationDegrees = snapped
        surfaceView.videoLayer.requestForcedRedraw()
        emitSnapshot()
    }

    public func setHardwareDecoding(_ enabled: Bool) {
        setProperty("hwdec", enabled ? "auto-safe" : "no")
        snapshot.isHardwareDecodingEnabled = enabled
        emitSnapshot()
    }

    public func setDeinterlace(_ enabled: Bool) {
        setProperty("deinterlace", enabled ? "yes" : "no")
        snapshot.isDeinterlaceEnabled = enabled
        emitSnapshot()
    }

    public func setHDRToneMapping(_ enabled: Bool) {
        setProperty("target-colorspace-hint", enabled ? "yes" : "no")
        setProperty("tone-mapping", enabled ? "auto" : "clip")
        snapshot.isHDRToneMappingEnabled = enabled
        surfaceView.videoLayer.requestForcedRedraw()
        emitSnapshot()
    }

    public func setBrightness(_ value: Double) {
        let clamped = min(max(value, -100), 100)
        setProperty("brightness", String(format: "%.0f", clamped))
        snapshot.equalizer.brightness = clamped
        emitSnapshot()
    }

    public func setContrast(_ value: Double) {
        let clamped = min(max(value, -100), 100)
        setProperty("contrast", String(format: "%.0f", clamped))
        snapshot.equalizer.contrast = clamped
        emitSnapshot()
    }

    public func setSaturation(_ value: Double) {
        let clamped = min(max(value, -100), 100)
        setProperty("saturation", String(format: "%.0f", clamped))
        snapshot.equalizer.saturation = clamped
        emitSnapshot()
    }

    public func setGamma(_ value: Double) {
        let clamped = min(max(value, -100), 100)
        setProperty("gamma", String(format: "%.0f", clamped))
        snapshot.equalizer.gamma = clamped
        emitSnapshot()
    }

    public func setHue(_ value: Double) {
        let clamped = min(max(value, -100), 100)
        setProperty("hue", String(format: "%.0f", clamped))
        snapshot.equalizer.hue = clamped
        emitSnapshot()
    }

    public func resetEqualizer() {
        setProperty("brightness", "0")
        setProperty("contrast", "0")
        setProperty("saturation", "0")
        setProperty("gamma", "0")
        setProperty("hue", "0")
        snapshot.equalizer = .neutral
        emitSnapshot()
    }

    // MARK: - Audio Quick Settings

    public func setAudioDelay(_ seconds: Double) {
        let clamped = min(max(seconds, -10.0), 10.0)
        setProperty("audio-delay", String(format: "%.3f", clamped))
        snapshot.audioDelay = clamped
        emitSnapshot()
    }

    public func setAudioPitchCorrection(_ enabled: Bool) {
        setProperty("audio-pitch-correction", enabled ? "yes" : "no")
        snapshot.isAudioPitchCorrectionEnabled = enabled
        emitSnapshot()
    }

    // MARK: - Subtitle Quick Settings

    public func setSubtitlesVisible(_ visible: Bool) {
        setFlag("sub-visibility", visible)
        snapshot.areSubtitlesVisible = visible
        emitSnapshot()
    }

    public func setSubtitleDelay(_ seconds: Double) {
        let clamped = min(max(seconds, -30.0), 30.0)
        setProperty("sub-delay", String(format: "%.3f", clamped))
        snapshot.subtitleDelay = clamped
        emitSnapshot()
    }

    public func setSubtitleScale(_ scale: Double) {
        let clamped = min(max(scale, 0.25), 3.0)
        setProperty("sub-scale", String(format: "%.2f", clamped))
        snapshot.subtitleScale = clamped
        emitSnapshot()
    }

    public func setSubtitlePosition(_ position: Int) {
        let clamped = min(max(position, 0), 100)
        setProperty("sub-pos", String(clamped))
        snapshot.subtitlePosition = clamped
        emitSnapshot()
    }

    public func stop() {
        pendingLoadURL = nil
        currentURL = nil
        currentFileSizeBytes = 0
        sendCommand(["stop"])
        snapshot = .empty
        emitSnapshot()
    }

    public func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        pollTimer?.invalidate()
        pollTimer = nil
        fastPollTask?.cancel()
        fastPollTask = nil
        renderState.teardown()
        if let handle = mpv {
            mpv_terminate_destroy(handle)
            mpv = nil
        }
    }

    @discardableResult
    public func setPropertyString(_ name: String, value: String) -> Bool {
        guard let handle = mpv, !isTornDown else { return false }
        return mpv_set_property_string(handle, name, value) >= 0
    }

    /// Chapters of the loaded file, read on demand from mpv's `chapter-list`.
    public func chapters() -> [VideoChapter] {
        guard let handle = mpv, !isTornDown else { return [] }
        let count = Int(getInt64("chapter-list/count", on: handle) ?? 0)
        return (0..<max(count, 0)).map { index in
            let title = getString("chapter-list/\(index)/title", on: handle)
            return VideoChapter(
                id: index,
                title: title.flatMap { $0.isEmpty ? nil : $0 } ?? "Chapter \(index + 1)",
                time: getDouble("chapter-list/\(index)/time", on: handle) ?? 0
            )
        }
    }

    // MARK: - Private helpers

    private func executeLoad(url: URL, autoPlay: Bool) {
        drainPendingEvents()

        let isRemote = !url.isFileURL
        let loadTarget = isRemote ? url.absoluteString : url.path
        let label = snapshot.metadata?.fileName ?? (isRemote ? url.absoluteString : url.lastPathComponent)

        if !isRemote {
            guard FileManager.default.fileExists(atPath: url.path) else {
                snapshot.state = .error("File not found: \(label)")
                emitSnapshot()
                return
            }
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                snapshot.state = .error("Permission denied for \(label). Re-open its folder to restore access.")
                emitSnapshot()
                return
            }
        }

        needsTrackRefresh = true
        setProperty("start", pendingStartAt.map { String(format: "%.3f", $0) } ?? "none")
        isAwaitingFile = true
        loadingTarget = loadTarget
        loadStartedUptime = ProcessInfo.processInfo.systemUptime
        let status = sendCommandAsync(["loadfile", loadTarget, "replace"])
        if status < 0 {
            let msg = String(cString: mpv_error_string(status))
            snapshot.state = .error("loadfile failed for \(label): \(msg)")
            emitSnapshot()
            return
        }

        setFlagAsync("pause", !autoPlay)
        startFastLoadPolling()
    }

    private func startFastLoadPolling() {
        fastPollTask?.cancel()
        fastPollTask = Task { [weak self] in
            for _ in 0..<48 {
                try? await Task.sleep(nanoseconds: 25_000_000)
                guard !Task.isCancelled, let self, !self.isTornDown else { return }
                self.refreshSnapshot()
                if self.snapshot.state != .loading {
                    return
                }
            }
        }
    }

    private func drainPendingEvents() {
        guard let handle = mpv, !isTornDown else { return }
        while let ev = mpv_wait_event(handle, 0) {
            if ev.pointee.event_id == MPV_EVENT_NONE {
                break
            }
        }
    }

    private func startTelemetryTimer() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                // Property reads wait on the core, so leave it alone while it is seeking.
                guard let self, ProcessInfo.processInfo.systemUptime - self.lastSeekUptime > 0.4 else { return }
                self.refreshSnapshot(skipIdleProperties: true)
            }
        }
    }

    private func refreshSnapshot(skipIdleProperties: Bool = false) {
        guard let handle = mpv, !isTornDown else { return }

        // Drain pending events non-blockingly so end-of-file and error notifications are processed promptly.
        var sawPlaybackEvent = false
        while let ev = mpv_wait_event(handle, 0) {
            if ev.pointee.event_id == MPV_EVENT_NONE {
                break
            }
            sawPlaybackEvent = true
            // During rapid switching, START_FILE / FILE_LOADED / END_FILE of an older load can
            // still be queued. Only the file we last asked for may clear the waiting flag.
            if ev.pointee.event_id == MPV_EVENT_START_FILE || ev.pointee.event_id == MPV_EVENT_FILE_LOADED {
                let path = getString("path", on: handle)
                if path == nil || path == loadingTarget {
                    isAwaitingFile = false
                }
            }
            if isAwaitingFile { continue }
            // Cleared once opened, so that looping restarts from the beginning.
            if ev.pointee.event_id == MPV_EVENT_FILE_LOADED {
                setProperty("start", "none")
            }
            if ev.pointee.event_id == MPV_EVENT_FILE_LOADED || ev.pointee.event_id == MPV_EVENT_PLAYBACK_RESTART {
                if case .error = snapshot.state {
                    snapshot.state = .loading
                }
                if ev.pointee.event_id == MPV_EVENT_FILE_LOADED {
                    needsTrackRefresh = true
                }
                // Not on FILE_LOADED: no frame is decoded yet, and a forced draw would paint
                // black over the previous picture. mpv's update callback draws the first frame.
                if ev.pointee.event_id == MPV_EVENT_PLAYBACK_RESTART {
                    surfaceView.videoLayer.requestForcedRedraw()
                }
            } else if ev.pointee.event_id == MPV_EVENT_END_FILE {
                let endPtr = ev.pointee.data?.assumingMemoryBound(to: mpv_event_end_file.self)
                if let reason = endPtr?.pointee.reason {
                    if reason == MPV_END_FILE_REASON_ERROR {
                        let code = endPtr?.pointee.error ?? 0
                        let msg = String(cString: mpv_error_string(code))
                        let name = currentURL?.lastPathComponent ?? "video"
                        snapshot.state = .error("\(msg) (\(name), code \(code))")
                    } else if reason == MPV_END_FILE_REASON_EOF {
                        snapshot.state = .ended
                    }
                }
            }
        }

        // Fail-safe: never stay stuck loading if mpv reports the path in a different form.
        if isAwaitingFile, ProcessInfo.processInfo.systemUptime - loadStartedUptime > 1.5 {
            isAwaitingFile = false
        }

        guard let url = currentURL, !isAwaitingFile else { return }

        if skipIdleProperties, !sawPlaybackEvent, snapshot.state != .playing, snapshot.state != .loading {
            return
        }

        let duration = getDouble("duration", on: handle) ?? snapshot.duration
        // While a file is opening, each read below can wait on a busy core. Until there is
        // something to show, ask only what decides that.
        if snapshot.state == .loading, duration <= 0,
           (getInt64("video-params/w", on: handle) ?? 0) == 0,
           !getFlag("eof-reached", on: handle) {
            return
        }

        let timePos = getDouble("time-pos", on: handle) ?? snapshot.timePos
        let paused = getFlag("pause", on: handle)
        let eofReached = getFlag("eof-reached", on: handle)
        let volume = getDouble("volume", on: handle) ?? snapshot.volume
        let muted = getFlag("mute", on: handle)
        let speed = getDouble("speed", on: handle) ?? snapshot.playbackSpeed
        let drops = Int(getInt64("drop-frame-count", on: handle) ?? 0)
        let width = Int(getInt64("video-params/w", on: handle) ?? 0)
        let height = Int(getInt64("video-params/h", on: handle) ?? 0)
        let fps = getDouble("estimated-vf-fps", on: handle) ?? (getDouble("container-fps", on: handle) ?? 0)
        let vCodec = getString("video-codec", on: handle)
        let aCodec = getString("audio-codec-name", on: handle)
        let hwdec = getString("hwdec-current", on: handle) ?? "none"

        let newState: VideoPlaybackState
        if case .error = snapshot.state {
            newState = snapshot.state
        } else if eofReached {
            newState = .ended
        } else if paused {
            newState = duration > 0 ? .paused : .loading
        } else {
            newState = duration > 0 || width > 0 ? .playing : .loading
        }

        let videoTracks: [VideoTrackInfo]
        let audioTracks: [VideoTrackInfo]
        let subTracks: [VideoTrackInfo]
        if needsTrackRefresh {
            let tracks = readTracks(on: handle)
            videoTracks = tracks.0
            audioTracks = tracks.1
            subTracks = tracks.2
            if !videoTracks.isEmpty || !audioTracks.isEmpty || !subTracks.isEmpty || duration > 0 {
                needsTrackRefresh = false
            }
        } else {
            videoTracks = snapshot.videoTracks
            audioTracks = snapshot.audioTracks
            subTracks = snapshot.subtitleTracks
        }

        snapshot.state = newState
        snapshot.timePos = timePos
        snapshot.duration = duration
        snapshot.volume = volume
        snapshot.isMuted = muted
        snapshot.playbackSpeed = speed
        snapshot.dropFrameCount = drops
        snapshot.videoTracks = videoTracks
        snapshot.audioTracks = audioTracks
        snapshot.subtitleTracks = subTracks
        snapshot.metadata = VideoMetadata(
            fileURL: url,
            fileName: url.lastPathComponent,
            fileSizeBytes: currentFileSizeBytes,
            duration: duration,
            width: width,
            height: height,
            fps: fps,
            videoCodec: vCodec,
            audioCodec: aCodec,
            hwdecCurrent: hwdec
        )
        emitSnapshot()
    }

    private func readTracks(on handle: OpaquePointer) -> ([VideoTrackInfo], [VideoTrackInfo], [VideoTrackInfo]) {
        let count = Int(getInt64("track-list/count", on: handle) ?? 0)
        guard count > 0 else { return ([], [], []) }

        var video: [VideoTrackInfo] = []
        var audio: [VideoTrackInfo] = []
        var subs: [VideoTrackInfo] = []

        for idx in 0..<count {
            guard let typeStr = getString("track-list/\(idx)/type", on: handle) else { continue }
            guard let id64 = getInt64("track-list/\(idx)/id", on: handle) else { continue }
            let title = getString("track-list/\(idx)/title", on: handle)
            let lang = getString("track-list/\(idx)/lang", on: handle)
            let codec = getString("track-list/\(idx)/codec", on: handle)
            let selected = getFlag("track-list/\(idx)/selected", on: handle)
            let external = getFlag("track-list/\(idx)/external", on: handle)
            let isDefault = getFlag("track-list/\(idx)/default", on: handle)

            if typeStr == "video" {
                let w = Int(getInt64("track-list/\(idx)/demux-w", on: handle) ?? 0)
                let h = Int(getInt64("track-list/\(idx)/demux-h", on: handle) ?? 0)
                let fps = getDouble("track-list/\(idx)/demux-fps", on: handle) ?? 0
                video.append(
                    VideoTrackInfo(
                        id: Int(id64),
                        kind: .video,
                        title: title,
                        language: lang,
                        codec: codec,
                        isSelected: selected,
                        isExternal: external,
                        isDefault: isDefault,
                        width: w,
                        height: h,
                        fps: fps
                    )
                )
            } else if typeStr == "audio" {
                audio.append(
                    VideoTrackInfo(
                        id: Int(id64),
                        kind: .audio,
                        title: title,
                        language: lang,
                        codec: codec,
                        isSelected: selected,
                        isExternal: external,
                        isDefault: isDefault
                    )
                )
            } else if typeStr == "sub" {
                subs.append(
                    VideoTrackInfo(
                        id: Int(id64),
                        kind: .subtitle,
                        title: title,
                        language: lang,
                        codec: codec,
                        isSelected: selected,
                        isExternal: external,
                        isDefault: isDefault
                    )
                )
            }
        }
        return (video, audio, subs)
    }

    private func emitSnapshot() {
        onSnapshotUpdate?(snapshot)
    }

    @discardableResult
    private func sendCommand(_ args: [String]) -> Int32 {
        guard let handle = mpv, !isTornDown else { return -1 }
        let cArgs = args.map { strdup($0) } + [nil]
        defer { cArgs.forEach { if let p = $0 { free(p) } } }
        var mutable = cArgs.map { $0.map { UnsafePointer($0) } }
        return mutable.withUnsafeMutableBufferPointer { buf in
            mpv_command(handle, buf.baseAddress)
        }
    }

    @discardableResult
    private func sendCommandAsync(_ args: [String]) -> Int32 {
        guard let handle = mpv, !isTornDown else { return -1 }
        let cArgs = args.map { strdup($0) } + [nil]
        defer { cArgs.forEach { if let p = $0 { free(p) } } }
        var mutable = cArgs.map { $0.map { UnsafePointer($0) } }
        return mutable.withUnsafeMutableBufferPointer { buf in
            mpv_command_async(handle, 0, buf.baseAddress)
        }
    }

    private static func setOption(_ name: String, _ value: String, on handle: OpaquePointer) {
        _ = mpv_set_option_string(handle, name, value)
    }

    private func setProperty(_ name: String, _ value: String) {
        guard let handle = mpv, !isTornDown else { return }
        _ = mpv_set_property_string(handle, name, value)
    }

    private func setFlag(_ name: String, _ value: Bool) {
        guard let handle = mpv, !isTornDown else { return }
        var flag: Int32 = value ? 1 : 0
        _ = mpv_set_property(handle, name, MPV_FORMAT_FLAG, &flag)
    }

    private func setFlagAsync(_ name: String, _ value: Bool) {
        guard let handle = mpv, !isTornDown else { return }
        var flag: Int32 = value ? 1 : 0
        _ = mpv_set_property_async(handle, 0, name, MPV_FORMAT_FLAG, &flag)
    }

    private func getString(_ name: String, on handle: OpaquePointer) -> String? {
        guard let cStr = mpv_get_property_string(handle, name) else { return nil }
        defer { mpv_free(cStr) }
        return String(cString: cStr)
    }

    private func getDouble(_ name: String, on handle: OpaquePointer) -> Double? {
        var value: Double = 0
        guard mpv_get_property(handle, name, MPV_FORMAT_DOUBLE, &value) >= 0 else { return nil }
        return value
    }

    private func getInt64(_ name: String, on handle: OpaquePointer) -> Int64? {
        var value: Int64 = 0
        guard mpv_get_property(handle, name, MPV_FORMAT_INT64, &value) >= 0 else { return nil }
        return value
    }

    private func getFlag(_ name: String, on handle: OpaquePointer) -> Bool {
        var value: Int32 = 0
        guard mpv_get_property(handle, name, MPV_FORMAT_FLAG, &value) >= 0 else { return false }
        return value != 0
    }
}
