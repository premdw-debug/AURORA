import CoreGraphics
import Foundation

/// Bounded sliding-window cache & prefetcher for the full Photo Viewer.
/// Keeps nearby decoded images resident in memory with in-flight decode coalescing
/// so rapid forward/backward navigation stays instant and leak-free.
public actor PhotoPrefetcher {
    private let maxCachedItems: Int
    private let maxDisplayPixelSize: Int
    private var entries: [URL: DecodedImage] = [:]
    private var accessOrder: [URL] = []
    private var inFlight: [URL: Task<DecodedImage, Error>] = [:]
    private var generation: UInt64 = 0
    private var activePrefetch: Task<Void, Never>?

    public init(maxCachedItems: Int = 12, maxDisplayPixelSize: Int = 2880) {
        self.maxCachedItems = max(1, maxCachedItems)
        self.maxDisplayPixelSize = max(256, maxDisplayPixelSize)
    }

    /// Number of currently cached decoded images.
    public var cachedCount: Int {
        entries.count
    }

    /// Returns a cached image without triggering disk I/O.
    public func cachedImage(for url: URL) -> DecodedImage? {
        let key = url.standardizedFileURL
        guard let cached = entries[key] else { return nil }
        markAccessed(key)
        return cached
    }

    /// Returns a cached decoded image if available, coalesces in-flight decodes,
    /// or decodes it via `ImageIO` on a detached task.
    public func image(for url: URL, frameIndex: Int = 0) async throws -> DecodedImage {
        let key = url.standardizedFileURL
        if frameIndex == 0, let cached = entries[key] {
            markAccessed(key)
            return cached
        }

        // Actor calls can interleave at either await. A released decode must never
        // repopulate the cache or remove a newer task for the same URL.
        let requestGeneration = generation
        if frameIndex == 0, let existingTask = inFlight[key] {
            let decoded = try await existingTask.value
            guard requestGeneration == generation else { throw CancellationError() }
            return decoded
        }

        let maxDim = maxDisplayPixelSize
        let task = Task.detached(priority: .userInitiated) {
            try ImageDecoder.decodeImage(from: key, frameIndex: frameIndex, maxPixelSize: maxDim)
        }

        if frameIndex == 0 {
            inFlight[key] = task
        }

        do {
            let decoded = try await task.value
            guard requestGeneration == generation else { throw CancellationError() }
            if frameIndex == 0 {
                inFlight.removeValue(forKey: key)
                store(decoded, for: key)
            }
            return decoded
        } catch {
            if frameIndex == 0 && requestGeneration == generation {
                inFlight.removeValue(forKey: key)
            }
            throw error
        }
    }

    /// Cancels any active background prefetch so foreground navigation gets immediate I/O priority.
    public func cancelPrefetch() {
        activePrefetch?.cancel()
        activePrefetch = nil
    }

    /// Updates the sliding prefetch window around `currentIndex` in closest-neighbor priority order.
    public func prefetchWindow(urls: [URL], around currentIndex: Int) {
        activePrefetch?.cancel()
        guard !urls.isEmpty, currentIndex >= 0, currentIndex < urls.count else { return }

        var neighbors: [URL] = []
        let offsets = [1, -1, 2, -2, 3]
        for offset in offsets {
            let idx = currentIndex + offset
            if idx >= 0 && idx < urls.count {
                neighbors.append(urls[idx])
            }
        }

        let targetKeys = neighbors.map(\.standardizedFileURL)
        activePrefetch = Task(priority: .utility) { [weak self] in
            for url in targetKeys {
                if Task.isCancelled { return }
                _ = try? await self?.image(for: url, frameIndex: 0)
            }
        }
    }

    /// Releases all cached bitmaps and cancels pending prefetch work.
    public func releaseAll() {
        generation &+= 1
        activePrefetch?.cancel()
        activePrefetch = nil
        for task in inFlight.values {
            task.cancel()
        }
        inFlight.removeAll()
        entries.removeAll()
        accessOrder.removeAll()
    }

    private func store(_ decoded: DecodedImage, for key: URL) {
        entries[key] = decoded
        markAccessed(key)

        // A count alone cannot bound residency of high-bit-depth previews.
        let budget = min(UInt64(192 * 1024 * 1024), ProcessInfo.processInfo.physicalMemory / 64)
        var cost = entries.values.reduce(UInt64(0)) { $0 + UInt64($1.cgImage.bytesPerRow * $1.cgImage.height) }
        while accessOrder.count > maxCachedItems || cost > budget {
            let evicted = accessOrder.removeFirst()
            if let removed = entries.removeValue(forKey: evicted) {
                cost -= UInt64(removed.cgImage.bytesPerRow * removed.cgImage.height)
            }
        }
    }

    private func markAccessed(_ key: URL) {
        accessOrder.removeAll { $0 == key }
        accessOrder.append(key)
    }
}
