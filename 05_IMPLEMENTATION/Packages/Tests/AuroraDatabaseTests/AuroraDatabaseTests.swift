import AuroraCore
import Foundation
import Testing
@testable import AuroraDatabase

@Test func inMemoryDatabaseOpensWithForeignKeysEnabled() throws {
    let db = try AuroraDatabase.inMemory()
    #expect(try db.foreignKeysEnabled() == true)
}

@Test func sqliteVersionIsNonEmpty() throws {
    let db = try AuroraDatabase.inMemory()
    let version = try db.sqliteVersion()
    #expect(!version.isEmpty)
}

@Test func auroraDatabaseIsSendableAcrossTasks() async throws {
    let db = try AuroraDatabase.inMemory()
    let enabled = try await Task.detached {
        try db.foreignKeysEnabled()
    }.value
    #expect(enabled == true)
}

@Test func v1InitialMigrationPassesIntegrityAndForeignKeyChecks() throws {
    let db = try AuroraDatabase.inMemory()
    #expect(try db.integrityCheck() == "ok")
    #expect(try db.foreignKeyViolationCount() == 0)
}

@Test func duplicateFolderOnSameVolumeIsRejected() throws {
    let db = try AuroraDatabase.inMemory()
    let folder = IndexedFolderRecord(
        volumeUUID: "VOL-A",
        relativeRootPath: "/Photos/2026/",
        canonicalPath: "/Volumes/A/Photos/2026"
    )
    _ = try db.addIndexedFolder(folder)

    #expect(throws: AuroraError.self) {
        try db.addIndexedFolder(folder)
    }
}

@Test func nestedFolderAddAndRemovePreservesUserMetadata() throws {
    let db = try AuroraDatabase.inMemory()
    let parent = try db.addIndexedFolder(
        IndexedFolderRecord(
            volumeUUID: "VOL-A",
            relativeRootPath: "Photos",
            canonicalPath: "/Volumes/A/Photos"
        )
    )
    let parentID = try #require(parent.id)

    let mediaID = try db.upsertMediaItem(
        MediaItemRecord(
            folderID: parentID,
            volumeUUID: "VOL-A",
            relativePath: "Photos/Trip/sunset.jpg",
            canonicalPath: "/Volumes/A/Photos/Trip/sunset.jpg",
            fileName: "sunset.jpg",
            fileExtension: "jpg",
            mediaType: "image",
            isFavorite: true,
            rating: 5
        )
    )
    let collectionID = try db.createCollection(name: "Summer")
    try db.addMedia(mediaID, toCollection: collectionID)
    try db.addTag("landscape", toMedia: mediaID)
    try db.upsertEditRecipe(mediaID: mediaID, recipeJSON: "{\"rotate\":90}")
    try db.upsertPlaybackState(mediaID: mediaID, positionSec: 42.5)

    // Adding nested child folder reassigns deeper media_item to child
    let child = try db.addIndexedFolder(
        IndexedFolderRecord(
            volumeUUID: "VOL-A",
            relativeRootPath: "Photos/Trip",
            canonicalPath: "/Volumes/A/Photos/Trip"
        )
    )
    let childID = try #require(child.id)
    #expect(child.parentFolderID == parentID)
    #expect(try db.fetchMediaItem(id: mediaID)?.folderID == childID)

    // Removing child reassigns media_item back up to parent and preserves metadata
    try db.removeIndexedFolder(id: childID)
    let restored = try #require(try db.fetchMediaItem(id: mediaID))
    #expect(restored.folderID == parentID)
    #expect(restored.isFavorite == true)
    #expect(restored.rating == 5)
    #expect(try db.countCollectionLinks(mediaID: mediaID) == 1)
    #expect(try db.countTagLinks(mediaID: mediaID) == 1)
    #expect(try db.fetchEditRecipe(mediaID: mediaID) == "{\"rotate\":90}")
    #expect(try db.fetchPlaybackPosition(mediaID: mediaID) == 42.5)
}

