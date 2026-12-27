import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Immutable box allowing `CGImage` storage inside `NSCache`.
private final class CGImageCacheEntry: NSObject, @unchecked Sendable {
    let image: CGImage
    let byteCost: Int

    init(image: CGImage) {
        self.image = image
        self.byteCost = max(1, image.bytesPerRow * image.height)
    }
}

/// Lock-free-to-call memory cache that views may read synchronously while rendering.
/// `@unchecked Sendable` is sound: both members are `NSCache`, which is documented as thread-safe.
private final class ThumbnailMemoryCache: @unchecked Sendable {
    private let images = NSCache<NSString, CGImageCacheEntry>()
    /// "path|size" to the newest full cache key, so lookups need no file-system stat.
    private let latestKeys = NSCache<NSString, NSString>()

    init(countLimit: Int, totalCostLimit: Int) {
        images.countLimit = countLimit
        images.totalCostLimit = totalCostLimit
        latestKeys.countLimit = countLimit * 2
    }

    func image(forKey key: String) -> CGImage? {
        images.object(forKey: key as NSString)?.image
    }

    func latestImage(path: String, maxPixelSize: Int) -> CGImage? {
        guard let key = latestKeys.object(forKey: "\(path)|\(maxPixelSize)" as NSString) else { return nil }
        return images.object(forKey: key)?.image
    }

    func remember(key: String, path: String, maxPixelSize: Int) {
        latestKeys.setObject(key as NSString, forKey: "\(path)|\(maxPixelSize)" as NSString)
    }

    func insert(_ image: CGImage, forKey key: String) {
        let entry = CGImageCacheEntry(image: image)
        images.setObject(entry, forKey: key as NSString, cost: entry.byteCost)
    }

    func removeAll() {
        images.removeAllObjects()
        latestKeys.removeAllObjects()
    }
}

