import AuroraCore
import AuroraDatabase
import FileAccessService
import Foundation
import ImageIO
import MediaImageEngine
import MediaVideoEngine
import UniformTypeIdentifiers

/// Summary returned when a folder indexing scan finishes.
public struct IndexScanSummary: Sendable, Equatable {
    public let folderID: Int64
    public let scanID: Int64
    public let status: IndexRunStatus
    public let scannedCount: Int
    public let addedCount: Int
    public let updatedCount: Int
    public let renamedCount: Int
    public let missingMarkedCount: Int
    public let scanErrors: Int
    public let durationSeconds: Double

    public init(
        folderID: Int64,
        scanID: Int64,
        status: IndexRunStatus,
        scannedCount: Int,
        addedCount: Int,
        updatedCount: Int,
        renamedCount: Int,
        missingMarkedCount: Int,
        scanErrors: Int,
        durationSeconds: Double
    ) {
        self.folderID = folderID
        self.scanID = scanID
        self.status = status
        self.scannedCount = scannedCount
        self.addedCount = addedCount
        self.updatedCount = updatedCount
        self.renamedCount = renamedCount
        self.missingMarkedCount = missingMarkedCount
        self.scanErrors = scanErrors
        self.durationSeconds = durationSeconds
    }
}

/// Live progress snapshot emitted during indexing.
public struct IndexingProgress: Sendable, Equatable {
    public let folderID: Int64
    public let folderName: String
    public let scannedCount: Int
    public let addedCount: Int
    public let updatedCount: Int
    public let renamedCount: Int

    public init(
        folderID: Int64,
        folderName: String,
        scannedCount: Int,
        addedCount: Int,
        updatedCount: Int,
        renamedCount: Int
    ) {
        self.folderID = folderID
        self.folderName = folderName
        self.scannedCount = scannedCount
        self.addedCount = addedCount
        self.updatedCount = updatedCount
        self.renamedCount = renamedCount
    }
}