@Test func fts5TriggerSyncAndRebuildRecovery() throws {
    let db = try AuroraDatabase.inMemory()
    let folder = try db.addIndexedFolder(
        IndexedFolderRecord(
            volumeUUID: "VOL-F",
            relativeRootPath: "Library",
            canonicalPath: "/Volumes/F/Library"
        )
    )
    let folderID = try #require(folder.id)

    let mediaID = try db.upsertMediaItem(
        MediaItemRecord(
            folderID: folderID,
            volumeUUID: "VOL-F",
            relativePath: "Library/kyoto.heic",
            canonicalPath: "/Volumes/F/Library/kyoto.heic",
            fileName: "kyoto.heic",
            fileExtension: "heic",
            mediaType: "image"
        ),
        cameraModel: "Fujifilm X-T5",
        lensModel: "XF 35mm"
    )

    // INSERT trigger sync
    #expect(try db.searchMediaIDs(query: "kyoto") == [mediaID])
    #expect(try db.searchMediaIDs(query: "Fujifilm") == [mediaID])

    // UPDATE trigger sync via tag addition
    try db.addTag("temple", toMedia: mediaID)
    #expect(try db.searchMediaIDs(query: "temple") == [mediaID])

    // Deliberate FTS5 inconsistency -> integrity-check fails -> rebuild recovers
    try db.corruptSearchIndexForTesting(fakeRowID: 9999, fakeText: "ghostfile")
    #expect(throws: AuroraError.self) {
        try db.checkSearchIndexIntegrity()
    }
    try db.rebuildSearchIndex()
    try db.checkSearchIndexIntegrity()
    #expect(try db.searchMediaIDs(query: "ghostfile").isEmpty)
    #expect(try db.searchMediaIDs(query: "kyoto") == [mediaID])

    // DELETE trigger sync
    try db.deleteMediaItem(id: mediaID)
    #expect(try db.searchMediaIDs(query: "kyoto").isEmpty)
}

@Test func interruptedScanLeavesZeroMissingMarksWhileCompletedMarksUnvisited() throws {
    let db = try AuroraDatabase.inMemory()
    let folder = try db.addIndexedFolder(
        IndexedFolderRecord(
            volumeUUID: "VOL-S",
            relativeRootPath: "Clips",
            canonicalPath: "/Volumes/S/Clips"
        )
    )
    let folderID = try #require(folder.id)

    let scan1 = try db.startIndexRun(folderID: folderID)
    let visitedID = try db.upsertMediaItem(
        MediaItemRecord(
            folderID: folderID,
            volumeUUID: "VOL-S",
            relativePath: "Clips/a.mp4",
            canonicalPath: "/Volumes/S/Clips/a.mp4",
            fileName: "a.mp4",
            fileExtension: "mp4",
            mediaType: "video",
            lastSeenScanID: scan1
        )
    )
    let staleID = try db.upsertMediaItem(
        MediaItemRecord(
            folderID: folderID,
            volumeUUID: "VOL-S",
            relativePath: "Clips/b.mp4",
            canonicalPath: "/Volumes/S/Clips/b.mp4",
            fileName: "b.mp4",
            fileExtension: "mp4",
            mediaType: "video",
            lastSeenScanID: scan1
        )
    )
    try db.finishIndexRun(id: scan1, status: .completed)

    // Interrupted scan leaves both rows untouched (missing_at == nil)
    let scan2 = try db.startIndexRun(folderID: folderID)
    try db.markInterruptedRuns()
    #expect(try db.reconcileMissingFiles(folderID: folderID, scanID: scan2) == 0)
    #expect(try db.fetchMediaItem(id: visitedID)?.missingAt == nil)
    #expect(try db.fetchMediaItem(id: staleID)?.missingAt == nil)

    // Completed scan with scan_errors > 0 also marks zero rows missing
    let scan3 = try db.startIndexRun(folderID: folderID)
    try db.finishIndexRun(id: scan3, status: .completed, scanErrors: 1)
    #expect(try db.reconcileMissingFiles(folderID: folderID, scanID: scan3) == 0)

    // Clean completed scan visiting only `visitedID` marks `staleID` missing
    let scan4 = try db.startIndexRun(folderID: folderID)
    _ = try db.upsertMediaItem(
        MediaItemRecord(
            folderID: folderID,
            volumeUUID: "VOL-S",
            relativePath: "Clips/a.mp4",
            canonicalPath: "/Volumes/S/Clips/a.mp4",
            fileName: "a.mp4",
            fileExtension: "mp4",
            mediaType: "video",
            lastSeenScanID: scan4
        )
    )
    try db.finishIndexRun(id: scan4, status: .completed, scanErrors: 0, rootReadable: true, rootVolumeOnline: true)
    #expect(try db.reconcileMissingFiles(folderID: folderID, scanID: scan4) == 1)
    #expect(try db.fetchMediaItem(id: visitedID)?.missingAt == nil)
    #expect(try db.fetchMediaItem(id: staleID)?.missingAt != nil)
}

