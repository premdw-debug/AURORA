//
//  AppContainer+Vault.swift
//  AURORA
//

import AppKit
import AuroraCore
import AuroraDatabase
import AuroraIndexing
import CoreGraphics
import FileAccessService
import Foundation
import MediaImageEngine
import MediaVideoEngine
import Observation
import SwiftUI
import UniformTypeIdentifiers

extension AppContainer {
    // MARK: - Vault Auth (Hidden & Recently Deleted — Independent of macOS Password)

    func unlockVault(_ destination: SidebarDestination, withPassword password: String) -> Bool {
        let ok = vaultAuth.verifyPassword(password)
        if ok {
            unlockedVaultSections.insert(destination)
        }
        return ok
    }

    func unlockVaultWithBiometrics(_ destination: SidebarDestination, reason: String) async -> Bool {
        let generation = lockGeneration
        let ok = await vaultAuth.authenticateWithBiometrics(reason: reason)
        guard generation == lockGeneration else { return false }
        if ok {
            unlockedVaultSections.insert(destination)
        }
        return ok
    }

    func lockVault(_ destination: SidebarDestination) {
        lockGeneration &+= 1
        unlockedVaultSections.remove(destination)
        if selectedDestination == destination { dismissProtectedContent() }
    }

    func lockAllVaultSections() {
        lockGeneration &+= 1
        itemsToPermanentlyDelete = []
        isBatchPermanentDeleteConfirmPresented = false
        isEmptyRecentlyDeletedConfirmPresented = false
        unlockedVaultSections.removeAll()
        if !selectedDestination.isProtectedVault, let url = activeVideoURL, isProtectedLibraryURL(url) {
            if isMiniPlayerPresented { toggleMiniPlayer() }
            videoEngine?.stop()
            activeVideoURL = nil
            currentVideoIndex = nil
        }
        if selectedDestination.isProtectedVault { dismissProtectedContent() }
    }

    private func dismissProtectedContent() {
        if activeMediaKind != nil { returnToGrid() }
        if let url = activeVideoURL, isProtectedLibraryURL(url) {
            if isMiniPlayerPresented { toggleMiniPlayer() }
            activeVideoWarmTask?.cancel()
            videoEngine?.stop()
            activeVideoURL = nil
            currentVideoIndex = nil
        }
        // returnToGrid restores the active URL, so clear selection last.
        clearSelection()
        activeDecodeTask?.cancel()
        activeWarmTask?.cancel()
        isDecodingPhoto = false
        activePhotoURL = nil
        rawCurrentImage = nil
        currentImage = nil
        currentMetadata = nil
        undoRecipes.removeAll()
        redoRecipes.removeAll()
        copiedRecipe = nil
        recentDecodedPhotos.removeAll()
        recentDecodedOrder.removeAll()
        // Swap before releasing so a quick reopen never waits on an old decode.
        let previous = photoPrefetcher
        photoPrefetcher = PhotoPrefetcher()
        Task { await previous.releaseAll() }
    }

    private func updateMediaVaultFlags(for url: URL, hiddenAt: Date?, deletedAt: Date?) {
        storeVaultFlags(for: url, hiddenAt: hiddenAt, deletedAt: deletedAt)
        rebuildMediaItemsCache()
    }

    func storeVaultFlags(for url: URL, hiddenAt: Date?, deletedAt: Date?) {
        let key = url.standardizedFileURL
        guard let record = mediaRecordsByURL[key] else { return }
        let updated = MediaItemRecord(
            id: record.id,
            folderID: record.folderID,
            volumeUUID: record.volumeUUID,
            relativePath: record.relativePath,
            canonicalPath: record.canonicalPath,
            fileResourceIDBlob: record.fileResourceIDBlob,
            fileResourceIDHash: record.fileResourceIDHash,
            posixInode: record.posixInode,
            fileName: record.fileName,
            fileExtension: record.fileExtension,
            uti: record.uti,
            mediaType: record.mediaType,
            fileSize: record.fileSize,
            contentHash: record.contentHash,
            capturedAt: record.capturedAt,
            modifiedAt: record.modifiedAt,
            addedAt: record.addedAt,
            lastOpenedAt: record.lastOpenedAt,
            lastSeenScanID: record.lastSeenScanID,
            missingAt: record.missingAt,
            width: record.width,
            height: record.height,
            durationSec: record.durationSec,
            isFavorite: record.isFavorite,
            rating: record.rating,
            deletedAt: deletedAt,
            hiddenAt: hiddenAt
        )
        mediaRecordsByURL[key] = updated
    }