/// Coordinates background folder scanning, rename reconciliation via `fileResourceIdentifier`,
/// chunked SQLite batch transactions, safe `last_seen_scan_id` missing-file sweeps, and `FSEvents`.
public actor IndexingService {
    private let database: AuroraDatabase
    private let batchSize: Int
    private var watchers: [Int64: FSEventsWatcher] = [:]
    private var activeFolderIDs: Set<Int64> = []

    public init(database: AuroraDatabase, batchSize: Int = 200) {
        self.database = database
        self.batchSize = max(1, batchSize)
    }

    /// Returns whether a scan is currently running for the given folder ID.
    public func isScanning(folderID: Int64) -> Bool {
        activeFolderIDs.contains(folderID)
    }

    /// Starts (or replaces) a coalesced `FSEvents` watcher for an authorized folder root.
    public func watchFolder(
        id folderID: Int64,
        rootURL: URL,
        debounceInterval: TimeInterval = 0.6,
        onChange: @escaping @Sendable (Int64, [String]) -> Void
    ) {
        watchers[folderID]?.stop()
        let watcher = FSEventsWatcher(
            paths: [rootURL.standardizedFileURL.path],
            debounceInterval: debounceInterval
        ) { changedPaths in
            onChange(folderID, changedPaths)
        }
        watcher.start()
        watchers[folderID] = watcher
    }

    /// Stops watching a specific folder root.
    public func stopWatching(folderID: Int64) {
        watchers[folderID]?.stop()
        watchers.removeValue(forKey: folderID)
    }

    /// Stops all active `FSEvents` watchers.
    public func stopAllWatchers() {
        for watcher in watchers.values {
            watcher.stop()
        }
        watchers.removeAll()
    }

    /// Performs a full or incremental scan of `rootURL` for `folder`.
    /// - Guarantees zero false missing rows if cancelled, interrupted, offline, unreadable, or if any scan error occurs.
    /// - Reconciles renamed/moved files in place when `FileResourceIDCodec.areEqual` matches, preserving user metadata.
    @discardableResult
    public func indexFolder(
        _ folder: IndexedFolderRecord,
        rootURL: URL,
        simulatedErrorCount: Int = 0,
        cancelAfterCount: Int? = nil,
        onProgress: (@Sendable (IndexingProgress) -> Void)? = nil
    ) async throws -> IndexScanSummary {
        guard let folderID = folder.id else {
            throw AuroraError.invalidInput(reason: "Indexed folder is missing its database ID.")
        }

        let startTime = Date()
        let standardizedRoot = rootURL.standardizedFileURL
        let fm = FileManager.default
        let scanID = try database.startIndexRun(folderID: folderID)
        activeFolderIDs.insert(folderID)
        defer { activeFolderIDs.remove(folderID) }

        var isDirectory: ObjCBool = false
        let exists = fm.fileExists(atPath: standardizedRoot.path, isDirectory: &isDirectory)
        let readable = exists && isDirectory.boolValue && fm.isReadableFile(atPath: standardizedRoot.path)

        guard exists, isDirectory.boolValue, readable else {
            let reason = exists ? "Folder is not readable: \(standardizedRoot.path)" : "Folder is offline or missing: \(standardizedRoot.path)"
            try database.finishIndexRun(
                id: scanID,
                status: .failed,
                scanErrors: 1,
                rootReadable: readable,
                rootVolumeOnline: exists,
                lastError: reason
            )
            return IndexScanSummary(
                folderID: folderID,
                scanID: scanID,
                status: .failed,
                scannedCount: 0,
                addedCount: 0,
                updatedCount: 0,
                renamedCount: 0,
                missingMarkedCount: 0,
                scanErrors: 1,
                durationSeconds: Date().timeIntervalSince(startTime)
            )
        }

        let rootIdentity = try? FileResourceIDCodec.encode(for: standardizedRoot)
        var scannedCount = 0
        var addedCount = 0
        var updatedCount = 0
        var renamedCount = 0
        var scanErrors = simulatedErrorCount
        var lastError: String?
        var wasCancelled = false

        let resourceKeys: [URLResourceKey] = [
            .isRegularFileKey,
            .isDirectoryKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .creationDateKey,
            .contentTypeKey,
            .fileResourceIdentifierKey,
        ]

        var batch: [(item: MediaItemRecord, cameraModel: String, lensModel: String)] = []
        batch.reserveCapacity(batchSize)

        // Cache existing rows for this folder so unchanged files skip expensive reads and upserts.
        let existingRecords = try database.fetchMediaItems(folderID: folderID, includeMissing: true)
        var existingByRelativePath: [String: MediaItemRecord] = [:]
        existingByRelativePath.reserveCapacity(existingRecords.count)
        for rec in existingRecords {
            existingByRelativePath[rec.relativePath] = rec
        }
        var unchangedIDs: [Int64] = []
        unchangedIDs.reserveCapacity(existingRecords.count)

        let enumerator = fm.enumerator(
            at: standardizedRoot,
            includingPropertiesForKeys: resourceKeys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) { _, error in
            scanErrors += 1
            lastError = error.localizedDescription
            return true
        }

        while let fileURL = enumerator?.nextObject() as? URL {
            if Task.isCancelled || (cancelAfterCount != nil && scannedCount >= cancelAfterCount!) {
                wasCancelled = true
                break
            }

            let standardized = fileURL.standardizedFileURL
            guard let values = try? standardized.resourceValues(forKeys: Set(resourceKeys)) else {
                scanErrors += 1
                lastError = "Unable to read attributes for \(standardized.lastPathComponent)"
                continue
            }

            guard values.isRegularFile == true else { continue }

            let mediaType: String
            if ImageFormatRegistry.isSupportedImageURL(standardized) {
                mediaType = "photo"
            } else if VideoFormatRegistry.isSupportedVideoURL(standardized) {
                mediaType = "video"
            } else {
                continue
            }

            scannedCount += 1

            let identity = VolumePathResolver.resolve(url: standardized)
            let fileSize = Int64(values.fileSize ?? 0)
            let modifiedAt = values.contentModificationDate

            // Fast path: unchanged file (same size and modification date within 0.5s).
            if let existing = existingByRelativePath[identity.relativePath],
               let existingID = existing.id,
               existing.missingAt == nil,
               existing.fileSize == fileSize,
               let oldMod = existing.modifiedAt,
               let newMod = modifiedAt,
               abs(oldMod.timeIntervalSince(newMod)) < 0.5
            {
                unchangedIDs.append(existingID)
                if unchangedIDs.count >= batchSize {
                    try database.markMediaItemsSeen(ids: unchangedIDs, scanID: scanID)
                    unchangedIDs.removeAll(keepingCapacity: true)
                    onProgress?(IndexingProgress(
                        folderID: folderID,
                        folderName: folder.displayName,
                        scannedCount: scannedCount,
                        addedCount: addedCount,
                        updatedCount: updatedCount,
                        renamedCount: renamedCount
                    ))
                }
                continue
            }

            let encodedResourceID = try? FileResourceIDCodec.encode(for: standardized)
            let fileName = standardized.lastPathComponent
            let ext = standardized.pathExtension.lowercased()
            let utiString = values.contentType?.identifier
            let posixInode = Self.readPOSIXInode(path: standardized.path)

            var width: Int?
            var height: Int?
            if mediaType == "photo" {
                let dims = Self.readImageDimensionsHeaderOnly(url: standardized)
                width = dims.width
                height = dims.height
            }

            // Attempt rename reconciliation BEFORE creating a new row for this path.
            if let encoded = encodedResourceID {
                let candidates = (try? database.findRenameCandidates(
                    volumeUUID: identity.volumeUUID,
                    fileResourceIDHash: encoded.sha256Hex
                )) ?? []

                if let matched = candidates.first(where: {
                    $0.relativePath != identity.relativePath
                        && FileResourceIDCodec.areEqual(lhsBlob: $0.fileResourceIDBlob, rhsBlob: encoded.blob)
                }) {
                    // Only reconcile if no other row already occupies the target relative path.
                    try database.reconcileRenamedMediaItem(
                        id: matched.id,
                        folderID: folderID,
                        newRelativePath: identity.relativePath,
                        newCanonicalPath: identity.canonicalPath,
                        newFileName: fileName,
                        newExtension: ext,
                        uti: utiString,
                        modifiedAt: modifiedAt,
                        fileSize: fileSize,
                        width: width,
                        height: height,
                        scanID: scanID
                    )
                    renamedCount += 1
                    updatedCount += 1
                    continue
                }
            }

            let record = MediaItemRecord(
                folderID: folderID,
                volumeUUID: identity.volumeUUID,
                relativePath: identity.relativePath,
                canonicalPath: identity.canonicalPath,
                fileResourceIDBlob: encodedResourceID?.blob,
                fileResourceIDHash: encodedResourceID?.sha256Hex,
                posixInode: posixInode,
                fileName: fileName,
                fileExtension: ext,
                uti: utiString,
                mediaType: mediaType,
                fileSize: fileSize,
                capturedAt: values.creationDate,
                modifiedAt: modifiedAt,
                addedAt: Date(),
                lastSeenScanID: scanID,
                missingAt: nil,
                width: width,
                height: height,
                durationSec: nil
            )

            batch.append((item: record, cameraModel: "", lensModel: ""))

            if batch.count >= batchSize {
                let counts = try database.batchUpsertMediaItems(batch)
                addedCount += counts.added
                updatedCount += counts.updated
                batch.removeAll(keepingCapacity: true)
                try? database.updateIndexRunCounts(
                    id: scanID,
                    scannedCount: scannedCount,
                    addedCount: addedCount,
                    updatedCount: updatedCount
                )
                onProgress?(IndexingProgress(
                    folderID: folderID,
                    folderName: folder.displayName,
                    scannedCount: scannedCount,
                    addedCount: addedCount,
                    updatedCount: updatedCount,
                    renamedCount: renamedCount
                ))
            }
        }

        if !unchangedIDs.isEmpty {
            try database.markMediaItemsSeen(ids: unchangedIDs, scanID: scanID)
            unchangedIDs.removeAll()
        }

        if !batch.isEmpty {
            let counts = try database.batchUpsertMediaItems(batch)
            addedCount += counts.added
            updatedCount += counts.updated
            batch.removeAll()
        }

        try? database.updateIndexRunCounts(
            id: scanID,
            scannedCount: scannedCount,
            addedCount: addedCount,
            updatedCount: updatedCount
        )

        // A drive can disappear or a different folder can take its place during enumeration.
        // Resolve a fresh URL so cached resource values cannot mask the change.
        let finalRoot = URL(fileURLWithPath: standardizedRoot.path, isDirectory: true)
        let finalIdentity = try? FileResourceIDCodec.encode(for: finalRoot)
        let sameRoot: Bool
        if let rootIdentity, let finalIdentity {
            sameRoot = FileResourceIDCodec.areEqual(lhsBlob: rootIdentity.blob, rhsBlob: finalIdentity.blob)
        } else {
            sameRoot = false
        }
        let online = fm.fileExists(atPath: finalRoot.path, isDirectory: &isDirectory) && isDirectory.boolValue
        let stillReadable = online && fm.isReadableFile(atPath: finalRoot.path)
        if enumerator == nil || !stillReadable || !sameRoot {
            scanErrors += 1
            lastError = "Folder unavailable or identity could not be confirmed. Missing-file reconciliation skipped."
        }
        wasCancelled = wasCancelled || Task.isCancelled
        let finalStatus: IndexRunStatus = wasCancelled ? .cancelled : (stillReadable && enumerator != nil ? .completed : .failed)
        try database.finishIndexRun(
            id: scanID,
            status: finalStatus,
            scanErrors: scanErrors,
            rootReadable: stillReadable,
            rootVolumeOnline: online,
            lastError: lastError
        )

        var missingMarked = 0
        if finalStatus == .completed && scanErrors == 0 && !Task.isCancelled {
            missingMarked = try database.reconcileMissingFiles(folderID: folderID, scanID: scanID)
        }

        onProgress?(IndexingProgress(
            folderID: folderID,
            folderName: folder.displayName,
            scannedCount: scannedCount,
            addedCount: addedCount,
            updatedCount: updatedCount,
            renamedCount: renamedCount
        ))

        return IndexScanSummary(
            folderID: folderID,
            scanID: scanID,
            status: finalStatus,
            scannedCount: scannedCount,
            addedCount: addedCount,
            updatedCount: updatedCount,
            renamedCount: renamedCount,
            missingMarkedCount: missingMarked,
            scanErrors: scanErrors,
            durationSeconds: Date().timeIntervalSince(startTime)
        )
    }

    private nonisolated static func readPOSIXInode(path: String) -> Int64? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return Int64(st.st_ino)
    }

    private nonisolated static func readImageDimensionsHeaderOnly(url: URL) -> (width: Int?, height: Int?) {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else {
            return (nil, nil)
        }
        let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        return (width, height)
    }
}