@Test func foreignKeyDeletionRulesAreEnforced() throws {
    let db = try AuroraDatabase.inMemory()
    let folder = try db.addIndexedFolder(
        IndexedFolderRecord(
            volumeUUID: "VOL-K",
            relativeRootPath: "Archive",
            canonicalPath: "/Volumes/K/Archive"
        )
    )
    let folderID = try #require(folder.id)

    let mediaID = try db.upsertMediaItem(
        MediaItemRecord(
            folderID: folderID,
            volumeUUID: "VOL-K",
            relativePath: "Archive/item.png",
            canonicalPath: "/Volumes/K/Archive/item.png",
            fileName: "item.png",
            fileExtension: "png",
            mediaType: "image"
        )
    )

    // Deleting a collection preserves media_items
    let collectionID = try db.createCollection(name: "KeepMe")
    try db.addMedia(mediaID, toCollection: collectionID)
    try db.deleteCollection(id: collectionID)
    #expect(try db.fetchMediaItem(id: mediaID) != nil)
    #expect(try db.countCollectionLinks(mediaID: mediaID) == 0)

    // Direct folder deletion respects ON DELETE RESTRICT while media_items exist
    #expect(throws: AuroraError.self) {
        try db.deleteFolderRowDirectly(id: folderID)
    }
    #expect(try db.foreignKeyViolationCount() == 0)
}

@Test func onDiskPoolUsesWALModeAndVacuumBackupWorks() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("aurora-db-test-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: dir) }

    let dbURL = dir.appendingPathComponent("catalog.sqlite")
    let backupURL = dir.appendingPathComponent("backup.sqlite")

    let db = try AuroraDatabase.open(at: dbURL)
    #expect(try db.journalMode().lowercased() == "wal")
    #expect(try db.foreignKeysEnabled() == true)

    _ = try db.addIndexedFolder(
        IndexedFolderRecord(
            volumeUUID: "VOL-DISK",
            relativeRootPath: "Pictures",
            canonicalPath: "/Volumes/Disk/Pictures"
        )
    )

    try db.backupDatabase(to: backupURL)
    try AuroraDatabase.validateBackup(at: backupURL)
    let invalid = backupURL.deletingLastPathComponent().appendingPathComponent("invalid.sqlite")
    try Data("not a database".utf8).write(to: invalid)
    #expect(throws: (any Error).self) { try AuroraDatabase.validateBackup(at: invalid) }
    #expect(fm.fileExists(atPath: backupURL.path) == true)

    let restored = try AuroraDatabase.open(at: backupURL, runMigrations: false)
    #expect(try restored.integrityCheck() == "ok")
    #expect(try restored.fetchIndexedFolders().count == 1)
}

@Test("Phase 5: collections CRUD (create, rename, add, remove, delete)")
func phase5CollectionsCRUD() throws {
    let db = try AuroraDatabase.inMemory()
    let folder = try db.addIndexedFolder(
        IndexedFolderRecord(volumeUUID: "VOL-P5", relativeRootPath: "Photos", canonicalPath: "/Photos")
    )
    let folderID = try #require(folder.id)
    let mediaID = try db.upsertMediaItem(
        MediaItemRecord(
            folderID: folderID,
            volumeUUID: "VOL-P5",
            relativePath: "Photos/sunset.jpg",
            canonicalPath: "/Photos/sunset.jpg",
            fileName: "sunset.jpg",
            fileExtension: "jpg",
            mediaType: "photo"
        )
    )

    let colID = try db.createCollection(name: "Favorites Trip")
    var collections = try db.fetchCollections()
    #expect(collections.count == 1)
    #expect(collections.first?.itemCount == 0)

    try db.addMedia(mediaID, toCollection: colID)
    collections = try db.fetchCollections()
    #expect(collections.first?.itemCount == 1)
    #expect(try db.fetchMediaIDs(inCollection: colID) == [mediaID])
    #expect(try db.fetchCollectionIDs(forMedia: mediaID) == [colID])

    try db.renameCollection(id: colID, name: "Goa Sunset")
    #expect(try db.fetchCollections().first?.name == "Goa Sunset")

    try db.removeMedia(mediaID, fromCollection: colID)
    #expect(try db.fetchCollections().first?.itemCount == 0)

    try db.deleteCollection(id: colID)
    #expect(try db.fetchCollections().isEmpty)
}

