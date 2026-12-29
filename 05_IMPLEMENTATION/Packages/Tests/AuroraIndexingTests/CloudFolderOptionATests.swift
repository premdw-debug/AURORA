import AuroraCore
import AuroraDatabase
import Foundation
import Testing
@testable import AuroraIndexing

@Test func cloudStoragePathClassifierDetectsProvidersAndRejectsLocal() {
    let root = "/Users/test/Library/CloudStorage"

    #expect(CloudStoragePathClassifier.isGoogleDrivePath(
        root + "/GoogleDrive-me@example.com/My Drive/Photos/img.jpg", root: root))
    #expect(CloudStoragePathClassifier.isGoogleDrivePath(
        root + "/GoogleDrive-me@example.com", root: root))
    #expect(CloudStoragePathClassifier.isCloudStoragePath(
        root + "/Dropbox/x.mp4", root: root))
    #expect(!CloudStoragePathClassifier.isGoogleDrivePath(
        root + "/Dropbox/x.mp4", root: root))
    #expect(!CloudStoragePathClassifier.isCloudStoragePath(
        "/Users/test/Pictures/img.jpg", root: root))
    #expect(!CloudStoragePathClassifier.isCloudStoragePath(root, root: root))

    #expect(CloudStoragePathClassifier.cloudProviderName(
        for: root + "/GoogleDrive-a@b.c/f", root: root) == "Google Drive")
    #expect(CloudStoragePathClassifier.cloudProviderName(
        for: root + "/Dropbox/f", root: root) == "Cloud")
    #expect(CloudStoragePathClassifier.cloudProviderName(
        for: "/tmp/f", root: root) == nil)
}

@Test func cloudRootIsNotSandboxContainerPath() {
    let root = CloudStoragePathClassifier.cloudStorageRootPath
    #expect(root.hasSuffix("/Library/CloudStorage"))
    #expect(!root.contains("/Containers/"))
}

@Test func indexedFolderRecordCloudFlagsMatchPath() {
    var rec = IndexedFolderRecord(
        volumeUUID: "v",
        relativeRootPath: "r",
        canonicalPath: "/Users/test/Library/CloudStorage/GoogleDrive-a@b.c/My Drive"
    )
    #expect(CloudStoragePathClassifier.isGoogleDrivePath(
        rec.canonicalPath, root: "/Users/test/Library/CloudStorage"))

    rec = IndexedFolderRecord(volumeUUID: "v", relativeRootPath: "r", canonicalPath: "/Users/test/Pictures")
    #expect(!CloudStoragePathClassifier.isCloudStoragePath(
        rec.canonicalPath, root: "/Users/test/Library/CloudStorage"))
}

@Test func offlineCloudScanIsInterruptedWithoutMarkingMissing() async throws {
    let db = try AuroraDatabase.inMemory()
    let cloudPath = CloudStoragePathClassifier.cloudStorageRootPath + "/GoogleDrive-test@example.com/My Drive/Photos"
    let folder = try db.addIndexedFolder(
        IndexedFolderRecord(
            volumeUUID: "synthetic-cloud-test",
            isSyntheticVolumeID: true,
            relativeRootPath: "GoogleDrive-test@example.com/My Drive/Photos",
            canonicalPath: cloudPath
        )
    )
    let folderID = try #require(folder.id)

    _ = try db.upsertMediaItem(
        MediaItemRecord(
            folderID: folderID,
            volumeUUID: "synthetic-cloud-test",
            relativePath: "GoogleDrive-test@example.com/My Drive/Photos/keep.jpg",
            canonicalPath: cloudPath + "/keep.jpg",
            fileName: "keep.jpg",
            fileExtension: "jpg",
            mediaType: "photo"
        )
    )

    let offline = IndexingService(database: db, networkStatusProvider: { false })
    let summary = try await offline.indexFolder(folder, rootURL: URL(fileURLWithPath: cloudPath, isDirectory: true))
    #expect(summary.status == .interrupted)
    #expect(summary.missingMarkedCount == 0)
    #expect(summary.scanErrors == 0)

    let items = try db.fetchMediaItems(folderID: folderID, includeMissing: true)
    #expect(items.allSatisfy { $0.missingAt == nil })
}

@Test func onlineCloudScanIsNotBlockedByOfflineGuard() async throws {
    let db = try AuroraDatabase.inMemory()
    let cloudPath = CloudStoragePathClassifier.cloudStorageRootPath + "/GoogleDrive-test@example.com/MissingSubfolder"
    let folder = try db.addIndexedFolder(
        IndexedFolderRecord(
            volumeUUID: "synthetic-cloud-test",
            isSyntheticVolumeID: true,
            relativeRootPath: "GoogleDrive-test@example.com/MissingSubfolder",
            canonicalPath: cloudPath
        )
    )

    let online = IndexingService(database: db, networkStatusProvider: { true })
    let summary = try await online.indexFolder(folder, rootURL: URL(fileURLWithPath: cloudPath, isDirectory: true))
    #expect(summary.status != .interrupted)
}
