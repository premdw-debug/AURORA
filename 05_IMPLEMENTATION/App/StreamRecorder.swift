import AppKit
import Observation
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

/// LibMPVEngine conforms to this in VideoResumeStore.swift.
@MainActor
protocol StreamRecordingEngine: AnyObject {
    /// Wraps mpv_set_property_string. Returns true when mpv reports success.
    func setMPVProperty(_ name: String, value: String) -> Bool
}

enum StreamRecorderError: LocalizedError {
    case engineRefused
    case permissionDenied
    case viewNotOnScreen
    case needsMacOS15

    var errorDescription: String? {
        switch self {
        case .engineRefused: "The video engine could not start recording."
        case .permissionDenied: "Allow AURORA in System Settings > Privacy & Security > Screen & System Audio Recording, then reopen AURORA."
        case .viewNotOnScreen: "The stream must be visible on screen to record it."
        case .needsMacOS15: "Recording web streams requires macOS 15 or later."
        }
    }
}

@MainActor
@Observable
final class StreamRecorder {
    private(set) var isRecording = false
    private(set) var isBusy = false
    private(set) var outputURL: URL?
    private(set) var lastSavedURL: URL?
    private(set) var elapsedSeconds = 0
    private(set) var fileSizeBytes: Int64 = 0
    var errorMessage: String?

    var formattedDuration: String {
        let h = elapsedSeconds / 3600
        let m = (elapsedSeconds % 3600) / 60
        let s = elapsedSeconds % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    var formattedFileSize: String? {
        guard fileSizeBytes > 0 else { return nil }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: fileSizeBytes)
    }

    @ObservationIgnored private weak var engine: (any StreamRecordingEngine)?
    @ObservationIgnored private var stopCapture: (() async -> Void)?
    @ObservationIgnored private var meterTask: Task<Void, Never>?

    // MARK: Direct streams (mpv writes the incoming stream without re-encoding)

    func toggleNative(engine: any StreamRecordingEngine) async {
        if isRecording { await stop(); return }
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        errorMessage = nil

        guard let url = await chooseDestination(type: UTType(filenameExtension: "mkv") ?? .movie, ext: "mkv") else { return }
        guard engine.setMPVProperty("stream-record", value: url.path) else {
            errorMessage = StreamRecorderError.engineRefused.localizedDescription
            return
        }
        self.engine = engine
        beginMetering(url: url)
    }

    // MARK: Web streams (ScreenCaptureKit, cropped to the web view)

