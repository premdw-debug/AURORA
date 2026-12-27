import AuroraCore
import AuroraDatabase
@testable import AuroraIndexing
import CoreGraphics
import FileAccessService
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("AuroraIndexing Phase 4 Tests")
struct AuroraIndexingTests {

    // MARK: - Helpers

    private func makeTempDirectory(prefix: String = "aurora-idx") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeSamplePNG(at url: URL, width: Int = 16, height: Int = 12) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw AuroraError.operationFailed(reason: "Could not create CGContext")
        }
        ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage() else {
            throw AuroraError.operationFailed(reason: "Could not create CGImage")
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw AuroraError.operationFailed(reason: "Could not create CGImageDestination")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw AuroraError.operationFailed(reason: "Could not finalize PNG")
        }
    }

    private func writeDummyVideo(at url: URL, bytes: Int = 1024) throws {
        try Data(repeating: 0x00, count: bytes).write(to: url)
    }

    private func registerFolder(_ url: URL, in db: AuroraDatabase) throws -> IndexedFolderRecord {
        let id = VolumePathResolver.resolve(url: url)
        return try db.addIndexedFolder(IndexedFolderRecord(
            volumeUUID: id.volumeUUID,
            isSyntheticVolumeID: id.isSyntheticVolumeID,
            relativeRootPath: id.relativePath,
            canonicalPath: id.canonicalPath,
            isOnline: true
        ))
    }

    // MARK: - Tests

    @Test("Full scan indexes photos with dimensions and videos")
    func fullScanIndexesPhotosAndVideos() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        try writeSamplePNG(at: dir.appendingPathComponent("alpha.png"), width: 32, height: 24)
        try writeSamplePNG(at: dir.appendingPathComponent("beta.png"), width: 10, height: 10)
        try writeDummyVideo(at: dir.appendingPathComponent("clip.mp4"), bytes: 2048)
        try Data("ignored".utf8).write(to: dir.appendingPathComponent("notes.txt"))

        let db = try AuroraDatabase.inMemory()
        let folder = try registerFolder(dir, in: db)
        let service = IndexingService(database: db)

        let summary = try await service.indexFolder(folder, rootURL: dir)
        #expect(summary.status == .completed)
        #expect(summary.scannedCount == 3)
        #expect(summary.addedCount == 3)
        #expect(summary.renamedCount == 0)
        #expect(summary.missingMarkedCount == 0)
        #expect(summary.scanErrors == 0)

        let items = try db.fetchMediaItems(folderID: folder.id, sortBy: .nameAsc)
        #expect(items.count == 3)

        let alpha = try #require(items.first(where: { $0.fileName == "alpha.png" }))
        #expect(alpha.mediaType == "photo")
        #expect(alpha.width == 32)
        #expect(alpha.height == 24)

        let clip = try #require(items.first(where: { $0.fileName == "clip.mp4" }))
        #expect(clip.mediaType == "video")
        #expect(clip.fileSize == 2048)

        let counts = try db.countMediaItems(folderID: folder.id)
        #expect(counts.photos == 2)
        #expect(counts.videos == 1)
        #expect(counts.missing == 0)
    }

    @Test("Rename reconciliation preserves tags, collections, favorites, ratings, recipes, and playback state")
    func renameReconciliationPreservesUserMetadata() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let originalURL = dir.appendingPathComponent("old_name.png")
        try writeSamplePNG(at: originalURL, width: 20, height: 15)

        let db = try AuroraDatabase.inMemory()
        let folder = try registerFolder(dir, in: db)
        let service = IndexingService(database: db)

        _ = try await service.indexFolder(folder, rootURL: dir)
        let initialItems = try db.fetchMediaItems(folderID: folder.id)
        #expect(initialItems.count == 1)
        let original = try #require(initialItems.first)
        let mediaID = try #require(original.id)

        // Attach user metadata
        try db.setFavorite(mediaID: mediaID, isFavorite: true)
        try db.setRating(mediaID: mediaID, rating: 5)
        let collectionID = try db.createCollection(name: "Favorites Trip")
        try db.addMedia(mediaID, toCollection: collectionID)
        try db.addTag("mountain", toMedia: mediaID)
        try db.upsertEditRecipe(mediaID: mediaID, recipeJSON: "{\"exposure\":0.5}")
        try db.upsertPlaybackState(mediaID: mediaID, positionSec: 42.5)

        // Rename file on disk
        let renamedURL = dir.appendingPathComponent("new_name.png")
        try FileManager.default.moveItem(at: originalURL, to: renamedURL)

        let summary2 = try await service.indexFolder(folder, rootURL: dir)
        #expect(summary2.status == .completed)
        #expect(summary2.renamedCount == 1)
        #expect(summary2.addedCount == 0)
        #expect(summary2.missingMarkedCount == 0)

        let afterItems = try db.fetchMediaItems(folderID: folder.id)
        #expect(afterItems.count == 1)
        let reconciled = try #require(afterItems.first)
        #expect(reconciled.id == mediaID)
        #expect(reconciled.fileName == "new_name.png")
        #expect(reconciled.isFavorite == true)
        #expect(reconciled.rating == 5)
        #expect(try db.countCollectionLinks(mediaID: mediaID) == 1)
        #expect(try db.countTagLinks(mediaID: mediaID) == 1)
        #expect(try db.fetchEditRecipe(mediaID: mediaID) == "{\"exposure\":0.5}")
        #expect(try db.fetchPlaybackPosition(mediaID: mediaID) == 42.5)

        // Verify FTS5 reflects the new filename AND retains the tag
        let byNewName = try db.searchMediaIDsSafe(query: "new_name")
        #expect(byNewName == [mediaID])
        let byTag = try db.searchMediaIDsSafe(query: "mount")
        #expect(byTag == [mediaID])
    }

    @Test("Cancelled/interrupted scan leaves zero false missing rows")
    func cancelledScanLeavesZeroFalseMissingRows() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        for i in 1...5 {
            try writeSamplePNG(at: dir.appendingPathComponent("img_\(i).png"))
        }

        let db = try AuroraDatabase.inMemory()
        let folder = try registerFolder(dir, in: db)
        let service = IndexingService(database: db)

        let first = try await service.indexFolder(folder, rootURL: dir)
        #expect(first.addedCount == 5)

        // Cancel halfway through scan
        let cancelled = try await service.indexFolder(folder, rootURL: dir, cancelAfterCount: 2)
        #expect(cancelled.status == .cancelled)
        #expect(cancelled.missingMarkedCount == 0)

        let counts = try db.countMediaItems(folderID: folder.id)
        #expect(counts.photos == 5)
        #expect(counts.missing == 0)
    }

    @Test("Disconnecting the library root preserves catalog entries")
    func disconnectedRootKeepsMedia() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.appendingPathComponent("Media", isDirectory: true)
        let offline = dir.appendingPathComponent("Offline", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try writeSamplePNG(at: root.appendingPathComponent("a.png"))
        let db = try AuroraDatabase.inMemory()
        let folder = try registerFolder(root, in: db)
        let service = IndexingService(database: db)
        _ = try await service.indexFolder(folder, rootURL: root)
        try FileManager.default.moveItem(at: root, to: offline)
        let scan = try await service.indexFolder(folder, rootURL: root)
        #expect(scan.status == .failed)
        #expect(try db.countMediaItems(folderID: folder.id).missing == 0)
        #expect(try db.fetchMediaItems(folderID: folder.id, includeMissing: false).count == 1)
    }

    @Test("Scan error guardrail prevents false missing rows")
    func scanErrorGuardrailPreventsFalseMissingRows() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("a.png")
        let fileB = dir.appendingPathComponent("b.png")
        try writeSamplePNG(at: fileA)
        try writeSamplePNG(at: fileB)

        let db = try AuroraDatabase.inMemory()
        let folder = try registerFolder(dir, in: db)
        let service = IndexingService(database: db)

        _ = try await service.indexFolder(folder, rootURL: dir)
        try FileManager.default.removeItem(at: fileB)

        // Even though b.png is gone, simulated scanErrors > 0 must block marking missing.
        let withError = try await service.indexFolder(folder, rootURL: dir, simulatedErrorCount: 1)
        #expect(withError.missingMarkedCount == 0)
        #expect(try db.countMediaItems(folderID: folder.id).missing == 0)

        // Now a clean completed scan marks b.png as missing.
        let clean = try await service.indexFolder(folder, rootURL: dir)
        #expect(clean.missingMarkedCount == 1)
        #expect(try db.countMediaItems(folderID: folder.id).missing == 1)
        #expect(try db.fetchMediaItems(folderID: folder.id, includeMissing: false).count == 1)
        #expect(try db.fetchMediaItems(folderID: folder.id, includeMissing: true).count == 2)
    }

    @Test("FTS5 safe search handles punctuation and prefix queries")
    func fts5SafeSearch() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        try writeSamplePNG(at: dir.appendingPathComponent("roorkee-campus (2026).png"))
        try writeDummyVideo(at: dir.appendingPathComponent("sunset_timelapse.mp4"))

        let db = try AuroraDatabase.inMemory()
        let folder = try registerFolder(dir, in: db)
        let service = IndexingService(database: db)

        _ = try await service.indexFolder(folder, rootURL: dir)

        let matched = try db.searchMediaIDsSafe(query: "roorkee-cam (20")
        #expect(matched.count == 1)
        let items = try db.fetchMediaItems(ids: matched)
        #expect(items.first?.fileName == "roorkee-campus (2026).png")

        let emptyPunct = try db.searchMediaIDsSafe(query: "---***()")
        #expect(emptyPunct.isEmpty)
    }

    @Test("Batch upsert handles 500 items quickly in chunked transactions")
    func batchUpsertPerformance() throws {
        let db = try AuroraDatabase.inMemory()
        let folder = try db.addIndexedFolder(IndexedFolderRecord(
            volumeUUID: "VOL-PERF",
            relativeRootPath: "Media",
            canonicalPath: "/Volumes/Test/Media"
        ))
        let folderID = try #require(folder.id)

        let batch: [(item: MediaItemRecord, cameraModel: String, lensModel: String)] = (0..<500).map { i in
            let name = String(format: "photo_%04d.heic", i)
            let record = MediaItemRecord(
                folderID: folderID,
                volumeUUID: "VOL-PERF",
                relativePath: "Media/\(name)",
                canonicalPath: "/Volumes/Test/Media/\(name)",
                fileName: name,
                fileExtension: "heic",
                mediaType: "photo",
                fileSize: Int64(1_000_000 + i)
            )
            return (item: record, cameraModel: "iPhone", lensModel: "")
        }

        let result = try db.batchUpsertMediaItems(batch)
        #expect(result.added == 500)
        #expect(result.updated == 0)

        let counts = try db.countMediaItems(folderID: folderID)
        #expect(counts.photos == 500)

        let largest = try db.fetchMediaItems(folderID: folderID, sortBy: .sizeDesc)
        #expect(largest.first?.fileName == "photo_0499.heic")

        try db.checkSearchIndexIntegrity()
    }
}