/// Caps simultaneous decodes so a screenful of tiles cannot occupy every cooperative thread.
public actor DecodeGate {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(limit: Int) {
        available = max(1, limit)
    }

    public func acquire() async {
        if available > 0 {
            available -= 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    public func release() {
        if waiters.isEmpty {
            available += 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Bounded-memory and disk-backed, actor-isolated thumbnail service with in-flight decode deduplication.
public actor ThumbnailService {
    private let memory: ThumbnailMemoryCache
    private let diskCacheDirectory: URL?
    private let maxDiskEntries: Int
    private struct InFlightDecode {
        let id: Int
        let task: Task<CGImage, Error>
        var waiters: Int
    }

    private var inFlight: [String: InFlightDecode] = [:]
    private var cacheGeneration: UInt64 = 0
    private var nextDecodeID = 0
    private let gate = DecodeGate(limit: min(max(ProcessInfo.processInfo.activeProcessorCount - 2, 2), 6))
    private var prefetchTask: Task<Void, Never>?
    private var cachedKeys: Set<String> = []
    private var diskWriteCount: Int = 0

    public private(set) var hitCount: Int = 0
    public private(set) var missCount: Int = 0

    public init(
        countLimit: Int = 400,
        totalCostLimitBytes: Int = 128 * 1024 * 1024,
        diskCacheDirectory: URL? = ThumbnailService.defaultDiskCacheDirectory(),
        maxDiskEntries: Int = 2000
    ) {
        self.memory = ThumbnailMemoryCache(countLimit: countLimit, totalCostLimit: totalCostLimitBytes)
        self.diskCacheDirectory = diskCacheDirectory
        self.maxDiskEntries = maxDiskEntries
    }

    public var trackedKeyCount: Int {
        cachedKeys.count
    }

    /// The last thumbnail produced for `url`, without suspending or touching the disk.
    /// It may predate an edit to the file, so callers still await `thumbnail(for:)` to revalidate.
    public nonisolated func cachedThumbnail(for url: URL, maxPixelSize: Int = 320) -> CGImage? {
        memory.latestImage(path: url.path, maxPixelSize: maxPixelSize)
    }

    /// Returns a cached or newly decoded thumbnail for `url` bounded to `maxPixelSize`.
    /// Cancelling every caller that awaits a decode cancels the decode itself.
    public func thumbnail(for url: URL, maxPixelSize: Int = 320) async throws -> CGImage {
        try Task.checkCancellation()
        let key = makeCacheKey(for: url, maxPixelSize: maxPixelSize)

        if let hit = memory.image(forKey: key) {
            hitCount += 1
            memory.remember(key: key, path: url.path, maxPixelSize: maxPixelSize)
            return hit
        }

        let generation = cacheGeneration
        missCount += 1
        let decodeID: Int
        let task: Task<CGImage, Error>
        if var existing = inFlight[key] {
            existing.waiters += 1
            inFlight[key] = existing
            decodeID = existing.id
            task = existing.task
        } else {
            nextDecodeID &+= 1
            decodeID = nextDecodeID
            task = makeDecodeTask(for: url.standardizedFileURL, key: key, maxPixelSize: maxPixelSize)
            inFlight[key] = InFlightDecode(id: decodeID, task: task, waiters: 1)
        }

        do {
            let image = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                Task { await self.abandonDecode(key: key, id: decodeID) }
            }
            guard generation == cacheGeneration else { throw CancellationError() }
            finishDecode(key: key, id: decodeID)
            memory.insert(image, forKey: key)
            memory.remember(key: key, path: url.path, maxPixelSize: maxPixelSize)
            cachedKeys.insert(key)
            return image
        } catch {
            finishDecode(key: key, id: decodeID)
            throw error
        }
    }

    private func makeDecodeTask(for targetURL: URL, key: String, maxPixelSize: Int) -> Task<CGImage, Error> {
        let diskURL = diskCacheURL(for: key)
        let shouldPrune = diskURL != nil && (diskWriteCount % 100 == 99)
        let maxEntries = maxDiskEntries
        let cacheDir = diskCacheDirectory
        let gate = gate
        if diskURL != nil {
            diskWriteCount += 1
        }

        return Task.detached(priority: .utility) { () -> CGImage in
            await gate.acquire()
            let result = Result<CGImage, Error> {
                // Tiles that left the screen while queued do no work.
                try Task.checkCancellation()
                if let diskURL, let cached = Self.loadFromDisk(at: diskURL) {
                    return cached
                }
                let decoded = try ImageDecoder.decodeImage(from: targetURL, frameIndex: 0, maxPixelSize: maxPixelSize).cgImage
                try Task.checkCancellation()
                if let diskURL {
                    Self.saveToDisk(decoded, at: diskURL)
                    if shouldPrune, let cacheDir {
                        Self.pruneDiskCache(in: cacheDir, keep: maxEntries)
                    }
                }
                return decoded
            }
            await gate.release()
            return try result.get()
        }
    }

    private func abandonDecode(key: String, id: Int) {
        guard var entry = inFlight[key], entry.id == id else { return }
        entry.waiters -= 1
        if entry.waiters > 0 {
            inFlight[key] = entry
        } else {
            entry.task.cancel()
            inFlight.removeValue(forKey: key)
        }
    }

    private func finishDecode(key: String, id: Int) {
        if inFlight[key]?.id == id {
            inFlight.removeValue(forKey: key)
        }
    }

    /// Pre-warms thumbnails for upcoming items on a low-priority background task.
    public func prefetch(urls: [URL], maxPixelSize: Int = 320) {
        prefetchTask?.cancel()
        prefetchTask = Task(priority: .background) { [weak self] in
            for url in urls {
                if Task.isCancelled { return }
                _ = try? await self?.thumbnail(for: url, maxPixelSize: maxPixelSize)
            }
        }
    }

    public func cancelPrefetch() {
        prefetchTask?.cancel()
        prefetchTask = nil
    }

    public func clearCache() {
        cacheGeneration &+= 1
        cancelPrefetch()
        for entry in inFlight.values {
            entry.task.cancel()
        }
        inFlight.removeAll()
        memory.removeAll()
        cachedKeys.removeAll()
        if let dir = diskCacheDirectory {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func makeCacheKey(for url: URL, maxPixelSize: Int) -> String {
        let standardized = url.standardizedFileURL
        let values = try? standardized.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let modDate = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let fileSize = values?.fileSize ?? 0
        return "\(standardized.path)|\(maxPixelSize)|\(fileSize)|\(modDate.bitPattern)"
    }

    private func diskCacheURL(for key: String) -> URL? {
        guard let dir = diskCacheDirectory else { return nil }
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("\(hex).jpg")
    }

    public static func defaultDiskCacheDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("AURORA/Thumbnails", isDirectory: true)
    }

    private static func loadFromDisk(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // Without this the JPEG is decoded lazily, on the main thread, when first drawn.
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return CGImageSourceCreateImageAtIndex(source, 0, options)
    }

    private static func saveToDisk(_ image: CGImage, at destinationURL: URL) {
        let fm = FileManager.default
        let dir = destinationURL.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(UUID().uuidString + ".tmp")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            guard let dest = CGImageDestinationCreateWithURL(
                tempURL as CFURL,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else { return }
            let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.82]
            CGImageDestinationAddImage(dest, image, options as CFDictionary)
            guard CGImageDestinationFinalize(dest) else {
                try? fm.removeItem(at: tempURL)
                return
            }
            try Task.checkCancellation()
            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: destinationURL)
            }
        } catch {
            try? fm.removeItem(at: tempURL)
        }
    }

    private static func pruneDiskCache(in directory: URL, keep: Int) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        guard files.count > keep else { return }
        let sorted = files.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate > rDate
        }
        for old in sorted.dropFirst(keep) {
            try? fm.removeItem(at: old)
        }
    }
}
