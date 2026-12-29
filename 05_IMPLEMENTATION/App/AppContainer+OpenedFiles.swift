//
//  AppContainer+OpenedFiles.swift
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
    // MARK: - Opened Files (Ad-Hoc Session Items, Separate from Indexed Folders)

    func isProtectedLibraryURL(_ url: URL) -> Bool {
        guard let record = mediaRecordsByURL[url.standardizedFileURL] else { return false }
        return record.hiddenAt != nil || record.deletedAt != nil
    }

    func openAdHocMediaURLs(_ rawURLs: [URL]) {
        var seen = Set<URL>()
        let uniqueURLs = rawURLs.map(\.standardizedFileURL).filter { url in
            guard !seen.contains(url) else { return false }
            seen.insert(url)
            return ImageFormatRegistry.isSupportedImageURL(url) || VideoFormatRegistry.isSupportedVideoURL(url)
        }
        guard !uniqueURLs.isEmpty else { return }

        Task { [weak self] in
            guard let self else { return }
            self.lastErrorMessage = nil

            let libraryByURL = Dictionary(
                self.allMediaItems.map { ($0.url.standardizedFileURL, $0) },
                uniquingKeysWith: { first, _ in first }
            )

            var matchedLibraryItems: [MediaLibraryItem] = []
            var adHocItemsToOpen: [MediaLibraryItem] = []
            var updatedOpened = self.openedMediaItems
            var newlyLeased = self.activeFileScopeURLs

            for url in uniqueURLs {
                if self.isProtectedLibraryURL(url) { continue }
                if let existingLibraryItem = libraryByURL[url] {
                    matchedLibraryItems.append(existingLibraryItem)
                    continue
                }

                if !newlyLeased.contains(url) {
                    if await self.leaseManager.acquire(url) {
                        newlyLeased.append(url)
                    }
                }

                let kind: MediaKind = VideoFormatRegistry.isSupportedVideoURL(url) ? .video : .photo
                if let existingOpened = updatedOpened.first(where: { $0.url.standardizedFileURL == url }) {
                    adHocItemsToOpen.append(existingOpened)
                } else {
                    let item = MediaLibraryItem(url: url, kind: kind)
                    updatedOpened.append(item)
                    adHocItemsToOpen.append(item)
                }
            }

            // Check after lease acquisition: the library can change while awaiting it.
            self.activeFileScopeURLs = newlyLeased
            if uniqueURLs.contains(where: { self.isProtectedLibraryURL($0) }) {
                self.lastErrorMessage = "Open protected items from Hidden or Recently Deleted."
                matchedLibraryItems.removeAll { self.isProtectedLibraryURL($0.url) }
                adHocItemsToOpen.removeAll { self.isProtectedLibraryURL($0.url) }
                updatedOpened.removeAll { self.isProtectedLibraryURL($0.url) }
            }
            self.openedMediaItems = self.sortMediaItems(updatedOpened)
            guard !adHocItemsToOpen.isEmpty || !matchedLibraryItems.isEmpty else { return }
            self.clearOrganizationFilters()

            if !adHocItemsToOpen.isEmpty {
                self.selectedDestination = .openedFiles
                if uniqueURLs.count == 1, let single = adHocItemsToOpen.first {
                    self.openMediaItem(single)
                } else {
                    self.activeMediaKind = nil
                    self.selectedGridItemURL = adHocItemsToOpen.first?.url
                }
            } else if let firstMatch = matchedLibraryItems.first {
                if matchedLibraryItems.count == 1 {
                    self.openMediaItem(firstMatch)
                } else {
                    let allPhotos = matchedLibraryItems.allSatisfy { $0.kind == .photo }
                    let allVideos = matchedLibraryItems.allSatisfy { $0.kind == .video }
                    self.selectedDestination = allPhotos ? .photos : (allVideos ? .videos : .allMedia)
                    self.activeMediaKind = nil
                    self.selectedGridItemURL = firstMatch.url
                }
            }
        }
    }

    func removeFromOpenedFiles(_ item: MediaLibraryItem) {
        let key = item.url.standardizedFileURL
        openedMediaItems.removeAll { $0.url.standardizedFileURL == key }

        if activeFileScopeURLs.contains(key) {
            activeFileScopeURLs.removeAll { $0.standardizedFileURL == key }
            Task { await leaseManager.release(key) }
        }

        if activeMediaKind == item.kind && (activePhotoURL == key || activeVideoURL == key) {
            returnToGrid()
        }

        if selectedGridItemURL?.standardizedFileURL == key {
            selectedGridItemURL = openedMediaItems.first?.url
        }

        if openedMediaItems.isEmpty && selectedDestination == .openedFiles {
            selectedDestination = allMediaItems.isEmpty ? .home : .allMedia
        }
    }

    func clearOpenedFiles() {
        let removedURLs = Set(openedMediaItems.map { $0.url.standardizedFileURL })
        openedMediaItems = []

        Task { [weak self] in
            guard let self else { return }
            await self.releaseActiveFileLeasesAsync()
        }

        if let activePhoto = activePhotoURL, removedURLs.contains(activePhoto.standardizedFileURL) {
            returnToGrid()
        } else if let activeVideo = activeVideoURL, removedURLs.contains(activeVideo.standardizedFileURL) {
            returnToGrid()
        }

        if let selected = selectedGridItemURL, removedURLs.contains(selected.standardizedFileURL) {
            selectedGridItemURL = nil
        }

        if selectedDestination == .openedFiles {
            selectedDestination = allMediaItems.isEmpty ? .home : .allMedia
        }
    }

    func openMedia(in folder: IndexedFolderRecord) {
        if folder.isCloud && !isNetworkAvailable {
            lastErrorMessage = "Offline — reconnect to browse \(folder.displayName)."
            selectedFolderFilterID = folder.id
            activeMediaKind = nil
            selectedDestination = .allMedia
            return
        }
        guard let bookmarkData = folder.bookmarkData, let folderID = folder.id else {
            lastErrorMessage = String(localized: "photo.error.folder_unavailable", bundle: .main)
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try BookmarkManager.resolveBookmark(bookmarkData, refreshIfStale: true, readOnly: false)
                if let refreshed = resolved.refreshedBookmarkData {
                    try? self.database?.updateFolderBookmark(id: folderID, bookmarkData: refreshed)
                }

                if self.activeFolderScopeURLs[folderID] == nil {
                    let granted = await self.leaseManager.acquire(resolved.url)
                    guard granted else {
                        self.lastErrorMessage = FileAccessError.securityScopeDenied(path: resolved.url.path).localizedDescription
                        return
                    }
                    self.activeFolderScopeURLs[folderID] = resolved.url
                }

                self.lastErrorMessage = nil
                self.selectedFolderFilterID = folderID
                self.activeMediaKind = nil
                self.selectedDestination = .allMedia
                self.reloadAllIndexedLibraryMedia()

                // Run incremental background index + FSEvents watcher
                await self.indexFolderAndWatch(folder, rootURL: resolved.url)

                if self.visibleMediaItems.isEmpty {
                    self.lastErrorMessage = String(localized: "photo.error.no_photos_in_folder", bundle: .main)
                } else {
                    self.selectedGridItemURL = self.visibleMediaItems.first?.url
                }
            } catch {
                self.lastErrorMessage = error.localizedDescription
            }
        }
    }

    private func recordLastOpened(for url: URL) {
        guard !selectedDestination.isProtectedVault, !isProtectedLibraryURL(url) else { return }
        let key = url.standardizedFileURL
        guard let record = mediaRecordsByURL[key] else { return }
        let now = Date()
        if let db = database, let mediaID = record.id {
            // Off the main actor: a busy indexer must not stall opening a video.
            Task.detached(priority: .utility) {
                try? db.setLastOpened(mediaID: mediaID, date: now)
            }
        }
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
            lastOpenedAt: now,
            lastSeenScanID: record.lastSeenScanID,
            missingAt: record.missingAt,
            width: record.width,
            height: record.height,
            durationSec: record.durationSec,
            isFavorite: record.isFavorite,
            rating: record.rating,
            deletedAt: record.deletedAt,
            hiddenAt: record.hiddenAt
        )
        mediaRecordsByURL[key] = updated
        // Only "Recently Played" depends on `lastOpenedAt`, so update that list alone.
        // A full `rebuildMediaItemsCache()` here re-sorted the whole library on every open.
        guard let current = allMediaItems.first(where: { $0.url == key }) else { return }
        let refreshed = MediaLibraryItem(url: current.url, kind: current.kind, record: updated, folderID: current.folderID)
        recentlyPlayedMediaItems = Array(([refreshed] + recentlyPlayedMediaItems.filter { $0.url != key }).prefix(13))
    }

    func openMediaItem(_ item: MediaLibraryItem) {
        if isCloudURL(item.url) && !isNetworkAvailable {
            let provider = CloudStoragePathClassifier.cloudProviderName(for: item.url.path) ?? "a cloud folder"
            lastErrorMessage = "“\(item.url.lastPathComponent)” is in \(provider) and you’re offline. Reconnect to open it."
            return
        }
        // The filmstrip, keyboard and grid must all hand off playback the same way.
        if activeMediaKind == .video && item.kind == .photo {
            if let url = activeVideoURL { saveVideoResumeIfPublic(url) }
            videoEngine?.pause()
            if streamRecorder.isRecording { Task { await streamRecorder.stop() } }
        } else if activeMediaKind == .photo && item.kind == .video {
            activeDecodeTask?.cancel()
            activeWarmTask?.cancel()
            isDecodingPhoto = false
        }
        selectedGridItemURL = item.url
        if activeMediaKind != item.kind { activeMediaKind = item.kind }
        recordLastOpened(for: item.url)
        switch item.kind {
        case .photo:
            openPhoto(url: item.url)
        case .video:
            openVideo(url: item.url)
        case .webStream:
            break
        }
    }

    func saveVideoResumeIfPublic(_ url: URL) {
        guard !isProtectedLibraryURL(url), videoEngine?.localFileURL == url else { return }
        VideoResumeStore.shared.save(url: url, position: videoSnapshot.timePos, duration: videoSnapshot.duration)
    }

    func returnToGrid() {
        if streamRecorder.isRecording {
            Task { await streamRecorder.stop() }
        }
        if activeMediaKind == .photo, let url = activePhotoURL {
            selectedGridItemURL = url
        } else if activeMediaKind == .video, let url = activeVideoURL {
            selectedGridItemURL = url
            saveVideoResumeIfPublic(url)
            videoEngine?.pause()
        } else if activeMediaKind == .webStream, !isWebStreamMiniPlayerPresented {
            webStream?.close()
            webStream = nil
        }
        stopSlideshow()
        activeMediaKind = nil
    }

    func openPhotos(in folder: IndexedFolderRecord) {
        guard let bookmarkData = folder.bookmarkData else {
            lastErrorMessage = String(localized: "photo.error.folder_unavailable", bundle: .main)
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try BookmarkManager.resolveBookmark(bookmarkData, refreshIfStale: true, readOnly: false)
                if let refreshed = resolved.refreshedBookmarkData, let folderID = folder.id {
                    try? self.database?.updateFolderBookmark(id: folderID, bookmarkData: refreshed)
                }

                if let folderID = folder.id, self.activeFolderScopeURLs[folderID] == nil {
                    let granted = await self.leaseManager.acquire(resolved.url)
                    guard granted else {
                        self.lastErrorMessage = FileAccessError.securityScopeDenied(path: resolved.url.path).localizedDescription
                        return
                    }
                    self.activeFolderScopeURLs[folderID] = resolved.url
                }

                let rootURL = resolved.url
                let discovered = await Task.detached(priority: .userInitiated) {
                    Self.discoverPhotoURLs(in: rootURL)
                }.value

                if discovered.isEmpty {
                    self.photoURLs = []
                    self.activePhotoURL = nil
                    self.currentPhotoIndex = nil
                    self.currentImage = nil
                    self.currentMetadata = nil
                    self.lastErrorMessage = String(localized: "photo.error.no_photos_in_folder", bundle: .main)
                } else {
                    self.lastErrorMessage = nil
                    self.photoURLs = discovered
                    self.selectPhoto(at: 0)
                }
                // Last, so leaving an open viewer acts on the newly loaded photo.
                self.selectedDestination = .photos
            } catch {
                self.lastErrorMessage = error.localizedDescription
            }
        }
    }

    private func cacheDecodedPhoto(_ decoded: DecodedImage, for url: URL) {
        let key = url.standardizedFileURL
        recentDecodedPhotos[key] = decoded
        recentDecodedOrder.removeAll { $0 == key }
        recentDecodedOrder.append(key)
        let budget = limitPreloading ? 64 * 1024 * 1024 : 192 * 1024 * 1024
        func byteCost() -> Int {
            recentDecodedPhotos.values.reduce(0) { $0 + $1.cgImage.bytesPerRow * $1.cgImage.height }
        }
        while recentDecodedOrder.count > maxRecentDecodedPhotos || byteCost() > budget {
            let evicted = recentDecodedOrder.removeFirst()
            recentDecodedPhotos.removeValue(forKey: evicted)
        }
    }

    private func applyDecodedPhoto(_ decoded: DecodedImage, for targetURL: URL) {
        rawCurrentImage = decoded.cgImage
        loadEditRecipe(for: targetURL)
        if currentEditRecipe.isIdentity {
            currentImage = decoded.cgImage
        } else if currentEditRecipe.hasRAWAdjustments {
            currentImage = ImageAdjustmentEngine.applyRAW(recipe: currentEditRecipe, url: targetURL, fallback: decoded.cgImage)
        } else {
            currentImage = ImageAdjustmentEngine.apply(recipe: currentEditRecipe, to: decoded.cgImage)
        }
        currentMetadata = decoded.metadata
        openedPhotoCount += 1
        isDecodingPhoto = false
    }

    var limitPreloading: Bool {
        let mode = UserDefaults.standard.string(forKey: "aurora.powerMode") ?? "Automatic"
        let process = ProcessInfo.processInfo
        return mode == "Efficiency" || process.thermalState == .critical || process.thermalState == .serious
            || (mode == "Automatic" && process.isLowPowerModeEnabled)
    }

    private func warmNeighbors(for targetURL: URL) {
        activeWarmTask?.cancel()
        guard !limitPreloading else { return }
        let cache = resolvedVisibleMediaCache()
        guard let index = cache.indexByURL[targetURL.standardizedFileURL] else { return }

        // Walk the visible queue only as far as needed. Preserve the original
        // +1, -1, +2, -2, +3 photo order even when videos are interleaved.
        var forward = cache.items[(index + 1)...].makeIterator()
        var backward = cache.items[..<index].reversed().makeIterator()
        var neighborURLs: [URL] = []
        for distance in 1...3 {
            while let item = forward.next() {
                if item.kind == .photo { neighborURLs.append(item.url); break }
            }
            if distance < 3 {
                while let item = backward.next() {
                    if item.kind == .photo { neighborURLs.append(item.url); break }
                }
            }
        }
        guard !neighborURLs.isEmpty else { return }

        activeWarmTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            for neighbor in neighborURLs {
                if Task.isCancelled { return }
                if CloudHydrationState.state(for: neighbor) == .notDownloaded { continue }
                if self.recentDecodedPhotos[neighbor] != nil { continue }
                if let decoded = try? await self.photoPrefetcher.image(for: neighbor, frameIndex: 0) {
                    if Task.isCancelled { return }
                    self.cacheDecodedPhoto(decoded, for: neighbor)
                }
            }
        }
    }

    func selectPhoto(at index: Int, frameIndex: Int = 0) {
        guard index >= 0 && index < photoURLs.count else { return }
        openPhoto(url: photoURLs[index], frameIndex: frameIndex)
    }

    func openPhoto(url: URL, frameIndex: Int = 0) {
        activeDecodeTask?.cancel()
        let targetURL = url.standardizedFileURL
        activePhotoURL = targetURL
        currentPhotoIndex = photoURLs.firstIndex(of: targetURL)
        currentFrameIndex = frameIndex
        currentTransform = .identity
        lastErrorMessage = nil

        // Fast path: render already-decoded neighbor synchronously on the exact same frame.
        if frameIndex == 0, let cached = recentDecodedPhotos[targetURL] {
            applyDecodedPhoto(cached, for: targetURL)
            warmNeighbors(for: targetURL)
            return
        }

        // Do not expose a previous (possibly protected) image under the new filename.
        rawCurrentImage = nil
        currentImage = nil
        currentMetadata = nil
        isDecodingPhoto = true
        activeWarmTask?.cancel()

        activeDecodeTask = Task { [weak self] in
            guard let self else { return }
            await self.photoPrefetcher.cancelPrefetch()
            do {
                let decoded = try await self.photoPrefetcher.image(for: targetURL, frameIndex: frameIndex)
                guard !Task.isCancelled else { return }
                if frameIndex == 0 {
                    self.cacheDecodedPhoto(decoded, for: targetURL)
                }
                self.applyDecodedPhoto(decoded, for: targetURL)
                if frameIndex == 0 {
                    self.warmNeighbors(for: targetURL)
                }
            } catch {
                guard !Task.isCancelled else { return }
                AuroraLogger.fileAccess.error("Photo decode failed for \(targetURL.path, privacy: .private): \(error.localizedDescription, privacy: .private)")
                self.currentImage = nil
                self.currentMetadata = nil
                self.lastErrorMessage = error.localizedDescription
                self.isDecodingPhoto = false
            }
        }
    }

    func selectFrame(at frameIndex: Int) {
        guard let url = activePhotoURL, let meta = currentMetadata else { return }
        guard frameIndex >= 0 && frameIndex < meta.frameCount else { return }
        openPhoto(url: url, frameIndex: frameIndex)
    }

    func stepMedia(by delta: Int) {
        let queue = activeQueueItems
        guard !queue.isEmpty else { return }
        guard let currentQueueIndex else { return }
        let nextIndex = currentQueueIndex + delta
        guard nextIndex >= 0 && nextIndex < queue.count else { return }
        openMediaItem(queue[nextIndex])
    }

    func stepPhoto(by delta: Int) {
        stepMedia(by: delta)
    }

    func rotateLeft() {
        currentTransform.rotateLeft()
    }

    func rotateRight() {
        currentTransform.rotateRight()
    }

    func toggleFlipHorizontal() {
        currentTransform.toggleFlipHorizontal()
    }

    func toggleFlipVertical() {
        currentTransform.toggleFlipVertical()
    }

    func resetPhotoTransform() {
        currentTransform.reset()
    }

    func exportCurrentPhoto(format: ImageExportFormat, quality: Double) {
        guard let sourceURL = activePhotoURL else { return }
        let baseName = sourceURL.deletingPathExtension().lastPathComponent

        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [format.utType]
        savePanel.nameFieldStringValue = "\(baseName)_exported.\(format.fileExtension)"
        savePanel.canCreateDirectories = true

        guard savePanel.runModal() == .OK, let destinationURL = savePanel.url else { return }

        let activeTransform = currentTransform
        let frameIdx = currentFrameIndex
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try ImageDecoder.exportImage(
                        from: sourceURL,
                        to: destinationURL,
                        format: format,
                        transform: activeTransform,
                        quality: quality,
                        frameIndex: frameIdx
                    )
                }.value
            } catch {
                self?.lastErrorMessage = error.localizedDescription
            }
        }
    }
}
