import AppKit
import AVKit
import CoreImage
import CoreImage.CIFilterBuiltins
import AuroraDatabase
import AVFoundation
import FileAccessService
import ImageIO
import SwiftUI
import Vision

private actor LibraryAnalysis {
    func analyze(_ item: AuroraDatabase.Candidate, in db: AuroraDatabase) async throws {
        let url = URL(fileURLWithPath: item.path)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Never trigger bulk downloads of unmaterialized cloud stubs during background analysis.
        if CloudHydrationState.state(for: url) == .notDownloaded {
            throw CocoaError(.fileReadUnknown)
        }
        if !item.photo {
            let fields = try await AVURLAsset(url: url).loadMetadata(for: .quickTimeMetadata)
            let field = AVMetadataItem.metadataItems(from: fields, filteredByIdentifier: .quickTimeMetadataContentIdentifier).first
            let value = try await field?.load(.stringValue)
            try Task.checkCancellation()
            try db.storeDiscovery(item, words: "", labels: "", fingerprint: nil, pair: value.flatMap { UUID(uuidString: $0)?.uuidString })
            return
        }
        try autoreleasepool {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048, kCGImageSourceCreateThumbnailWithTransform: true]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let maker = props?[kCGImagePropertyMakerAppleDictionary] as? [String: Any]
            let pair = (maker?["17"] as? String).flatMap { UUID(uuidString: $0)?.uuidString }
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .accurate
            text.automaticallyDetectsLanguage = true
            let classification = VNClassifyImageRequest()
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([text, classification])
            let words = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            let labels = (classification.results ?? []).filter { $0.confidence >= 0.3 }.prefix(12).map(\.identifier).joined(separator: " ")
            try Task.checkCancellation()
            try db.storeDiscovery(item, words: String(words.prefix(32000)), labels: labels, fingerprint: differenceHash(image), pair: pair)
        }
    }

    private func differenceHash(_ image: CGImage) -> Int64? {
        guard let context = CGContext(data: nil, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue), let data = context.data else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 8))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var result: Int64 = 0
        for i in 0..<64 {
            let offset = i + i / 8
            result = (result << 1) | (pixels[offset] > pixels[offset + 1] ? 1 : 0)
        }
        return result
    }
}

@MainActor @Observable final class DiscoveryJob {
    var task: Task<Void, Never>?
    var status = ""
    func start(_ container: AppContainer, clear: Bool = false) {
        guard task == nil, let db = container.database else { return }
        status = clear ? "Clearing…" : "Preparing…"
        task = Task(priority: .utility) {
            defer {
                task = nil
                if !container.searchQuery.isEmpty { container.updateSearchQuery(container.searchQuery) }
            }
            do {
                if clear {
                    try await Task.detached { try db.clearDiscovery() }.value
                    status = "Search analysis cleared."
                    return
                }
                let worker = LibraryAnalysis()
                let items = try await Task.detached { try db.unprocessedMedia() }.value
                var failed = 0
                for (i, item) in items.enumerated() {
                    try Task.checkCancellation()
                    let power = ProcessInfo.processInfo
                    if power.thermalState == .critical || power.thermalState == .serious {
                        status = "Stopped for temperature. Resume when your Mac cools down."
                        return
                    }
                    status = "Analyzing \(i+1) of \(items.count) · \(failed) skipped"
                    if power.isLowPowerModeEnabled { try await Task.sleep(for: .milliseconds(500)) }
                    do { try await worker.analyze(item, in: db) }
                    catch { try Task.checkCancellation(); failed += 1 }
                }
                status = "Processed \(items.count - failed) · \(failed) skipped"
            } catch is CancellationError { status = "Stopped. Run again to resume." }
            catch { status = error.localizedDescription }
        }
    }
}

struct DiscoverySettings: View {
    let container: AppContainer
    @State private var confirm = false
    var body: some View {
        let job = container.discovery
        Section("Photo search & Live Photos") {
            Text("Analyze public photos and MOV files on this Mac. Recognized text, labels, fingerprints and pairing IDs are stored unencrypted in the catalog and its backups. Clearing does not erase backups.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if let task = job.task {
                    ProgressView().controlSize(.small)
                    Button("Stop") { task.cancel() }
                } else {
                    Button("Index New Media") { job.start(container) }
                    Button("Clear Analysis…", role: .destructive) { confirm = true }
                }
            }.disabled(container.database == nil)
            if !job.status.isEmpty { Text(job.status) }
        }.confirmationDialog("Clear photo search analysis and pairings?", isPresented: $confirm) {
            Button("Clear Analysis", role: .destructive) { job.start(container, clear: true) }
        }
    }
}

private struct SystemPlayer: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.allowsPictureInPicturePlayback = true
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {}
    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

// Keep the RAW graph lazy and serialize renders so scrolling cannot start a decode per core.
private actor RawTiles {
    private var image: CIImage?
    private let context = CIContext(options: [.cacheIntermediates: false])
    func prepare(_ url: URL) -> CGSize? {
        image = CIRAWFilter(imageURL: url)?.outputImage
        return image?.extent.integral.size
    }
    func render(x: Int, y: Int) -> CGImage? {
        guard let image, !Task.isCancelled else { return nil }
        let bounds = image.extent.integral
        let rect = CGRect(x: bounds.minX + CGFloat(x * 512), y: bounds.maxY - CGFloat((y+1) * 512), width: 512, height: 512)
        return context.createCGImage(image, from: rect.intersection(bounds))
    }
}

private struct RawTile: View {
    let source: RawTiles
    let x: Int
    let y: Int
    let scale: CGFloat
    @State private var pixels: CGImage?
    @State private var failed = false
    var body: some View {
        Group {
            if let pixels { Image(decorative: pixels, scale: scale) }
            else if failed { Text("Tile unavailable") }
            else { ProgressView() }
        }
        .frame(width: 512 / scale, height: 512 / scale, alignment: .topLeading)
        .task {
            let result = await source.render(x: x, y: y)
            if !Task.isCancelled { pixels = result; failed = result == nil }
        }
        .onDisappear { pixels = nil }
    }
}

struct NativePreview: View {
    let item: MediaLibraryItem
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var scale
    @State private var player = AVPlayer()
    @State private var source = RawTiles()
    @State private var size: CGSize?
    @State private var failure = ""
    var body: some View {
        VStack {
            HStack {
                Text(item.kind == .photo ? "Original RAW · 100%" : "System Player · Use Picture in Picture in the playback controls")
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if !failure.isEmpty { Text(failure).frame(maxHeight: .infinity) }
            else if item.kind == .video { SystemPlayer(player: player) }
            else if let size {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(0..<Int(ceil(size.height / 512)), id: \.self) { y in
                            LazyHStack(spacing: 0) {
                                ForEach(0..<Int(ceil(size.width / 512)), id: \.self) { x in
                                    RawTile(source: source, x: x, y: y, scale: scale)
                                }
                            }.frame(height: 512 / scale)
                        }
                    }
                }
            } else { ProgressView().frame(maxHeight: .infinity) }
        }
        .padding().frame(width: 800, height: 560)
        .task {
            if item.kind == .video {
                let asset = AVURLAsset(url: item.url)
                guard (try? await asset.load(.isPlayable)) == true, !Task.isCancelled else {
                    failure = "Unsupported media. Use the standard AURORA player instead."
                    return
                }
                player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
                player.play()
            } else {
                size = await source.prepare(item.url)
                if size == nil { failure = "This RAW file could not be developed by Core Image." }
            }
        }
        .onDisappear { player.pause(); player.replaceCurrentItem(with: nil) }
    }
}
