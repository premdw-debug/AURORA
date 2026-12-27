//
//  AppContainer+VideoPlayer.swift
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
    // MARK: - Phase 3 Video Player

    func openVideosFromPanel() {
        lastErrorMessage = nil
        isVideoImporterPresented = true
    }

    func openSubtitleFromPanel() {
        lastErrorMessage = nil
        isSubtitleImporterPresented = true
    }

    func handleImportedVideos(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(rawURLs):
            let urls = rawURLs
                .map(\.standardizedFileURL)
                .filter(VideoFormatRegistry.isSupportedVideoURL)

            guard !urls.isEmpty else {
                lastErrorMessage = String(localized: "video.error.unsupported_selection", bundle: .main)
                return
            }

            openAdHocMediaURLs(urls)
        case let .failure(error):
            AuroraLogger.fileAccess.error("Video picker failed: \(error.localizedDescription, privacy: .private)")
            lastErrorMessage = error.localizedDescription
        }
    }

    func handleImportedSubtitle(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(rawURLs):
            guard let firstURL = rawURLs.first?.standardizedFileURL else { return }
            Task { [weak self] in
                guard let self, let engine = self.videoEngine else { return }
                if await self.leaseManager.acquire(firstURL) {
                    self.activeSubtitleScopeURLs.append(firstURL)
                }
                do {
                    try engine.addExternalSubtitle(url: firstURL)
                } catch {
                    self.lastErrorMessage = error.localizedDescription
                }
            }
        case let .failure(error):
            lastErrorMessage = error.localizedDescription
        }
    }

    func openVideos(in folder: IndexedFolderRecord) {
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
                    Self.discoverVideoURLs(in: rootURL)
                }.value

                if discovered.isEmpty {
                    self.videoURLs = []
                    self.activeVideoURL = nil
                    self.currentVideoIndex = nil
                    self.videoEngine?.stop()
                    self.lastErrorMessage = String(localized: "video.error.no_videos_in_folder", bundle: .main)
                } else {
                    if let folderID = folder.id {
                        self.persistLastVideoFolder(folderID: folderID, index: 0)
                    }
                    self.lastErrorMessage = nil
                    self.videoURLs = discovered
                    self.selectVideo(at: 0)
                }
                // Last, so leaving an open viewer pauses the newly loaded video.
                self.selectedDestination = .videos
            } catch {
                self.lastErrorMessage = error.localizedDescription
            }
        }
    }

    private func warmAdjacentVideos(for targetURL: URL) {
        activeVideoWarmTask?.cancel()
        guard !limitPreloading else { return }

        // Uses the cached URL index and looks only at nearby items, not the whole queue.
        let cache = resolvedVisibleMediaCache()
        var neighbors: [URL] = []
        if let index = cache.indexByURL[targetURL] {
            let after = cache.items[(index + 1)...].lazy.filter { $0.kind == .video }.prefix(2).map(\.url)
            let before = cache.items[..<index].reversed().lazy.filter { $0.kind == .video }.prefix(1).map(\.url)
            let next = Array(after)
            neighbors = Array(next.prefix(1)) + Array(before) + Array(next.dropFirst())
        } else if let index = videoURLs.firstIndex(of: targetURL) {
            neighbors = [1, -1, 2].compactMap { videoURLs.indices.contains(index + $0) ? videoURLs[index + $0] : nil }
        }
        neighbors = neighbors.filter(\.isFileURL)
        guard !neighbors.isEmpty else { return }

        activeVideoWarmTask = Task.detached(priority: .utility) {
            // Let the current video open first; rapid stepping cancels this before any disk read.
            try? await Task.sleep(for: .milliseconds(400))
            let chunkBytes = 2 * 1024 * 1024
            for url in neighbors {
                if Task.isCancelled { return }
                guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
                _ = try? handle.read(upToCount: chunkBytes)
                try? handle.close()
            }
        }
    }

    func selectVideo(at index: Int, autoPlay: Bool = true) {
        guard index >= 0 && index < videoURLs.count else { return }
        openVideo(url: videoURLs[index], autoPlay: autoPlay)
    }

    func openVideo(url: URL, autoPlay: Bool = true) {
        guard let engine = ensureVideoEngine() else { return }

        let targetURL = url.standardizedFileURL
        if let previousURL = activeVideoURL, previousURL != targetURL {
            saveVideoResumeIfPublic(previousURL)
        }
        activeVideoURL = targetURL
        currentVideoIndex = videoURLs.firstIndex(of: targetURL)
        if let idx = currentVideoIndex {
            UserDefaults.standard.set(idx, forKey: Self.lastVideoIndexKey)
        }
        if lastErrorMessage != nil { lastErrorMessage = nil }

        do {
            // mpv opens directly at the saved position: no frame 0, no second seek.
            try engine.load(url: targetURL, autoPlay: autoPlay,
                            startAt: VideoResumeStore.shared.position(for: targetURL))
            if isMiniPlayerPresented, let title = videoSnapshot.metadata?.fileName {
                miniPlayerController.updateTitle(title)
            }
            warmAdjacentVideos(for: targetURL)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func stepVideo(by delta: Int) {
        stepMedia(by: delta)
    }

    func toggleMiniPlayer() {
        if isMiniPlayerPresented {
            miniPlayerController.close()
            isMiniPlayerPresented = false
        } else if let engine = videoEngine {
            isMiniPlayerPresented = true
            miniPlayerController.show(engine: engine) { [weak self] in
                self?.isMiniPlayerPresented = false
            }
        }
    }

    func shutdown() {
        searchTask?.cancel()
        discovery.task?.cancel()
        for task in activeIndexTasks.values {
            task.cancel()
        }
        activeIndexTasks.removeAll()
        pendingRescanFolderIDs.removeAll()
        pendingRescanRootURLs.removeAll()
        if let service = indexingService {
            Task { await service.stopAllWatchers() }
        }
        miniPlayerController.close()
        isMiniPlayerPresented = false
        webStreamMiniPlayerController.close()
        isWebStreamMiniPlayerPresented = false
        if let url = activeVideoURL {
            saveVideoResumeIfPublic(url)
        }
        VideoResumeStore.shared.flush()
        videoEnginePrewarmTask?.cancel()
        streamRecorder.stopNativeNow()
        videoEngine?.teardown()
        videoEngine = nil
    }

    /// Pays mpv's start-up cost while idle, only for libraries that contain videos,
    /// and well after launch so the first frame of the app is not delayed.
    func scheduleVideoEnginePrewarm() {
        guard videoEngine == nil, videoEnginePrewarmTask == nil, !videoURLs.isEmpty else { return }
        videoEnginePrewarmTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, let self, self.videoEngine == nil else { return }
            _ = VideoResumeStore.shared
            // A failure here stays silent; the real open reports it.
            let previousError = self.lastErrorMessage
            if self.ensureVideoEngine() == nil { self.lastErrorMessage = previousError }
        }
    }

    func ensureVideoEngine() -> LibMPVEngine? {
        if let existing = videoEngine {
            return existing
        }
        do {
            let engine = try LibMPVEngine(hwdec: "auto-safe")
            if UserDefaults.standard.data(forKey: SubtitleAppearance.key) != nil {
                _ = SubtitleAppearance.read().apply(to: engine)
            }
            engine.onSnapshotUpdate = { [weak self] snapshot in
                guard let self else { return }
                if self.videoSnapshot != snapshot {
                    self.videoSnapshot = snapshot
                }
                if self.isMiniPlayerPresented, let name = snapshot.metadata?.fileName {
                    self.miniPlayerController.updateTitle(name)
                }
            }
            self.videoEngine = engine
            return engine
        } catch {
            AuroraLogger.fileAccess.error("Failed to initialize LibMPVEngine: \(error.localizedDescription, privacy: .private)")
            lastErrorMessage = error.localizedDescription
            return nil
        }
    }
}