    func moveToRecentlyDeleted(_ item: MediaLibraryItem) {
        let sourceURL = item.url.standardizedFileURL
        guard !isCloudURL(sourceURL) else {
            lastErrorMessage = "Cloud items can't be moved to Recently Deleted here."
            return
        }
        guard let db = database, let mediaID = mediaRecordsByURL[sourceURL]?.id else {
            lastErrorMessage = "Only indexed library items can be moved to Recently Deleted."
            return
        }
        let now = Date()
        do {
            try db.setDeleted(mediaID: mediaID, deletedAt: now)
            updateMediaVaultFlags(for: sourceURL, hiddenAt: nil, deletedAt: now)
            if selectedGridItemURL == sourceURL {
                selectedGridItemURL = nil
            }
            if activeMediaKind == item.kind {
                returnToGrid()
            }
        } catch {
            lastErrorMessage = "Could not move to Recently Deleted: \(error.localizedDescription)"
        }
    }

    func restoreFromRecentlyDeleted(_ item: MediaLibraryItem) {
        let sourceURL = item.url.standardizedFileURL
        guard let db = database, let mediaID = mediaRecordsByURL[sourceURL]?.id else { return }
        do {
            try db.setDeleted(mediaID: mediaID, deletedAt: nil)
            updateMediaVaultFlags(for: sourceURL, hiddenAt: nil, deletedAt: nil)
            if selectedGridItemURL == sourceURL {
                selectedGridItemURL = nil
            }
            if activeMediaKind == item.kind {
                returnToGrid()
            }
        } catch {
            lastErrorMessage = "Could not restore item: \(error.localizedDescription)"
        }
    }

    func hideMediaItem(_ item: MediaLibraryItem) {
        let sourceURL = item.url.standardizedFileURL
        guard !isCloudURL(sourceURL) else {
            lastErrorMessage = "Cloud items can't be hidden here."
            return
        }
        guard let db = database, let mediaID = mediaRecordsByURL[sourceURL]?.id else {
            lastErrorMessage = "Only indexed library items can be hidden."
            return
        }
        let now = Date()
        do {
            try db.setHidden(mediaID: mediaID, hiddenAt: now)
            updateMediaVaultFlags(for: sourceURL, hiddenAt: now, deletedAt: nil)
            if selectedGridItemURL == sourceURL {
                selectedGridItemURL = nil
            }
            if activeMediaKind == item.kind {
                returnToGrid()
            }
        } catch {
            lastErrorMessage = "Could not hide item: \(error.localizedDescription)"
        }
    }

    func unhideMediaItem(_ item: MediaLibraryItem) {
        let sourceURL = item.url.standardizedFileURL
        guard let db = database, let mediaID = mediaRecordsByURL[sourceURL]?.id else { return }
        do {
            try db.setHidden(mediaID: mediaID, hiddenAt: nil)
            updateMediaVaultFlags(for: sourceURL, hiddenAt: nil, deletedAt: nil)
            if selectedGridItemURL == sourceURL {
                selectedGridItemURL = nil
            }
            if activeMediaKind == item.kind {
                returnToGrid()
            }
        } catch {
            lastErrorMessage = "Could not unhide item: \(error.localizedDescription)"
        }
    }

    func emptyRecentlyDeleted() {
        guard isVaultSectionUnlocked(.recentlyDeleted) else { return }
        let itemsToRemove = recentlyDeletedMediaItems
        guard !itemsToRemove.isEmpty, let db = database else { return }
        var removedURLs = Set<URL>()
        for item in itemsToRemove {
            let key = item.url.standardizedFileURL
            if let mediaID = mediaRecordsByURL[key]?.id {
                do {
                    try db.deleteMediaItem(id: mediaID)
                    mediaRecordsByURL.removeValue(forKey: key)
                    removedURLs.insert(key)
                } catch {
                    lastErrorMessage = "Could not remove \(item.fileName): \(error.localizedDescription)"
                }
            }
        }
        if !removedURLs.isEmpty {
            photoURLs.removeAll { removedURLs.contains($0.standardizedFileURL) }
            videoURLs.removeAll { removedURLs.contains($0.standardizedFileURL) }
            if let selected = selectedGridItemURL, removedURLs.contains(selected.standardizedFileURL) {
                selectedGridItemURL = nil
            }
            reloadOrganizationMetadata()
        }
    }
}