@Test("Phase 5: tags CRUD keeps FTS5 index synchronized")
func phase5TagsCRUDAndFTSSync() throws {
    let db = try AuroraDatabase.inMemory()
    let folder = try db.addIndexedFolder(
        IndexedFolderRecord(volumeUUID: "VOL-TAG", relativeRootPath: "Photos", canonicalPath: "/Photos")
    )
    let folderID = try #require(folder.id)
    let mediaID = try db.upsertMediaItem(
        MediaItemRecord(
            folderID: folderID,
            volumeUUID: "VOL-TAG",
            relativePath: "Photos/beach.jpg",
            canonicalPath: "/Photos/beach.jpg",
            fileName: "beach.jpg",
            fileExtension: "jpg",
            mediaType: "photo"
        )
    )

    try db.addTag("Landscape", toMedia: mediaID)
    try db.addTag("GoldenHour", toMedia: mediaID)
    #expect(try db.fetchTags().count == 2)
    #expect(try db.fetchTags(forMedia: mediaID) == ["GoldenHour", "Landscape"])
    #expect(try db.searchMediaIDsSafe(query: "GoldenHour") == [mediaID])

    try db.removeTag("GoldenHour", fromMedia: mediaID)
    #expect(try db.searchMediaIDsSafe(query: "GoldenHour").isEmpty)
    #expect(try db.searchMediaIDsSafe(query: "Landscape") == [mediaID])

    let landscapeID = try #require(try db.fetchTags().first(where: { $0.name == "Landscape" })?.id)
    try db.deleteTag(id: landscapeID)
    #expect(try db.fetchTags().allSatisfy { $0.name != "Landscape" })
    #expect(try db.searchMediaIDsSafe(query: "Landscape").isEmpty)
}

@Test("Phase 5: edit recipe persistence and deletion")
func phase5EditRecipeCRUD() throws {
    let db = try AuroraDatabase.inMemory()
    let folder = try db.addIndexedFolder(
        IndexedFolderRecord(volumeUUID: "VOL-EDIT", relativeRootPath: "Photos", canonicalPath: "/Photos")
    )
    let folderID = try #require(folder.id)
    let mediaID = try db.upsertMediaItem(
        MediaItemRecord(
            folderID: folderID,
            volumeUUID: "VOL-EDIT",
            relativePath: "Photos/portrait.jpg",
            canonicalPath: "/Photos/portrait.jpg",
            fileName: "portrait.jpg",
            fileExtension: "jpg",
            mediaType: "photo"
        )
    )

    let recipe = EditRecipe(exposure: 0.75, contrast: 1.15, saturation: 1.1, temperature: 0.25, vignette: 0.4)
    let json = try recipe.encodedJSON()
    try db.upsertEditRecipe(mediaID: mediaID, recipeJSON: json)

    let loadedJSON = try #require(try db.fetchEditRecipe(mediaID: mediaID))
    let decoded = try #require(EditRecipe.decoded(from: loadedJSON))
    #expect(decoded == recipe)

    try db.deleteEditRecipe(mediaID: mediaID)
    #expect(try db.fetchEditRecipe(mediaID: mediaID) == nil)
}

@Test("Phase 5: safe rename path update refreshes catalog and FTS5")
func phase5RenamePathSync() throws {
    let db = try AuroraDatabase.inMemory()
    let folder = try db.addIndexedFolder(
        IndexedFolderRecord(volumeUUID: "VOL-REN", relativeRootPath: "Photos", canonicalPath: "/Photos")
    )
    let folderID = try #require(folder.id)
    let mediaID = try db.upsertMediaItem(
        MediaItemRecord(
            folderID: folderID,
            volumeUUID: "VOL-REN",
            relativePath: "Photos/oldname.jpg",
            canonicalPath: "/Photos/oldname.jpg",
            fileName: "oldname.jpg",
            fileExtension: "jpg",
            mediaType: "photo"
        )
    )

    try db.updateMediaPathAfterRename(
        id: mediaID,
        newRelativePath: "Photos/aurora_renamed.jpg",
        newCanonicalPath: "/Photos/aurora_renamed.jpg",
        newFileName: "aurora_renamed.jpg",
        newExtension: "jpg"
    )

    let fetched = try #require(try db.fetchMediaItem(id: mediaID))
    #expect(fetched.fileName == "aurora_renamed.jpg")
    #expect(fetched.relativePath == "Photos/aurora_renamed.jpg")
    #expect(try db.searchMediaIDsSafe(query: "aurora_renamed") == [mediaID])
}


