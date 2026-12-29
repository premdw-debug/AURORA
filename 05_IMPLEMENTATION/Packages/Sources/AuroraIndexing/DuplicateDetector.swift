import CryptoKit
import FileAccessService
import Foundation

/// Group of files verified to have identical full-file SHA-256 content.
public struct DuplicateGroup: Identifiable, Sendable, Equatable {
    public let id: String
    public let sha256Hex: String
    public let fileSizeBytes: Int64
    public let urls: [URL]

    /// Bytes reclaimable if keeping one copy and removing the rest.
    public var reclaimableBytes: Int64 {
        guard urls.count > 1 else { return 0 }
        return fileSizeBytes * Int64(urls.count - 1)
    }

    public init(sha256Hex: String, fileSizeBytes: Int64, urls: [URL]) {
        self.id = sha256Hex
        self.sha256Hex = sha256Hex
        self.fileSizeBytes = fileSizeBytes
        self.urls = urls
    }
}

/// Progress snapshot emitted while scanning for duplicate files.
public struct DuplicateScanProgress: Sendable, Equatable {
    public let stage: String
    public let processedCount: Int
    public let totalCount: Int

    public init(stage: String, processedCount: Int, totalCount: Int) {
        self.stage = stage
        self.processedCount = processedCount
        self.totalCount = totalCount
    }
}

/// Three-stage exact duplicate detector using `CryptoKit.SHA256`:
/// 1. Group by exact file size (skip empty/missing files).
/// 2. Compute partial SHA-256 (first 64 KB + last 64 KB) for size collisions.
/// 3. Stream full SHA-256 only for partial-hash collisions.
public enum DuplicateDetector: Sendable {
    private static let partialChunkBytes = 64 * 1024
    private static let streamBufferBytes = 256 * 1024

    public static func findDuplicates(
        in urls: [URL],
        onProgress: (@Sendable (DuplicateScanProgress) -> Void)? = nil
    ) -> [DuplicateGroup] {
        let fm = FileManager.default

        // Stage 1: Group by file size
        onProgress?(DuplicateScanProgress(stage: "Grouping by size", processedCount: 0, totalCount: urls.count))
        var bySize: [Int64: [URL]] = [:]
        var seenPaths = Set<String>()

        for (index, rawURL) in urls.enumerated() {
            let url = rawURL.standardizedFileURL
            guard seenPaths.insert(url.path).inserted else { continue }
            // Option A: never hash a cloud stub — opening the handle would force a download.
            if CloudHydrationState.state(for: url) == .notDownloaded { continue }
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let type = attrs[.type] as? FileAttributeType,
                  type == .typeRegular,
                  let size = (attrs[.size] as? NSNumber)?.int64Value,
                  size > 0
            else { continue }
            bySize[size, default: []].append(url)

            if index % 50 == 0 || index + 1 == urls.count {
                onProgress?(DuplicateScanProgress(stage: "Grouping by size", processedCount: index + 1, totalCount: urls.count))
            }
        }

        let sizeCandidates = bySize.filter { $0.value.count > 1 }
        let totalSizeCandidates = sizeCandidates.values.reduce(0) { $0 + $1.count }
        guard totalSizeCandidates > 0 else { return [] }

        // Stage 2: Partial hash (head + tail 64 KB)
        var byPartialHash: [String: (size: Int64, urls: [URL])] = [:]
        var partialDone = 0
        for (size, groupURLs) in sizeCandidates {
            for url in groupURLs {
                if Task.isCancelled { return [] }
                if let partialHex = partialSHA256(url: url, fileSize: size) {
                    let key = "\(size):\(partialHex)"
                    if var existing = byPartialHash[key] {
                        existing.urls.append(url)
                        byPartialHash[key] = existing
                    } else {
                        byPartialHash[key] = (size: size, urls: [url])
                    }
                }
                partialDone += 1
                onProgress?(DuplicateScanProgress(stage: "Checking fingerprints", processedCount: partialDone, totalCount: totalSizeCandidates))
            }
        }

        let partialCandidates = byPartialHash.values.filter { $0.urls.count > 1 }
        let totalFullCandidates = partialCandidates.reduce(0) { $0 + $1.urls.count }
        guard totalFullCandidates > 0 else { return [] }

        // Stage 3: Full streaming SHA-256
        var byFullHash: [String: (size: Int64, urls: [URL])] = [:]
        var fullDone = 0
        for candidate in partialCandidates {
            for url in candidate.urls {
                if Task.isCancelled { return [] }
                if let fullHex = fullSHA256(url: url) {
                    if var existing = byFullHash[fullHex] {
                        existing.urls.append(url)
                        byFullHash[fullHex] = existing
                    } else {
                        byFullHash[fullHex] = (size: candidate.size, urls: [url])
                    }
                }
                fullDone += 1
                onProgress?(DuplicateScanProgress(stage: "Verifying SHA-256", processedCount: fullDone, totalCount: totalFullCandidates))
            }
        }

        return byFullHash
            .filter { $0.value.urls.count > 1 }
            .map { hex, entry in
                DuplicateGroup(
                    sha256Hex: hex,
                    fileSizeBytes: entry.size,
                    urls: entry.urls.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                )
            }
            .sorted { $0.reclaimableBytes > $1.reclaimableBytes }
    }

    private static func partialSHA256(url: URL, fileSize: Int64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var hasher = SHA256()
        let headData = (try? handle.read(upToCount: partialChunkBytes)) ?? Data()
        hasher.update(data: headData)

        if fileSize > Int64(partialChunkBytes) {
            let tailOffset = UInt64(max(0, fileSize - Int64(partialChunkBytes)))
            do {
                try handle.seek(toOffset: tailOffset)
                let tailData = (try handle.read(upToCount: partialChunkBytes)) ?? Data()
                hasher.update(data: tailData)
            } catch {
                return nil
            }
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func fullSHA256(url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            do {
                guard let chunk = try handle.read(upToCount: streamBufferBytes), !chunk.isEmpty else {
                    break
                }
                hasher.update(data: chunk)
            } catch {
                return nil
            }
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