    func toggleWeb(view: NSView) async {
        if isRecording { await stop(); return }
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        errorMessage = nil

        do {
            guard #available(macOS 15.0, *) else { throw StreamRecorderError.needsMacOS15 }
            guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                throw StreamRecorderError.permissionDenied
            }
            guard let url = await chooseDestination(type: .mpeg4Movie, ext: "mp4") else { return }

            let capture = WebCapture { [weak self] message in
                Task { @MainActor in
                    self?.errorMessage = message
                    await self?.stop()
                }
            }
            try await capture.start(view: view, url: url)
            stopCapture = { await capture.stop() }
            beginMetering(url: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Safe to call when nothing is recording.
    func stop() async {
        guard isRecording else { return }
        let saved = outputURL
        isRecording = false
        stopMetering()
        stopNativeNow()
        let finish = stopCapture
        stopCapture = nil
        await finish?()
        if let saved, FileManager.default.fileExists(atPath: saved.path) {
            lastSavedURL = saved
        }
    }

    /// Synchronous path for AppContainer.shutdown().
    func stopNativeNow() {
        guard let engine else { return }
        _ = engine.setMPVProperty("stream-record", value: "")
        self.engine = nil
        isRecording = false
        stopMetering()
    }

    func revealLastRecording() {
        guard let lastSavedURL, FileManager.default.fileExists(atPath: lastSavedURL.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([lastSavedURL])
    }

    func dismissLastSaved() {
        lastSavedURL = nil
    }

    private func beginMetering(url: URL) {
        outputURL = url
        lastSavedURL = nil
        elapsedSeconds = 0
        fileSizeBytes = 0
        isRecording = true
        meterTask?.cancel()
        meterTask = Task { @MainActor [weak self] in
            let start = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isRecording else { break }
                self.elapsedSeconds = max(0, Int(Date().timeIntervalSince(start)))
                if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value {
                    self.fileSizeBytes = size
                }
            }
        }
    }

    private func stopMetering() {
        meterTask?.cancel()
        meterTask = nil
    }

    private func chooseDestination(type: UTType, ext: String) async -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        panel.nameFieldStringValue = "AURORA Stream \(formatter.string(from: Date())).\(ext)"
        panel.message = "Choose a new filename. Recordings cannot replace existing files."
        guard await panel.begin() == .OK, let url = panel.url else { return nil }
        // Both recording engines write directly to their destination. Never delete
        // an existing file just to attempt a recording that may fail to start.
        guard !FileManager.default.fileExists(atPath: url.path),
              (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil else {
            errorMessage = "That name is already in use. Choose a new filename for the recording."
            return nil
        }
        return url
    }
}

@available(macOS 15.0, *)
@MainActor
private final class WebCapture {
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var tracker: Task<Void, Never>?
    private let delegate: CaptureDelegate

    init(onFailure: @escaping @Sendable (String) -> Void) {
        delegate = CaptureDelegate(onFailure: onFailure)
    }

    func start(view: NSView, url: URL) async throws {
        guard let window = view.window, let screen = window.screen,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let rect = Self.sourceRect(of: view, on: screen)
        else { throw StreamRecorderError.viewNotOnScreen }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw StreamRecorderError.viewNotOnScreen
        }
        // WebKit plays audio from helper processes, so include those alongside AURORA.
        let apps = content.applications.filter {
            $0.processID == ProcessInfo.processInfo.processIdentifier
                || $0.bundleIdentifier.hasPrefix("com.apple.WebKit")
        }
        let filter = SCContentFilter(display: display, including: apps, exceptingWindows: [])

        let scale = screen.backingScaleFactor
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = rect
        configuration.width = max(2, Int(rect.width * scale) / 2 * 2)
        configuration.height = max(2, Int(rect.height * scale) / 2 * 2)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.capturesAudio = true
        configuration.showsCursor = false

        let stream = SCStream(filter: filter, configuration: configuration, delegate: delegate)
        let settings = SCRecordingOutputConfiguration()
        settings.outputURL = url
        settings.outputFileType = .mp4
        settings.videoCodecType = .h264
        let output = SCRecordingOutput(configuration: settings, delegate: delegate)
        try stream.addRecordingOutput(output)
        try await stream.startCapture()
        self.stream = stream
        self.output = output

        // Follow the web view when the window moves, resizes, or the sidebar slides.
        tracker = Task { [weak view] in
            var last = rect
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let view, let screen = view.window?.screen,
                      let next = Self.sourceRect(of: view, on: screen), next != last else { continue }
                last = next
                let nextScale = screen.backingScaleFactor
                _ = nextScale
                configuration.sourceRect = next
                try? await stream.updateConfiguration(configuration)
            }
        }
    }

    func stop() async {
        tracker?.cancel()
        tracker = nil
        try? await stream?.stopCapture()
        stream = nil
        output = nil
    }

    /// Display-local points with a top-left origin.
    private static func sourceRect(of view: NSView, on screen: NSScreen) -> CGRect? {
        guard let window = view.window else { return nil }
        let global = window.convertToScreen(view.convert(view.bounds, to: nil))
        let visible = global.intersection(screen.frame)
        guard visible.width >= 2, visible.height >= 2 else { return nil }
        return CGRect(x: visible.minX - screen.frame.minX,
                      y: screen.frame.maxY - visible.maxY,
                      width: visible.width,
                      height: visible.height)
    }
}

@available(macOS 15.0, *)
private final class CaptureDelegate: NSObject, SCStreamDelegate, SCRecordingOutputDelegate, Sendable {
    let onFailure: @Sendable (String) -> Void

    init(onFailure: @escaping @Sendable (String) -> Void) {
        self.onFailure = onFailure
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onFailure(error.localizedDescription)
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        onFailure(error.localizedDescription)
    }
}