@Test func reviewFlagsAndVersionsAreIndependentOfOriginalAndCurrentEdits() throws {
    let db = try AuroraDatabase.inMemory()
    let folder = try db.addIndexedFolder(IndexedFolderRecord(volumeUUID: "TEST", relativeRootPath: "Library", canonicalPath: "/Library"))
    let id = try db.upsertMediaItem(MediaItemRecord(folderID: try #require(folder.id), volumeUUID: "TEST",
        relativePath: "Library/a.jpg", canonicalPath: "/Library/a.jpg", fileName: "a.jpg", fileExtension: "jpg", mediaType: "photo"))
    try db.setReviewFlag(.pick, mediaID: id)
    #expect(try db.reviewFlags()[id] == .pick)
    try db.setReviewFlag(.reject, mediaID: id)
    #expect(try db.reviewFlags()[id] == .reject)
    #expect(try db.fetchMediaItem(id: id)?.deletedAt == nil)
    try db.setReviewFlag(nil, mediaID: id)
    #expect(try db.reviewFlags().isEmpty)
    let recipe = EditRecipe(exposure: 0.5)
    try db.saveVersion(recipe, named: " Day ", mediaID: id)
    #expect(throws: (any Error).self) { try db.saveVersion(.identity, named: "day", mediaID: id) }
    #expect(try db.versions(mediaID: id).first?.recipe == recipe)
    #expect(try db.fetchEditRecipe(mediaID: id) == nil)
    try db.setReviewFlag(.pick, mediaID: id)
    try db.deleteMediaItem(id: id)
    #expect(try db.versions(mediaID: id).isEmpty)
    #expect(try db.reviewFlags().isEmpty)
}

@Test func discoveryRespectsVisibilityAndRenameJournal() throws {
    let db = try AuroraDatabase.inMemory()
    let folder = try db.addIndexedFolder(IndexedFolderRecord(volumeUUID: "TEST", relativeRootPath: "Library", canonicalPath: "/Library"))
    let folderID = try #require(folder.id)
    func add(_ file: String, _ ext: String) throws -> Int64 {
        try db.upsertMediaItem(MediaItemRecord(folderID: folderID, volumeUUID: "TEST", relativePath: "Library/\(file)",
            canonicalPath: "/Library/\(file)", fileName: file, fileExtension: ext, mediaType: ext == "mov" ? "video" : "photo"))
    }
    let a = try add("a.jpg", "jpg")
    let b = try add("b.jpg", "jpg")
    let motion = try add("motion.mov", "mov")
    for item in try db.unprocessedMedia() {
        try db.storeDiscovery(item, words: item.id == a ? "lighthouse" : "", labels: "sea",
                              fingerprint: item.photo ? (item.id == a ? 10 : 11) : nil, pair: item.id == b ? nil : "asset")
    }
    #expect(try db.pairedMedia(a) == motion)
    #expect(try db.similarPhotos(a) == [b])
    #expect(try db.searchMediaIDsSafe(query: "light sea") == [a])
    try db.setHidden(mediaID: a, hiddenAt: Date())
    #expect(try db.pairedMedia(motion) == nil)
    #expect(try db.searchMediaIDsSafe(query: "light").isEmpty)
    try db.recordIntent(id: b, source: "/Library/b.jpg", destination: "/Library/c.jpg", identity: Data([1]))
    #expect(try db.pendingRenames().count == 1)
    try db.updateMediaPathAfterRename(id: b, newRelativePath: "Library/c.jpg", newCanonicalPath: "/Library/c.jpg", newFileName: "c.jpg", newExtension: "jpg")
    #expect(try db.pendingRenames().isEmpty)
    #expect(try db.searchMediaIDsSafe(query: "sea").isEmpty)
    try db.clearDiscovery()
    #expect(try db.unprocessedMedia().count == 2)
}

@Test func hidingSoftDeletingAndDeletingRemoveDiscoveryRows() throws {
    let db = try AuroraDatabase.inMemory()
    let folder = try db.addIndexedFolder(
        IndexedFolderRecord(volumeUUID: "VOL-DISC", relativeRootPath: "Library", canonicalPath: "/Library")
    )
    let folderID = try #require(folder.id)

    func addPhoto(_ name: String) throws -> Int64 {
        try db.upsertMediaItem(
            MediaItemRecord(
                folderID: folderID,
                volumeUUID: "VOL-DISC",
                relativePath: "Library/\(name)",
                canonicalPath: "/Library/\(name)",
                fileName: name,
                fileExtension: "jpg",
                mediaType: "photo"
            )
        )
    }

    let hiddenID = try addPhoto("hidden.jpg")
    let deletedID = try addPhoto("trashed.jpg")
    let permanentID = try addPhoto("permanent.jpg")
    let neighborID = try addPhoto("neighbor.jpg")

    for item in try db.unprocessedMedia() {
        let word: String
        switch item.id {
        case hiddenID: word = "orchid"
        case deletedID: word = "glacier"
        case permanentID: word = "volcano"
        default: word = "meadow"
        }
        try db.storeDiscovery(item, words: word, labels: "nature", fingerprint: 42, pair: nil)
    }

    #expect(try db.searchMediaIDsSafe(query: "orchid") == [hiddenID])
    #expect(try db.searchMediaIDsSafe(query: "glacier") == [deletedID])
    #expect(try db.searchMediaIDsSafe(query: "volcano") == [permanentID])
    #expect(try db.similarPhotos(neighborID).count == 3)

    // Hiding removes discovery and FTS rows via trigger.
    try db.setHidden(mediaID: hiddenID, hiddenAt: Date())
    #expect(try db.searchMediaIDsSafe(query: "orchid").isEmpty)
    #expect(try db.similarPhotos(neighborID).contains(hiddenID) == false)

    // Moving to Recently Deleted removes discovery and FTS rows via trigger.
    try db.setDeleted(mediaID: deletedID, deletedAt: Date())
    #expect(try db.searchMediaIDsSafe(query: "glacier").isEmpty)
    #expect(try db.similarPhotos(neighborID).contains(deletedID) == false)

    // Permanent deletion removes discovery and FTS rows via ON DELETE CASCADE + trigger.
    try db.deleteMediaItem(id: permanentID)
    #expect(try db.searchMediaIDsSafe(query: "volcano").isEmpty)
    #expect(try db.similarPhotos(neighborID).isEmpty)

    // Unhiding/restoring makes the surviving items eligible for re-analysis (rows were truly gone).
    try db.setHidden(mediaID: hiddenID, hiddenAt: nil)
    try db.setDeleted(mediaID: deletedID, deletedAt: nil)
    let pendingIDs = Set(try db.unprocessedMedia().map(\.id))
    #expect(pendingIDs == Set([hiddenID, deletedID]))
}

@Test func removedItemsStayRemovedUntilTheFolderIsAddedAgain() throws {
    let db = try AuroraDatabase.inMemory()
    let root = IndexedFolderRecord(volumeUUID: "VOL-RM", relativeRootPath: "Library", canonicalPath: "/Library")

    func scan(_ folderID: Int64) throws -> Int {
        let item = MediaItemRecord(
            folderID: folderID,
            volumeUUID: "VOL-RM",
            relativePath: "Library/a.jpg",
            canonicalPath: "/Library/a.jpg",
            fileName: "a.jpg",
            fileExtension: "jpg",
            mediaType: "photo"
        )
        return try db.batchUpsertMediaItems([(item: item, cameraModel: "", lensModel: "")]).added
    }

    let firstID = try #require(try db.addIndexedFolder(root).id)
    #expect(try scan(firstID) == 1)
    let mediaID = try #require(try db.unprocessedMedia().first?.id)
    try db.deleteMediaItem(id: mediaID)
    #expect(try scan(firstID) == 0)
    #expect(try db.unprocessedMedia().isEmpty)

    try db.removeIndexedFolder(id: firstID)
    let secondID = try #require(try db.addIndexedFolder(root).id)
    #expect(try scan(secondID) == 1)
}
