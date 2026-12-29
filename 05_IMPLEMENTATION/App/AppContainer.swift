//
//  AppContainer.swift
//  AURORA
//
//  Phase 1.3–4.0 — Dependency container wiring AuroraDatabase, AuroraIndexing, FileAccessService,
//  MediaImageEngine, and MediaVideoEngine with live FTS5 search, sorting, favorites & FSEvents.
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
import Network
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Option A: Live internet reachability for cloud (File Provider) folders.
/// Defaults to `true` until NWPathMonitor delivers its first update so launch never flashes offline.
@Observable
final class ConnectivityMonitor: @unchecked Sendable {
    static let shared = ConnectivityMonitor()

    @MainActor private(set) var isNetworkAvailable: Bool = true

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private let queue = DispatchQueue(label: "local.aurora.connectivity")
    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var _isOnline = true

    var isOnlineSnapshot: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isOnline
    }

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            guard let self else { return }
            self.lock.lock()
            self._isOnline = satisfied
            self.lock.unlock()
            Task { @MainActor [weak self] in
                guard let self, self.isNetworkAvailable != satisfied else { return }
                self.isNetworkAvailable = satisfied
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}

/// Main-actor application container wiring database, indexing, file access, photo viewer, and video player services.
@MainActor
@Observable
final class AppContainer {
    var selectedDestination: SidebarDestination = .home {
        didSet {
            guard oldValue != selectedDestination else { return }
            // A multi-selection never carries over to another section.
            if selectedGridItemURLs.count > 1 { collapseSelection() }
            // Done here rather than in a view's `onChange`, which ran after a first render
            // and forced the new section to be filtered, grouped and laid out twice.
            if activeMediaKind != nil { returnToGrid() }
            // Keep the folder filter when landing on All Media, so `openMedia(in:)` can browse one folder.
            // `clearOrganizationFilters()` also resets the folder filter.
            if selectedDestination != .allMedia { clearOrganizationFilters() }
        }
    }
    var activeMediaKind: MediaKind? {
        didSet {
            let isViewing = activeMediaKind != nil
            if !isViewing && isViewerExpanded {
                isViewerExpanded = false
            }
        }
    }
    /// In-app theater/full-screen state for the photo/video viewer (fills the AURORA window without macOS Full Screen).
    var isViewerExpanded: Bool = false {
        didSet {
            guard isViewerExpanded != oldValue else { return }
            if isViewerExpanded && isInspectorPresented {
                isInspectorPresented = false
            }
        }
    }
    func toggleViewerExpanded() {
        isViewerExpanded.toggle()
    }

    var isShowingMediaGrid: Bool {
        get { activeMediaKind == nil }
        set { if newValue { activeMediaKind = nil } }
    }
    /// The primary item. Assigning it directly replaces any multi-selection.
    var selectedGridItemURL: URL? {
        didSet {
            guard !isApplyingSelection else { return }
            let key = selectedGridItemURL?.standardizedFileURL
            selectedGridItemURLs = key.map { [$0] } ?? []
            selectionAnchorURL = key
        }
    }
    var selectedGridItemURLs: Set<URL> = []
    var selectionAnchorURL: URL?
    @ObservationIgnored private var isApplyingSelection = false
    @ObservationIgnored private var selectionCache: (revision: Int, urls: Set<URL>, snapshot: SelectionSnapshot)?

    var itemsToTrash: [MediaLibraryItem] = []
    var isBatchTrashConfirmPresented = false
    var itemsToPermanentlyDelete: [MediaLibraryItem] = []
    var isBatchPermanentDeleteConfirmPresented = false
    /// Bumped by Settings so menus re-read `shortcutStore`, which is not observable.
    var shortcutRevision = 0

    var isInspectorPresented: Bool = false

    /// Home is a launcher/overview canvas with nothing to inspect.
    var isHomeSurfaceActive: Bool {
        activeMediaKind == nil && selectedDestination == .home
    }

    /// Contexts where toggling the Inspector (toolbar button and menu shortcut) is valid.
    var canToggleInspector: Bool {
        guard !isHomeSurfaceActive, activeMediaKind != .webStream else { return false }
        let destination = selectedDestination
        return !destination.isProtectedVault || isVaultSectionUnlocked(destination)
    }
    var isUnifiedImporterPresented: Bool = false
    var isOpenURLSheetPresented: Bool = false
    var openURLInput: String = ""
    var isWebConnectSheetPresented: Bool = false
    var webConnectURLInput: String = ""
    var webStream: WebStreamSession?
    let streamRecorder = StreamRecorder()

    var isWebStreamMiniPlayerPresented: Bool = false
    @ObservationIgnored let webStreamMiniPlayerController = WebStreamMiniPlayerController()

    func toggleWebStreamMiniPlayer() {
        if isWebStreamMiniPlayerPresented {
            webStreamMiniPlayerController.close()
            isWebStreamMiniPlayerPresented = false
            if webStream != nil {
                activeMediaKind = .webStream
            }
        } else if let session = webStream {
            isWebStreamMiniPlayerPresented = true
            webStreamMiniPlayerController.show(session: session) { [weak self] in
                guard let self else { return }
                self.isWebStreamMiniPlayerPresented = false
                if self.webStream != nil {
                    self.activeMediaKind = .webStream
                }
            }
            if activeMediaKind == .webStream {
                activeMediaKind = nil
            }
        }
    }

    func closeWebStream() {
        if streamRecorder.isRecording {
            Task { await streamRecorder.stop() }
        }
        webStreamMiniPlayerController.close()
        isWebStreamMiniPlayerPresented = false
        webStream?.close()
        webStream = nil
        activeMediaKind = nil
    }
    var isFolderImporterPresented: Bool = false
    var isPhotoImporterPresented: Bool = false
    var isVideoImporterPresented: Bool = false
    var isSubtitleImporterPresented: Bool = false
    var indexedFolders: [IndexedFolderRecord] = [] {
        didSet { foldersVersion &+= 1 }
    }
    var lastErrorMessage: String?
    var databaseFallbackError: String?
    var isDatabaseFallbackAlertPresented: Bool = false
    var availableBackupURLs: [URL] = []
    var isUsingInMemoryDatabase: Bool { databaseFallbackError != nil }
    private var catalogDBURL: URL?
    private var catalogBackupDirectory: URL?

    // Phase 5 — Organization, Smart Collections, Tags & Non-Destructive Editing
    var collections: [CollectionRecord] = []
    var tags: [TagRecord] = []
    var selectedCollectionID: Int64?
    var reviewFlags: [Int64: ReviewFlag] = [:] {
        didSet { mediaCacheVersion &+= 1 }
    }
    var selectedSmartCollection: SmartCollectionKind?
    var selectedTagName: String?
    var isCreateCollectionSheetPresented: Bool = false
    var collectionToRename: CollectionRecord?
    var itemToRename: MediaLibraryItem?
    var itemToTrash: MediaLibraryItem?
    var isTrashConfirmPresented: Bool = false
    var isEmptyRecentlyDeletedConfirmPresented: Bool = false
    var isChangeVaultPasswordPresented: Bool = false
    let vaultAuth = VaultAuthService()
    var unlockedVaultSections: Set<SidebarDestination> = [] {
        didSet { mediaCacheVersion &+= 1 }
    }

    func isVaultSectionUnlocked(_ destination: SidebarDestination) -> Bool {
        unlockedVaultSections.contains(destination)
    }

    var isAnyVaultSectionUnlocked: Bool {
        !unlockedVaultSections.isEmpty
    }
    var isAdjustmentsPanelPresented: Bool = false
    var currentEditRecipe: EditRecipe = .identity
    private var editRecipeCache: [URL: EditRecipe] = [:]
    var rawCurrentImage: CGImage?
    var collectionMemberURLs: Set<URL>? {
        didSet { if collectionMemberURLs != oldValue { orgFilterVersion &+= 1 } }
    }
    var tagMemberURLs: Set<URL>? {
        didSet { if tagMemberURLs != oldValue { orgFilterVersion &+= 1 } }
    }
    var tagInputText: String = ""

    // Phase 6 — Advanced Capabilities (Duplicates, Batch Ops, Contact Sheet, Slideshow, Shortcuts, HDR Probe)
    var isDuplicateFinderPresented: Bool = false
    var isBatchRenamePresented: Bool = false
    var isBatchConvertPresented: Bool = false
    var isContactSheetPresented: Bool = false
    var isCommandPalettePresented: Bool = false
    var isSlideshowActive: Bool = false
    var slideshowIntervalSeconds: Double = 3.0
    var slideshowLoop: Bool = true
    var slideshowTransition: SlideshowTransition = .crossfade
    let shortcutStore = ShortcutStore()
    var hdrCapability: HDRCapabilityInfo = HDRCapabilityInfo.current()

    var currentPhotoIsRAW: Bool {
        guard let url = activePhotoURL else { return false }
        return ImageAdjustmentEngine.isRAWURL(url)
    }

    // Phase 4 — Library, Indexing, FTS5 Search & Sorting
    var selectedFolderFilterID: Int64?
    var indexingProgress: IndexingProgress?
    var isIndexing: Bool { indexingProgress != nil }
    var librarySortOrder: MediaSortOrder = .nameAsc {
        didSet { rebuildMediaItemsCache() }
    }
    var grouping = LibraryGrouping(rawValue: UserDefaults.standard.string(forKey: "aurora.group") ?? "") ?? .folders {
        didSet { UserDefaults.standard.set(grouping.rawValue, forKey: "aurora.group") }
    }
    var useCaptureDate = UserDefaults.standard.bool(forKey: "aurora.captureDate") {
        didSet { UserDefaults.standard.set(useCaptureDate, forKey: "aurora.captureDate") }
    }
    private(set) var searchQuery = ""
    private var appliedSearchQuery = ""
    private(set) var isSearching = false
    @ObservationIgnored var searchTask: Task<Void, Never>?
    var searchFocusTrigger: Int = 0

    func requestSearchFocus() {
        let destination = selectedDestination
        guard !destination.isProtectedVault || isVaultSectionUnlocked(destination) else { return }
        if destination == .home && allMediaItems.isEmpty && indexedFolders.isEmpty && searchQuery.isEmpty {
            return
        }
        if activeMediaKind != nil {
            returnToGrid()
        }
        searchFocusTrigger &+= 1
    }
    private var ftsMatchedURLs: Set<URL>? {
        didSet { ftsVersion &+= 1 }
    }
    var mediaRecordsByURL: [URL: MediaItemRecord] = [:]
    private var folderIDByURL: [URL: Int64] = [:]

    // Deliberately observed: on a cache hit these are the only reads that tie a view to the library.
    private var mediaCacheVersion: Int = 0
    private var orgFilterVersion: Int = 0
    private var foldersVersion: Int = 0
    private var ftsVersion: Int = 0

    struct VisibleMediaCacheKey: Equatable {
        let destination: SidebarDestination
        let collectionID: Int64?
        let smartCollection: SmartCollectionKind?
        let tagName: String?
        let folderFilterID: Int64?
        let searchQuery: String
        let mediaCacheVersion: Int
        let orgFilterVersion: Int
        let foldersVersion: Int
        let ftsVersion: Int
        /// The "Recent" cutoff moves with the clock, so its results expire each minute.
        let grouping: LibraryGrouping
        let useCaptureDate: Bool
        let recentMinute: Int
    }

    struct VisibleMediaCacheEntry {
        let key: VisibleMediaCacheKey
        /// Unique per computation; a cheap stand-in for comparing whole item arrays.
        let revision: Int
        let sections: [MediaFolderSection]
        let items: [MediaLibraryItem]
        let indexByURL: [URL: Int]
        let summary: LibrarySummary
    }

    /// One entry per destination, so returning to a section costs a dictionary lookup.
    @ObservationIgnored private var visibleMediaCache: [SidebarDestination: VisibleMediaCacheEntry] = [:]
    @ObservationIgnored private var visibleRevisionCounter = 0
    /// Lets a re-mounted grid lay out at its real width on the first pass.
    @ObservationIgnored var lastLibraryWidth: CGFloat = 800

    /// Indexed item count per folder, computed when the library changes instead of on every render.
    private(set) var folderItemCounts: [Int64?: Int] = [:]

    var allMediaItems: [MediaLibraryItem] = [] {
        didSet { mediaCacheVersion &+= 1 }
    }
    private(set) var photoMediaItems: [MediaLibraryItem] = []
    private(set) var videoMediaItems: [MediaLibraryItem] = []
    private(set) var favoriteMediaItems: [MediaLibraryItem] = []
    private(set) var recentMediaItems: [MediaLibraryItem] = []
    var recentlyPlayedMediaItems: [MediaLibraryItem] = []
    private(set) var hiddenMediaItems: [MediaLibraryItem] = []
    var recentlyDeletedMediaItems: [MediaLibraryItem] = []
    var openedMediaItems: [MediaLibraryItem] = [] {
        didSet { mediaCacheVersion &+= 1 }
    }

    func resolvedVisibleMediaCache() -> VisibleMediaCacheEntry {
        let key = VisibleMediaCacheKey(
            destination: selectedDestination,
            collectionID: selectedCollectionID,
            smartCollection: selectedSmartCollection,
            tagName: selectedTagName,
            folderFilterID: selectedFolderFilterID,
            searchQuery: appliedSearchQuery,
            mediaCacheVersion: mediaCacheVersion,
            orgFilterVersion: orgFilterVersion,
            foldersVersion: foldersVersion,
            ftsVersion: ftsVersion,
            grouping: grouping, useCaptureDate: useCaptureDate,
            recentMinute: selectedSmartCollection == .recent ? Int(Date().timeIntervalSince1970 / 60) : 0
        )
        if let cached = visibleMediaCache[key.destination], cached.key == key {
            return cached
        }

        let sections = computeVisibleMediaSections()
        let items = sections.flatMap(\.items)
        var indexByURL: [URL: Int] = [:]
        indexByURL.reserveCapacity(items.count)
        // `MediaLibraryItem.url` is standardized at init; doing it again here cost time per item.
        for (idx, item) in items.enumerated() where indexByURL[item.url] == nil {
            indexByURL[item.url] = idx
        }
        visibleRevisionCounter &+= 1
        let entry = VisibleMediaCacheEntry(
            key: key,
            revision: visibleRevisionCounter,
            sections: sections,
            items: items,
            indexByURL: indexByURL,
            summary: LibrarySummary(items)
        )
        visibleMediaCache[key.destination] = entry
        return entry
    }

    /// Grouped media sections in the exact order folders were added (memoized until inputs change).
    var visibleMediaSections: [MediaFolderSection] {
        resolvedVisibleMediaCache().sections
    }

    private func computeVisibleMediaSections() -> [MediaFolderSection] {
        let base: [MediaLibraryItem]
        switch selectedDestination {
        case .photos:
            base = photoMediaItems
        case .videos:
            base = videoMediaItems
        case .openedFiles:
            base = openedMediaItems
        case .favorites:
            base = favoriteMediaItems
        case .hidden:
            base = isVaultSectionUnlocked(.hidden) ? hiddenMediaItems : []
        case .recentlyDeleted:
            base = isVaultSectionUnlocked(.recentlyDeleted) ? recentlyDeletedMediaItems : []
        case .allMedia, .home:
            base = allMediaItems
        }

        let filteredByOrg: [MediaLibraryItem]
        if selectedCollectionID != nil, let memberURLs = collectionMemberURLs {
            filteredByOrg = base.filter { memberURLs.contains($0.url) }
        } else if let selectedTagName, !selectedTagName.isEmpty, let memberURLs = tagMemberURLs {
            filteredByOrg = base.filter { memberURLs.contains($0.url) }
        } else if let smart = selectedSmartCollection {
            let cutoff = Date().addingTimeInterval(-7 * 24 * 60 * 60)
            switch smart {
            case .picks, .rejected:
                let flag: ReviewFlag = smart == .picks ? .pick : .reject
                filteredByOrg = base.filter { item in
                    guard let id = item.mediaID else { return false }
                    return reviewFlags[id] == flag
                }
            case .topRated:
                filteredByOrg = base.filter { $0.rating >= 4 }
            case .recent:
                filteredByOrg = base.filter { ($0.modifiedAt ?? .distantPast) >= cutoff }
            }
        } else {
            filteredByOrg = base
        }

        let filteredByFolder: [MediaLibraryItem]
        if let selectedFolderFilterID {
            filteredByFolder = filteredByOrg.filter { $0.folderID == selectedFolderFilterID }
        } else {
            filteredByFolder = filteredByOrg
        }

        let filtered: [MediaLibraryItem]
        let trimmed = appliedSearchQuery
        if trimmed.isEmpty {
            filtered = filteredByFolder
        } else if let ftsMatchedURLs {
            let ftsHits = filteredByFolder.filter { ftsMatchedURLs.contains($0.url) }
            filtered = ftsHits.isEmpty
                ? filteredByFolder.filter { $0.fileName.localizedCaseInsensitiveContains(trimmed) }
                : ftsHits
        } else {
            filtered = filteredByFolder.filter { $0.fileName.localizedCaseInsensitiveContains(trimmed) }
        }

        if grouping != .folders {
            return grouping.sections(filtered, useCaptureDate: useCaptureDate)
        }

        // Group items by their actual containing directory so nested subfolders
        // inside a large indexed parent folder stay cleanly separated in order.
        let foldersByID = Dictionary(
            uniqueKeysWithValues: indexedFolders.compactMap { folder -> (Int64, IndexedFolderRecord)? in
                guard let id = folder.id else { return nil }
                return (id, folder)
            }
        )

        let indexedOrderByID = Dictionary(
            uniqueKeysWithValues: indexedFolders.enumerated().compactMap { idx, folder -> (Int64, Int)? in
                guard let id = folder.id else { return nil }
                return (id, idx)
            }
        )

        struct DirectoryGroup {
            let directoryPath: String
            let rootFolderID: Int64?
            let rootOrderIndex: Int
            let displayName: String
            let displayPath: String?
            let relativeSortKey: String
            var items: [MediaLibraryItem]
        }

        var groupsByDir: [String: DirectoryGroup] = [:]
        for item in filtered {
            let directoryPath = item.directoryPath
            // Appending through the subscript mutates in place, without copying the group's array.
            if groupsByDir[directoryPath]?.items.append(item) != nil { continue }
            let dirURL = URL(fileURLWithPath: directoryPath, isDirectory: true)

            let rootID = item.folderID
            let rootOrder = rootID.flatMap { indexedOrderByID[$0] } ?? Int.max
            let folderName = dirURL.lastPathComponent.isEmpty ? dirURL.path : dirURL.lastPathComponent

            var displayPath: String? = directoryPath
            var relativeSortKey = folderName

            if let rootID, let rootFolder = foldersByID[rootID] {
                let rootPath = URL(fileURLWithPath: rootFolder.canonicalPath).standardizedFileURL.path
                let dirPath = directoryPath
                if dirPath == rootPath {
                    displayPath = rootFolder.displayName
                    relativeSortKey = ""
                } else if dirPath.hasPrefix(rootPath + "/") {
                    let rel = String(dirPath.dropFirst(rootPath.count + 1))
                    displayPath = "\(rootFolder.displayName) / \(rel.replacingOccurrences(of: "/", with: " / "))"
                    relativeSortKey = rel
                } else {
                    displayPath = rootFolder.canonicalPath
                }
            }

            groupsByDir[directoryPath] = DirectoryGroup(
                directoryPath: directoryPath,
                rootFolderID: rootID,
                rootOrderIndex: rootOrder,
                displayName: folderName,
                displayPath: displayPath,
                relativeSortKey: relativeSortKey,
                items: [item]
            )
        }

        let sortedGroups = groupsByDir.values.sorted { lhs, rhs in
            if lhs.rootOrderIndex != rhs.rootOrderIndex {
                return lhs.rootOrderIndex < rhs.rootOrderIndex
            }
            if lhs.relativeSortKey.isEmpty != rhs.relativeSortKey.isEmpty {
                return lhs.relativeSortKey.isEmpty
            }
            return lhs.relativeSortKey.localizedStandardCompare(rhs.relativeSortKey) == .orderedAscending
        }

        return sortedGroups.map { group in
            MediaFolderSection(
                id: "dir-\(group.directoryPath)",
                folderID: group.rootFolderID,
                folderName: group.displayName,
                folderPath: group.displayPath,
                items: group.items
            )
        }
    }

    var visibleMediaItems: [MediaLibraryItem] {
        resolvedVisibleMediaCache().items
    }

    var visibleContentRevision: Int { resolvedVisibleMediaCache().revision }

    var visibleSummary: LibrarySummary { resolvedVisibleMediaCache().summary }

    /// Constant-time lookup of a visible item (the toolbar and status bar read this several times).
    func visibleItem(for url: URL) -> MediaLibraryItem? {
        let entry = resolvedVisibleMediaCache()
        return entry.indexByURL[url].map { entry.items[$0] }
    }

    /// True exactly when the detail column shows `MediaGridView`.
    var showsMediaGrid: Bool {
        let destination = selectedDestination
        guard activeMediaKind != .photo,
              activeMediaKind != .video,
              !(activeMediaKind == .webStream && webStream != nil),
              !(destination.isProtectedVault && !isVaultSectionUnlocked(destination)),
              destination != .home
        else { return false }
        return !visibleMediaItems.isEmpty || !searchQuery.isEmpty
            || selectedFolderFilterID != nil || selectedCollectionID != nil
            || selectedSmartCollection != nil || selectedTagName != nil
    }

    // MARK: Multi-selection

    struct SelectionSnapshot {
        var items: [MediaLibraryItem] = []
        var allFavorite = false
        var hasIndexed = false
        var totalBytes: Int64 = 0
    }

    /// Selected items that are currently visible, memoized because every tile's context menu reads it.
    var selection: SelectionSnapshot {
        let entry = resolvedVisibleMediaCache()
        let urls = selectedGridItemURLs
        if let cache = selectionCache, cache.revision == entry.revision, cache.urls == urls {
            return cache.snapshot
        }
        var snapshot = SelectionSnapshot()
        if !urls.isEmpty {
            // Look up each selected URL instead of scanning the library, keeping grid order.
            snapshot.items = urls.compactMap { entry.indexByURL[$0] }.sorted().map { entry.items[$0] }
            let indexed = snapshot.items.filter { $0.mediaID != nil }
            snapshot.hasIndexed = !indexed.isEmpty
            snapshot.allFavorite = !indexed.isEmpty && indexed.allSatisfy(\.isFavorite)
            snapshot.totalBytes = snapshot.items.reduce(0) { $0 + $1.fileSizeBytes }
        }
        selectionCache = (entry.revision, urls, snapshot)
        return snapshot
    }

    var selectedGridItems: [MediaLibraryItem] { selection.items }

    var targetItemsForBatchTools: [MediaLibraryItem] {
        let selected = selectedGridItems
        return selected.count > 1 ? selected : visibleMediaItems
    }

    private func applySelection(_ urls: Set<URL>, primary: URL?, anchor: URL?) {
        isApplyingSelection = true
        defer { isApplyingSelection = false }
        selectedGridItemURL = primary
        selectedGridItemURLs = urls
        selectionAnchorURL = anchor
    }

    func selectSingle(_ url: URL) {
        selectedGridItemURL = url.standardizedFileURL
    }

    func toggleSelection(_ url: URL) {
        let key = url.standardizedFileURL
        var urls = selectedGridItemURLs
        if urls.remove(key) != nil {
            var primary = selectedGridItemURL?.standardizedFileURL
            if primary == key || primary == nil {
                primary = visibleMediaItems.first { urls.contains($0.url) }?.url
            }
            applySelection(urls, primary: primary, anchor: primary)
        } else {
            urls.insert(key)
            applySelection(urls, primary: key, anchor: key)
        }
    }

    func selectRange(to url: URL, in items: [MediaLibraryItem]) {
        let key = url.standardizedFileURL
        guard let anchor = selectionAnchorURL,
              let start = items.firstIndex(where: { $0.url == anchor }),
              let end = items.firstIndex(where: { $0.url == key })
        else {
            selectSingle(key)
            return
        }
        let range = items[min(start, end)...max(start, end)]
        applySelection(Set(range.map(\.url)), primary: key, anchor: anchor)
    }

    func selectAllVisible() {
        let items = visibleMediaItems
        guard let first = items.first else { return }
        let primary = selectedGridItemURL ?? first.url
        applySelection(Set(items.map(\.url)), primary: primary, anchor: primary)
    }

    func collapseSelection() {
        let primary = selectedGridItemURL?.standardizedFileURL
        applySelection(primary.map { [$0] } ?? [], primary: primary, anchor: primary)
    }

    func clearSelection() {
        selectedGridItemURL = nil
    }

    /// Drops selected items that are no longer visible and keeps a valid primary item.
    func pruneSelectionToVisible() {
        let entry = resolvedVisibleMediaCache()
        let items = entry.items
        let kept = selectedGridItemURLs.filter { entry.indexByURL[$0] != nil }
        var primary = selectedGridItemURL?.standardizedFileURL
        if primary.map({ entry.indexByURL[$0] == nil }) ?? true {
            primary = items.first { kept.contains($0.url) }?.url ?? items.first?.url
        }
        let urls = kept.isEmpty ? Set(primary.map { [$0] } ?? []) : kept
        if urls == selectedGridItemURLs && primary == selectedGridItemURL { return }
        let anchor = selectionAnchorURL.flatMap { urls.contains($0) ? $0 : nil } ?? primary
        applySelection(urls, primary: primary, anchor: anchor)
    }

    private func deselect(_ removed: Set<URL>) {
        let urls = selectedGridItemURLs.subtracting(removed)
        var primary = selectedGridItemURL?.standardizedFileURL
        if primary.map({ removed.contains($0) }) ?? false {
            primary = visibleMediaItems.first { urls.contains($0.url) }?.url
        }
        applySelection(urls, primary: primary, anchor: primary)
    }

    // MARK: Batch actions

    /// Runs one database change per indexed item and returns the items that succeeded.
    private func performBatch(
        _ items: [MediaLibraryItem],
        failure: String,
        _ change: (AuroraDatabase, Int64, URL) throws -> Void
    ) -> [MediaLibraryItem] {
        guard let db = database else { return [] }
        var done: [MediaLibraryItem] = []
        var failed = 0
        var firstError: String?
        for item in items {
            let key = item.url.standardizedFileURL
            guard let mediaID = mediaRecordsByURL[key]?.id else { continue }
            do {
                try change(db, mediaID, key)
                done.append(item)
            } catch {
                failed += 1
                firstError = firstError ?? error.localizedDescription
            }
        }
        if let firstError {
            lastErrorMessage = "\(failure) (\(failed) item(s)): \(firstError)"
        } else if done.isEmpty && !items.isEmpty {
            lastErrorMessage = "\(failure): only indexed library items support this."
        }
        return done
    }

    /// Rebuilds once, drops the affected items from the selection and leaves the viewer if needed.
    private func finishRemoval(of items: [MediaLibraryItem]) {
        guard !items.isEmpty else { return }
        let removed = Set(items.map { $0.url.standardizedFileURL })
        if (activeMediaKind == .photo && activePhotoURL.map(removed.contains) == true)
            || (activeMediaKind == .video && activeVideoURL.map(removed.contains) == true) {
            returnToGrid()
        }
        deselect(removed)
    }

    func setFavorite(_ isFavorite: Bool, for items: [MediaLibraryItem]) {
        let done = performBatch(items, failure: "Could not update favorites") { db, mediaID, key in
            try db.setFavorite(mediaID: mediaID, isFavorite: isFavorite)
            storeFavorite(isFavorite, for: key)
        }
        if !done.isEmpty { rebuildMediaItemsCache() }
    }

    private func setVaultState(
        _ items: [MediaLibraryItem], hiddenAt: Date?, deletedAt: Date?, failure: String,
        _ change: (AuroraDatabase, Int64) throws -> Void
    ) {
        let cloudCount = items.filter { isCloudURL($0.url) }.count
        guard cloudCount == 0 else {
            lastErrorMessage = "\(failure): \(cloudCount) item(s) are in a cloud folder and can't be modified here."
            return
        }
        let done = performBatch(items, failure: failure) { db, mediaID, key in
            try change(db, mediaID)
            storeVaultFlags(for: key, hiddenAt: hiddenAt, deletedAt: deletedAt)
        }
        guard !done.isEmpty else { return }
        rebuildMediaItemsCache()
        finishRemoval(of: done)
    }

    func hideMediaItems(_ items: [MediaLibraryItem]) {
        let now = Date()
        setVaultState(items, hiddenAt: now, deletedAt: nil, failure: "Could not hide") {
            try $0.setHidden(mediaID: $1, hiddenAt: now)
        }
    }

    func unhideMediaItems(_ items: [MediaLibraryItem]) {
        setVaultState(items, hiddenAt: nil, deletedAt: nil, failure: "Could not unhide") {
            try $0.setHidden(mediaID: $1, hiddenAt: nil)
        }
    }

    func moveToRecentlyDeleted(_ items: [MediaLibraryItem]) {
        let now = Date()
        setVaultState(items, hiddenAt: nil, deletedAt: now, failure: "Could not move to Recently Deleted") {
            try $0.setDeleted(mediaID: $1, deletedAt: now)
        }
    }

    func restoreFromRecentlyDeleted(_ items: [MediaLibraryItem]) {
        setVaultState(items, hiddenAt: nil, deletedAt: nil, failure: "Could not restore") {
            try $0.setDeleted(mediaID: $1, deletedAt: nil)
        }
    }

    func permanentlyDeleteMediaItems(_ items: [MediaLibraryItem]) {
        guard isVaultSectionUnlocked(.recentlyDeleted), items.allSatisfy({ item in
            guard let record = mediaRecordsByURL[item.url] else { return false }
            return record.id == item.mediaID && record.deletedAt != nil
        }) else { return }
        let done = performBatch(items, failure: "Could not remove from library") { db, mediaID, key in
            try db.deleteMediaItem(id: mediaID)
            mediaRecordsByURL.removeValue(forKey: key)
        }
        guard !done.isEmpty else { return }
        let removed = Set(done.map { $0.url.standardizedFileURL })
        photoURLs.removeAll { removed.contains($0.standardizedFileURL) }
        videoURLs.removeAll { removed.contains($0.standardizedFileURL) }
        finishRemoval(of: done)
        reloadOrganizationMetadata()
    }

    func addMediaItems(_ items: [MediaLibraryItem], toCollection collectionID: Int64) {
        let done = performBatch(items, failure: "Could not add to collection") { db, mediaID, _ in
            try db.addMedia(mediaID, toCollection: collectionID)
        }
        if !done.isEmpty { reloadOrganizationMetadata() }
    }

    func addTag(_ rawName: String, toMediaItems items: [MediaLibraryItem]) {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let done = performBatch(items, failure: "Could not add tag") { db, mediaID, _ in
            try db.addTag(trimmed, toMedia: mediaID)
        }
        if !done.isEmpty {
            tagInputText = ""
            reloadOrganizationMetadata()
        }
    }

    func removeFromOpenedFiles(_ items: [MediaLibraryItem]) {
        let keys = Set(items.map { $0.url.standardizedFileURL })
        guard !keys.isEmpty else { return }
        let wasViewing = (activeMediaKind == .photo && activePhotoURL.map(keys.contains) == true)
            || (activeMediaKind == .video && activeVideoURL.map(keys.contains) == true)
        openedMediaItems.removeAll { keys.contains($0.url.standardizedFileURL) }

        let leased = activeFileScopeURLs.filter { keys.contains($0.standardizedFileURL) }
        if !leased.isEmpty {
            activeFileScopeURLs.removeAll { keys.contains($0.standardizedFileURL) }
            Task {
                for url in leased { await leaseManager.release(url) }
            }
        }
        if wasViewing { returnToGrid() }
        deselect(keys)

        if openedMediaItems.isEmpty && selectedDestination == .openedFiles {
            selectedDestination = allMediaItems.isEmpty ? .home : .allMedia
        }
    }

    var selectedGridItem: MediaLibraryItem? {
        guard let selectedGridItemURL else { return nil }
        return allMediaItems.first(where: { $0.url == selectedGridItemURL })
            ?? openedMediaItems.first(where: { $0.url == selectedGridItemURL })
    }

    // Phase 2 — Photo Viewer state
    var photoURLs: [URL] = [] {
        didSet { rebuildMediaItemsCache() }
    }
    var activePhotoURL: URL?
    var currentPhotoIndex: Int?
    var currentFrameIndex: Int = 0
    var currentImage: CGImage?
    var currentMetadata: ImageMetadata?
    var currentTransform: ImageOrientationTransform = .identity
    var isDecodingPhoto: Bool = false
    var openedPhotoCount: Int = 0

    // Phase 3 — Video Player state
    var videoURLs: [URL] = [] {
        didSet {
            rebuildMediaItemsCache()
            scheduleVideoEnginePrewarm()
        }
    }
    var activeVideoURL: URL?
    var currentVideoIndex: Int?
    var videoSnapshot: VideoPlaybackSnapshot = .empty
    var isMiniPlayerPresented: Bool = false
    var videoEngine: LibMPVEngine?
    var activeVideoWarmTask: Task<Void, Never>?
    @ObservationIgnored var videoEnginePrewarmTask: Task<Void, Never>?

    let discovery = DiscoveryJob()
    var database: AuroraDatabase?
    var indexingService: IndexingService?
    var sqliteVersion: String
    let leaseManager = SecurityScopeLease()
    let thumbnailService = ThumbnailService()
    @ObservationIgnored var photoPrefetcher = PhotoPrefetcher()
    var recentDecodedPhotos: [URL: DecodedImage] = [:]
    var recentDecodedOrder: [URL] = []
    let maxRecentDecodedPhotos = 12
    var activeWarmTask: Task<Void, Never>?

    let miniPlayerController = MiniPlayerWindowController()
    private var mountObserver: VolumeMountObserver?
    var activeDecodeTask: Task<Void, Never>?
    var activeFolderScopeURLs: [Int64: URL] = [:] {
        didSet { folderAccessGeneration &+= 1 }
    }
    /// Changes whenever folder access is granted or released, so blank thumbnails can retry.
    private(set) var folderAccessGeneration = 0
    var activeFileScopeURLs: [URL] = []
    var activeSubtitleScopeURLs: [URL] = []
    var activeIndexTasks: [Int64: Task<Void, Never>] = [:]
    var pendingRescanFolderIDs: Set<Int64> = []
    var pendingRescanRootURLs: [Int64: URL] = [:]
    private var libraryReloadGeneration: Int = 0
    private static let lastVideoBookmarksKey = "aurora.lastVideoBookmarks"
    static let lastVideoIndexKey = "aurora.lastVideoIndex"
    private static let lastVideoFolderIDKey = "aurora.lastVideoFolderID"

    var activeQueueItems: [MediaLibraryItem] {
        visibleMediaItems
    }

    var currentQueueIndex: Int? {
        guard let selectedGridItemURL else { return nil }
        return resolvedVisibleMediaCache().indexByURL[selectedGridItemURL.standardizedFileURL]
    }

    var canStepMediaBackward: Bool {
        guard let currentQueueIndex else { return false }
        return currentQueueIndex > 0
    }

    var canStepMediaForward: Bool {
        guard let currentQueueIndex else { return false }
        return currentQueueIndex + 1 < activeQueueItems.count
    }

    var canStepBackward: Bool { canStepMediaBackward }
    var canStepForward: Bool { canStepMediaForward }
    var canStepVideoBackward: Bool { canStepMediaBackward }
    var canStepVideoForward: Bool { canStepMediaForward }

    init() {
        let openResult = Self.openCatalogDatabase()
        self.database = openResult.database
        let connectivityMonitor = ConnectivityMonitor.shared
        self.indexingService = openResult.database.map {
            IndexingService(database: $0, networkStatusProvider: {
                connectivityMonitor.isOnlineSnapshot
            })
        }
        self.sqliteVersion = (try? openResult.database?.sqliteVersion()) ?? ""
        self.catalogDBURL = openResult.dbURL
        self.catalogBackupDirectory = openResult.backupDirectory
        self.availableBackupURLs = openResult.backups
        if let fallbackError = openResult.fallbackError {
            self.databaseFallbackError = fallbackError
            self.isDatabaseFallbackAlertPresented = true
        }

        if let db = openResult.database {
            _ = try? db.markInterruptedRuns()
            reloadFolders()
            reloadOrganizationMetadata()
            restoreBookmarksOnLaunch()
        }
        restoreLastVideosOnLaunch()

        self.mountObserver = VolumeMountObserver { [weak self] event in
            self?.handleVolumeEvent(event)
        }
    }

    @ObservationIgnored var collectionIDsCache: [Int64: Set<Int64>] = [:]

    // MARK: Non-Destructive Edit Recipe

    var undoRecipes: [EditRecipe] = []
    var redoRecipes: [EditRecipe] = []
    var copiedRecipe: EditRecipe?
    private var lastEditAt = Date.distantPast

    func copyRecipe() { copiedRecipe = currentEditRecipe }

    func restoreEdit(redo: Bool) {
        if redo {
            guard let next = redoRecipes.popLast() else { return }
            undoRecipes.append(currentEditRecipe)
            currentEditRecipe = next
        } else {
            guard let previous = undoRecipes.popLast() else { return }
            redoRecipes.append(currentEditRecipe)
            currentEditRecipe = previous
        }
        lastEditAt = .distantPast
        renderRecipe()
    }

    func loadEditRecipe(for url: URL) {
        undoRecipes.removeAll()
        redoRecipes.removeAll()
        lastEditAt = .distantPast
        let key = url.standardizedFileURL
        if let cached = editRecipeCache[key] {
            currentEditRecipe = cached
            return
        }
        guard let db = database,
              let mediaID = mediaRecordsByURL[key]?.id,
              let json = try? db.fetchEditRecipe(mediaID: mediaID),
              let decoded = EditRecipe.decoded(from: json)
        else {
            editRecipeCache[key] = .identity
            currentEditRecipe = .identity
            return
        }
        editRecipeCache[key] = decoded
        currentEditRecipe = decoded
    }

    func updateEditRecipe(_ mutate: (inout EditRecipe) -> Void) {
        let previous = currentEditRecipe
        mutate(&currentEditRecipe)
        guard currentEditRecipe != previous else { return }
        // Coalesce continuous slider samples into a single undo step.
        let now = Date()
        if now.timeIntervalSince(lastEditAt) > 0.35 || undoRecipes.isEmpty {
            undoRecipes.append(previous)
            if undoRecipes.count > 50 { undoRecipes.removeFirst() }
        }
        lastEditAt = now
        redoRecipes.removeAll()
        renderRecipe()
    }

    private func renderRecipe() {
        guard let raw = rawCurrentImage else { return }
        if currentEditRecipe.isIdentity {
            currentImage = raw
        } else if let url = activePhotoURL, currentEditRecipe.hasRAWAdjustments {
            currentImage = ImageAdjustmentEngine.applyRAW(recipe: currentEditRecipe, url: url, fallback: raw)
        } else {
            currentImage = ImageAdjustmentEngine.apply(recipe: currentEditRecipe, to: raw)
        }
    }

    func applyCropAspectPreset(_ ratio: Double?) {
        guard let raw = rawCurrentImage else { return }
        let crop = ImageAdjustmentEngine.centeredCrop(
            aspectRatio: ratio,
            sourceWidth: raw.width,
            sourceHeight: raw.height
        )
        updateEditRecipe { recipe in
            recipe.cropX = crop.x
            recipe.cropY = crop.y
            recipe.cropWidth = crop.w
            recipe.cropHeight = crop.h
        }
    }

    func saveCurrentEditRecipe() {
        guard let activeURL = activePhotoURL else { return }
        let url = activeURL.standardizedFileURL
        editRecipeCache[url] = currentEditRecipe
        guard let db = database, let mediaID = mediaRecordsByURL[url]?.id else { return }
        do {
            if currentEditRecipe.isIdentity {
                try db.deleteEditRecipe(mediaID: mediaID)
            } else {
                let json = try currentEditRecipe.encodedJSON()
                try db.upsertEditRecipe(mediaID: mediaID, recipeJSON: json)
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func resetCurrentEditRecipe() {
        lastEditAt = .distantPast
        updateEditRecipe { $0 = .identity }
        if let url = activePhotoURL {
            editRecipeCache[url.standardizedFileURL] = .identity
        }
        if let raw = rawCurrentImage {
            currentImage = raw
        }
        saveCurrentEditRecipe()
    }

    // MARK: Safe Filesystem Rename & Move to Trash (Always User-Confirmed)

    func reconcileRenames() throws -> String {
        guard let db = database else { return "Catalog unavailable" }
        let entries = try db.pendingRenames()
        for entry in entries {
            let source = URL(fileURLWithPath: entry.source)
            let destination = URL(fileURLWithPath: entry.destination)
            let exists = FileManager.default.fileExists(atPath: source.path)
            let current = exists ? source : destination
            guard source.deletingLastPathComponent() == destination.deletingLastPathComponent(),
                  exists != FileManager.default.fileExists(atPath: destination.path),
                  let identity = try? FileResourceIDCodec.encode(for: current),
                  FileResourceIDCodec.areEqual(lhsBlob: entry.identity, rhsBlob: identity.blob),
                  let record = try db.fetchMediaItem(id: entry.id) else { continue }
            if record.canonicalPath == current.path {
                try db.cancelIntent(id: entry.id, path: current.path)
            } else if !exists && record.canonicalPath == entry.source {
                let parent = (record.relativePath as NSString).deletingLastPathComponent
                let name = destination.lastPathComponent
                try db.updateMediaPathAfterRename(id: entry.id, newRelativePath: parent.isEmpty ? name : "\(parent)/\(name)",
                    newCanonicalPath: destination.path, newFileName: name, newExtension: destination.pathExtension)
            }
        }
        reloadAllIndexedLibraryMedia()
        reloadOrganizationMetadata()
        let left = try db.pendingRenames().count
        return "Resolved \(entries.count - left) · \(left) unresolved. Reconnect missing drives and check conflicts before retrying."
    }

    private func renameAndUpdateCatalog(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        guard source.deletingLastPathComponent().standardizedFileURL == destination.deletingLastPathComponent().standardizedFileURL else {
            throw AuroraError.invalidInput(reason: "A rename must stay in the same folder.")
        }
        guard let db = database, let record = mediaRecordsByURL[source], let id = record.id else {
            try fm.moveItem(at: source, to: destination)
            return
        }
        guard let identity = try FileResourceIDCodec.encode(for: source),
              record.fileResourceIDBlob.map({ FileResourceIDCodec.areEqual(lhsBlob: $0, rhsBlob: identity.blob) }) != false else {
            throw AuroraError.operationFailed(reason: "Cannot verify file identity. Rescan before renaming.")
        }
        try db.recordIntent(id: id, source: source.path, destination: destination.path, identity: identity.blob)
        do { try fm.moveItem(at: source, to: destination) }
        catch {
            if fm.fileExists(atPath: source.path) { try? db.cancelIntent(id: id, path: source.path) }
            throw error
        }
        let parent = (record.relativePath as NSString).deletingLastPathComponent
        let name = destination.lastPathComponent
        do {
            try db.updateMediaPathAfterRename(id: id, newRelativePath: parent.isEmpty ? name : "\(parent)/\(name)",
                newCanonicalPath: destination.path, newFileName: name, newExtension: destination.pathExtension)
        } catch {
            let catalogError = error
            do {
                guard let moved = try FileResourceIDCodec.encode(for: destination),
                      FileResourceIDCodec.areEqual(lhsBlob: identity.blob, rhsBlob: moved.blob) else { throw catalogError }
                try fm.moveItem(at: destination, to: source)
                try db.cancelIntent(id: id, path: source.path)
            }
            catch {
                reloadAllIndexedLibraryMedia()
                throw AuroraError.operationFailed(reason: "Catalog update and rollback failed. Check \(destination.path) before retrying.")
            }
            throw catalogError
        }
    }

    func renameMediaItem(_ item: MediaLibraryItem, toNewBaseName newBaseName: String) {
        guard !isCloudURL(item.url) else {
            lastErrorMessage = "Cloud items can't be renamed in AURORA. Rename them in Google Drive."
            return
        }
        let trimmed = newBaseName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), trimmed != ".", trimmed != ".." else {
            lastErrorMessage = "Enter a filename, not a path."
            return
        }
        let sourceURL = item.url.standardizedFileURL
        let ext = sourceURL.pathExtension
        let newFileName = ext.isEmpty ? trimmed : "\(trimmed).\(ext)"
        let destinationURL = sourceURL.deletingLastPathComponent().appendingPathComponent(newFileName)
        guard destinationURL != sourceURL else { return }

        do {
            try renameAndUpdateCatalog(from: sourceURL, to: destinationURL)
            reloadAllIndexedLibraryMedia()
            selectedGridItemURL = destinationURL
            reloadOrganizationMetadata()
        } catch {
            lastErrorMessage = "Rename failed: \(error.localizedDescription)"
        }
    }

    var lockGeneration = 0

    // MARK: - Phase 6 Actions (Slideshow, Batch Rename, HDR Probe)

    func refreshHDRCapability() {
        hdrCapability = HDRCapabilityInfo.current()
    }

    func toggleSlideshow() {
        if isSlideshowActive {
            stopSlideshow()
        } else {
            startSlideshow()
        }
    }

    func startSlideshow() {
        guard !photoMediaItems.isEmpty else { return }
        if activeMediaKind != .photo {
            if let firstPhoto = visibleMediaItems.first(where: { $0.kind == .photo }) ?? photoMediaItems.first {
                openMediaItem(firstPhoto)
            }
        }
        isSlideshowActive = true
    }

    func stopSlideshow() {
        isSlideshowActive = false
    }

    func advanceSlideshow() {
        let photos = visibleMediaItems.filter { $0.kind == .photo }
        guard !photos.isEmpty else {
            stopSlideshow()
            return
        }
        let currentURL = activePhotoURL
        if let currentURL, let idx = photos.firstIndex(where: { $0.url == currentURL }) {
            let nextIdx = idx + 1
            if nextIdx < photos.count {
                openMediaItem(photos[nextIdx])
            } else if slideshowLoop {
                openMediaItem(photos[0])
            } else {
                stopSlideshow()
            }
        } else {
            openMediaItem(photos[0])
        }
    }

    @discardableResult
    func applyBatchRename(items: [MediaLibraryItem], previews: [BatchRenamePreview]) -> Int {
        let itemsByURL = Dictionary(items.map { ($0.url.standardizedFileURL, $0) }, uniquingKeysWith: { first, _ in first })
        var renamedCount = 0

        for preview in previews where preview.isReadyToApply {
            let sourceURL = preview.sourceURL.standardizedFileURL
            let destinationURL = preview.destinationURL.standardizedFileURL
            guard sourceURL != destinationURL else { continue }
            do {
                guard itemsByURL[sourceURL] != nil else { continue }
                try renameAndUpdateCatalog(from: sourceURL, to: destinationURL)
                if selectedGridItemURL == sourceURL {
                    selectedGridItemURL = destinationURL
                }
                renamedCount += 1
            } catch {
                lastErrorMessage = "Batch rename failed on \(sourceURL.lastPathComponent): \(error.localizedDescription)"
            }
        }

        if renamedCount > 0 {
            reloadAllIndexedLibraryMedia()
            reloadOrganizationMetadata()
        }
        return renamedCount
    }

    // MARK: - Phase 4 Cache, Search, Favorites & Ratings

    func rebuildMediaItemsCache() {
        let rawItems = photoURLs.map { url -> MediaLibraryItem in
            let key = url.standardizedFileURL
            return MediaLibraryItem(url: url, kind: .photo, record: mediaRecordsByURL[key], folderID: folderIDByURL[key])
        } + videoURLs.map { url -> MediaLibraryItem in
            let key = url.standardizedFileURL
            return MediaLibraryItem(url: url, kind: .video, record: mediaRecordsByURL[key], folderID: folderIDByURL[key])
        }

        var activePhotos: [MediaLibraryItem] = []
        var activeVideos: [MediaLibraryItem] = []
        var hidden: [MediaLibraryItem] = []
        var deleted: [MediaLibraryItem] = []

        for item in rawItems {
            let record = mediaRecordsByURL[item.url.standardizedFileURL]
            if record?.deletedAt != nil {
                deleted.append(item)
            } else if record?.hiddenAt != nil {
                hidden.append(item)
            } else if item.kind == .photo {
                activePhotos.append(item)
            } else {
                activeVideos.append(item)
            }
        }

        photoMediaItems = sortMediaItems(activePhotos)
        videoMediaItems = sortMediaItems(activeVideos)
        allMediaItems = sortMediaItems(activePhotos + activeVideos)
        hiddenMediaItems = sortMediaItems(hidden)
        recentlyDeletedMediaItems = sortMediaItems(deleted)
        openedMediaItems = sortMediaItems(openedMediaItems.filter { !isProtectedLibraryURL($0.url) })
        folderItemCounts = allMediaItems.reduce(into: [:]) { counts, item in
            counts[item.folderID, default: 0] += 1
        }
        favoriteMediaItems = allMediaItems.filter(\.isFavorite)
        recentMediaItems = Array(allMediaItems
            .sorted { ($0.modifiedAt ?? .distantPast) > ($1.modifiedAt ?? .distantPast) }
            .prefix(13))
        recentlyPlayedMediaItems = Array(allMediaItems
            .compactMap { item -> (MediaLibraryItem, Date)? in
                guard let openedAt = mediaRecordsByURL[item.url.standardizedFileURL]?.lastOpenedAt else { return nil }
                return (item, openedAt)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(13)
            .map(\.0))
    }

    func sortMediaItems(_ items: [MediaLibraryItem]) -> [MediaLibraryItem] {
        switch librarySortOrder {
        case .nameAsc:
            return items.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        case .nameDesc:
            return items.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedDescending }
        case .modifiedDesc:
            return items.sorted {
                let lhs = $0.modifiedAt ?? .distantPast
                let rhs = $1.modifiedAt ?? .distantPast
                if lhs != rhs { return lhs > rhs }
                return $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending
            }
        case .modifiedAsc:
            return items.sorted {
                let lhs = $0.modifiedAt ?? .distantFuture
                let rhs = $1.modifiedAt ?? .distantFuture
                if lhs != rhs { return lhs < rhs }
                return $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending
            }
        case .sizeDesc:
            return items.sorted {
                if $0.fileSizeBytes != $1.fileSizeBytes { return $0.fileSizeBytes > $1.fileSizeBytes }
                return $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending
            }
        case .sizeAsc:
            return items.sorted {
                if $0.fileSizeBytes != $1.fileSizeBytes { return $0.fileSizeBytes < $1.fileSizeBytes }
                return $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending
            }
        case .typeAsc:
            return items.sorted {
                if $0.kind != $1.kind { return $0.kind.rawValue < $1.kind.rawValue }
                return $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending
            }
        }
    }

    func updateSearchQuery(_ query: String, debounce: Bool = false) {
        searchTask?.cancel()
        searchQuery = query
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let db = database else {
            isSearching = false
            appliedSearchQuery = trimmed
            ftsMatchedURLs = nil
            return
        }

        // Keep the last complete result set until its replacement is ready.
        isSearching = true
        searchTask = Task { [weak self] in
            if debounce { try? await Task.sleep(for: .milliseconds(180)) }
            guard !Task.isCancelled else { return }
            let lookup = Task.detached(priority: .userInitiated) { () -> Set<URL>? in
                guard let paths = try? db.matchingPaths(trimmed) else { return nil }
                var urls = Set<URL>()
                for path in paths {
                    guard !Task.isCancelled else { return nil }
                    urls.insert(URL(fileURLWithPath: path).standardizedFileURL)
                }
                return urls
            }
            let hits = await withTaskCancellationHandler {
                await lookup.value
            } onCancel: { lookup.cancel() }
            guard !Task.isCancelled, let self else { return }
            self.appliedSearchQuery = trimmed
            self.ftsMatchedURLs = hits
            self.isSearching = false
        }
    }

    func toggleFavorite(for url: URL) {
        let key = url.standardizedFileURL
        guard let db = database, let record = mediaRecordsByURL[key], let mediaID = record.id else {
            return
        }
        let next = !record.isFavorite
        do {
            try db.setFavorite(mediaID: mediaID, isFavorite: next)
            storeFavorite(next, for: key)
            rebuildMediaItemsCache()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    private func storeFavorite(_ isFavorite: Bool, for key: URL) {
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
            isFavorite: isFavorite,
            rating: record.rating,
            deletedAt: record.deletedAt,
            hiddenAt: record.hiddenAt
        )
        mediaRecordsByURL[key] = updated
    }

    func setRating(_ rating: Int, for url: URL) {
        let key = url.standardizedFileURL
        guard let db = database, let record = mediaRecordsByURL[key], let mediaID = record.id else {
            return
        }
        let clamped = min(max(rating, 0), 5)
        do {
            try db.setRating(mediaID: mediaID, rating: clamped)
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
                rating: clamped,
                deletedAt: record.deletedAt,
                hiddenAt: record.hiddenAt
            )
            mediaRecordsByURL[key] = updated
            rebuildMediaItemsCache()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    private func reloadIndexedRecords(for folderID: Int64) {
        reloadAllIndexedLibraryMedia()
    }

    func reloadAllIndexedLibraryMedia() {
        guard let db = database else { return }
        let foldersSnapshot = indexedFolders
        let sortOrder = librarySortOrder
        libraryReloadGeneration &+= 1
        let generation = libraryReloadGeneration

        Task.detached(priority: .userInitiated) { [weak self] in
            var map: [URL: MediaItemRecord] = [:]
            var folderMap: [URL: Int64] = [:]
            var photos: [URL] = []
            var videos: [URL] = []
            var seenURLs = Set<URL>()

            // Load every indexed folder in the exact order it was added.
            for folder in foldersSnapshot {
                guard let fid = folder.id else { continue }
                let records = (try? db.fetchMediaItems(folderID: fid, includeMissing: false, sortBy: sortOrder)) ?? []
                for record in records {
                    let url = URL(fileURLWithPath: record.canonicalPath).standardizedFileURL
                    map[url] = record
                    folderMap[url] = fid
                    guard !seenURLs.contains(url) else { continue }
                    seenURLs.insert(url)
                    if record.mediaType == "photo" {
                        photos.append(url)
                    } else if record.mediaType == "video" {
                        videos.append(url)
                    }
                }
            }

            await MainActor.run { [weak self] in
                guard let self, self.libraryReloadGeneration == generation else { return }
                self.mediaRecordsByURL = map
                self.folderIDByURL = folderMap
                self.photoURLs = photos
                self.videoURLs = videos
                if self.selectedGridItemURL == nil {
                    self.selectedGridItemURL = self.visibleMediaItems.first?.url
                }
            }
        }
    }

    func indexAuthorizedFolder(_ folder: IndexedFolderRecord, rootURL: URL) {
        guard let folderID = folder.id else { return }
        if folder.isCloud && !connectivity.isNetworkAvailable {
            lastErrorMessage = "Offline — reconnect to scan \(folder.displayName)."
            return
        }
        if activeIndexTasks[folderID] != nil {
            // A scan is already running for this folder; mark it to rescan once finished.
            pendingRescanFolderIDs.insert(folderID)
            pendingRescanRootURLs[folderID] = rootURL
            return
        }

        activeIndexTasks[folderID] = Task { [weak self] in
            guard let self else { return }
            var currentFolder = folder
            var currentURL = rootURL
            while !Task.isCancelled {
                await self.indexFolderAndWatch(currentFolder, rootURL: currentURL)
                guard self.pendingRescanFolderIDs.remove(folderID) != nil else { break }
                currentURL = self.pendingRescanRootURLs.removeValue(forKey: folderID) ?? currentURL
                if let latest = self.indexedFolders.first(where: { $0.id == folderID }) {
                    currentFolder = latest
                }
            }
            self.activeIndexTasks.removeValue(forKey: folderID)
        }
    }

    func indexFolderAndWatch(_ folder: IndexedFolderRecord, rootURL: URL) async {
        guard let indexingService, let folderID = folder.id else { return }
        if folder.isCloud && !connectivity.isNetworkAvailable {
            self.indexingProgress = nil
            return
        }
        self.indexingProgress = IndexingProgress(
            folderID: folderID,
            folderName: folder.displayName,
            scannedCount: 0,
            addedCount: 0,
            updatedCount: 0,
            renamedCount: 0
        )

        do {
            final class ProgressThrottle: @unchecked Sendable {
                private let lock = NSLock()
                private var lastEmit: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
                func shouldEmit(interval: CFAbsoluteTime = 0.12) -> Bool {
                    lock.lock()
                    defer { lock.unlock() }
                    let now = CFAbsoluteTimeGetCurrent()
                    guard now - lastEmit >= interval else { return false }
                    lastEmit = now
                    return true
                }
            }
            let throttle = ProgressThrottle()
            _ = try await indexingService.indexFolder(folder, rootURL: rootURL) { [weak self] progress in
                guard throttle.shouldEmit() else { return }
                Task { @MainActor [weak self] in
                    self?.indexingProgress = progress
                }
            }
            self.indexingProgress = nil
            self.reloadFolders()
            self.reloadAllIndexedLibraryMedia()

            // Start coalesced FSEvents watcher for live incremental updates
            await indexingService.watchFolder(id: folderID, rootURL: rootURL, debounceInterval: 0.7) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self,
                          let latestFolder = self.indexedFolders.first(where: { $0.id == folderID })
                    else { return }
                    self.indexAuthorizedFolder(latestFolder, rootURL: rootURL)
                }
            }
        } catch {
            self.indexingProgress = nil
            AuroraLogger.database.error("Indexing failed for \(folder.displayName, privacy: .private): \(error.localizedDescription, privacy: .private)")
        }
    }

    // MARK: - Drag & Drop

    func handleDroppedURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let rawURLs = urls

        // Classify dropped items off the main thread so Finder drops never stutter.
        Task.detached(priority: .userInitiated) { [weak self] in
            var folders: [URL] = []
            var photos: [URL] = []
            var videos: [URL] = []

            let fm = FileManager.default
            for rawURL in rawURLs {
                let url = rawURL.standardizedFileURL
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    folders.append(url)
                } else if ImageFormatRegistry.isSupportedImageURL(url) {
                    photos.append(url)
                } else if VideoFormatRegistry.isSupportedVideoURL(url) {
                    videos.append(url)
                }
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                if !folders.isEmpty {
                    self.handleImportedFolders(.success(folders))
                } else {
                    let mediaURLs = photos + videos
                    if !mediaURLs.isEmpty {
                        self.openAdHocMediaURLs(mediaURLs)
                    }
                }
            }
        }
    }

    // MARK: - Folder Authorization

    let connectivity = ConnectivityMonitor.shared

    var isNetworkAvailable: Bool {
        connectivity.isNetworkAvailable
    }

    func isCloudURL(_ url: URL) -> Bool {
        CloudStoragePathClassifier.isCloudStoragePath(url.standardizedFileURL.path)
    }

    func addFoldersFromPanel() {
        lastErrorMessage = nil
        isFolderImporterPresented = true
    }

    func addGoogleDriveFolder() {
        lastErrorMessage = nil
        switch FolderPicker.chooseCloudFolder() {
        case let .chosen(url):
            handleImportedFolders(.success([url]))
        case .cancelled:
            break
        case .googleDriveUnavailable:
            lastErrorMessage = "Google Drive for Desktop isn't installed. Install it, sign in, and keep Stream files mode enabled."
        }
    }

    func handleImportedFolders(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(urls):
            guard !urls.isEmpty, let db = database else { return }
            lastErrorMessage = nil

            // Navigate immediately so the UI feels instant the moment a folder is dropped.
            selectedFolderFilterID = nil
            activeMediaKind = nil
            selectedDestination = .allMedia

            Task { [weak self] in
                guard let self else { return }

                // Create security-scoped bookmarks & resolve volume identities off the main thread.
                let prepared: [(IndexedFolderRecord, URL, String?)] = await Task.detached(priority: .userInitiated) {
                    var results: [(IndexedFolderRecord, URL, String?)] = []
                    for rawURL in urls {
                        let url = rawURL.standardizedFileURL
                        let didStart = url.startAccessingSecurityScopedResource()
                        defer {
                            if didStart {
                                url.stopAccessingSecurityScopedResource()
                            }
                        }
                        do {
                            let bookmark = try BookmarkManager.createBookmark(for: url, readOnly: false)
                            let identity = VolumePathResolver.resolve(url: url)
                            let record = IndexedFolderRecord(
                                volumeUUID: identity.volumeUUID,
                                isSyntheticVolumeID: identity.isSyntheticVolumeID,
                                relativeRootPath: identity.relativePath,
                                canonicalPath: identity.canonicalPath,
                                bookmarkData: bookmark,
                                isOnline: true
                            )
                            results.append((record, url, nil))
                        } catch {
                            let dummy = IndexedFolderRecord(
                                volumeUUID: "",
                                isSyntheticVolumeID: false,
                                relativeRootPath: "",
                                canonicalPath: url.path,
                                bookmarkData: nil,
                                isOnline: false
                            )
                            results.append((dummy, url, error.localizedDescription))
                        }
                    }
                    return results
                }.value

                var addedFolders: [(IndexedFolderRecord, URL)] = []
                for (record, url, errorText) in prepared {
                    if let errorText {
                        AuroraLogger.fileAccess.error("Failed to add folder \(url.path, privacy: .private): \(errorText, privacy: .private)")
                        self.lastErrorMessage = errorText
                        continue
                    }
                    do {
                        let inserted = try db.addIndexedFolder(record)
                        addedFolders.append((inserted, url))
                    } catch {
                        AuroraLogger.fileAccess.error("Failed to add folder \(url.path, privacy: .private): \(error.localizedDescription, privacy: .private)")
                        self.lastErrorMessage = error.localizedDescription
                    }
                }

                self.reloadFolders()
                guard !addedFolders.isEmpty else { return }

                for (folder, url) in addedFolders {
                    guard let folderID = folder.id else { continue }
                    let targetURL: URL
                    if let data = folder.bookmarkData,
                       let resolved = try? BookmarkManager.resolveBookmark(data, refreshIfStale: true, readOnly: false)
                    {
                        targetURL = resolved.url
                    } else {
                        targetURL = url
                    }
                    if await self.leaseManager.acquire(targetURL) {
                        self.activeFolderScopeURLs[folderID] = targetURL
                    }
                    await self.indexFolderAndWatch(folder, rootURL: targetURL)
                }

                if self.selectedGridItemURL == nil {
                    self.selectedGridItemURL = self.visibleMediaItems.first?.url
                }
            }
        case let .failure(error):
            AuroraLogger.fileAccess.error("Folder picker failed: \(error.localizedDescription, privacy: .private)")
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Phase 2 Photo Viewer

    func openPhotosFromPanel() {
        lastErrorMessage = nil
        isPhotoImporterPresented = true
    }

    func handleImportedPhotos(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(rawURLs):
            let urls = rawURLs
                .map(\.standardizedFileURL)
                .filter(ImageFormatRegistry.isSupportedImageURL)

            guard !urls.isEmpty else {
                lastErrorMessage = String(localized: "photo.error.unsupported_selection", bundle: .main)
                return
            }

            openAdHocMediaURLs(urls)
        case let .failure(error):
            AuroraLogger.fileAccess.error("Photo picker failed: \(error.localizedDescription, privacy: .private)")
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Home Launcher (Unified Open & Open URL)

    func openUnifiedFromPanel() {
        lastErrorMessage = nil
        isUnifiedImporterPresented = true
    }

    func openURLFromPanel() {
        lastErrorMessage = nil
        isOpenURLSheetPresented = true
    }

    func openMediaURL(_ rawURLString: String) {
        let trimmed = rawURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "rtsp", "rtmp", "mms", "file"].contains(scheme)
        else {
            lastErrorMessage = "Please enter a valid media URL (http, https, rtsp, rtmp)."
            return
        }

        if url.isFileURL {
            handleDroppedURLs([url])
            return
        }

        guard let engine = ensureVideoEngine() else { return }
        lastErrorMessage = nil
        activeMediaKind = .video
        do {
            activeVideoURL = nil
            currentVideoIndex = nil
            try engine.load(url: url, autoPlay: true)
            if isMiniPlayerPresented, let title = videoSnapshot.metadata?.fileName {
                miniPlayerController.updateTitle(title)
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - WebConnect (Live Streams & Private Web Playback)

    func openWebConnectFromPanel() {
        lastErrorMessage = nil
        isWebConnectSheetPresented = true
    }

    func openWebConnectURL(_ rawURLString: String) {
        guard let route = StreamURLRouter.route(rawURLString) else {
            lastErrorMessage = "Please enter a valid live stream or web URL."
            return
        }

        isWebConnectSheetPresented = false
        lastErrorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            await self.streamRecorder.stop()
            self.webStreamMiniPlayerController.close()
            self.isWebStreamMiniPlayerPresented = false
            self.webStream?.close()
            self.webStream = nil

            switch route {
            case let .localFile(url):
                self.handleDroppedURLs([url])
            case let .directStream(url):
                guard let engine = self.ensureVideoEngine() else { return }
                self.activeMediaKind = .video
                do {
                    try engine.load(url: url, autoPlay: true)
                    if self.isMiniPlayerPresented, let title = self.videoSnapshot.metadata?.fileName {
                        self.miniPlayerController.updateTitle(title)
                    }
                } catch {
                    self.lastErrorMessage = error.localizedDescription
                }
            case let .webPlatform(url):
                self.videoEngine?.pause()
                self.webStream = WebStreamSession(url: url)
                self.activeMediaKind = .webStream
            }
        }
    }

    // MARK: - Folder Management

    func removeFolder(id: Int64) {
        guard let db = database else { return }
        activeIndexTasks.removeValue(forKey: id)?.cancel()
        pendingRescanFolderIDs.remove(id)
        pendingRescanRootURLs.removeValue(forKey: id)
        if let service = indexingService {
            Task { await service.stopWatching(folderID: id) }
        }
        if let url = activeFolderScopeURLs.removeValue(forKey: id) {
            Task { await leaseManager.release(url) }
        }
        if selectedFolderFilterID == id {
            selectedFolderFilterID = nil
        }
        do {
            try db.removeIndexedFolder(id: id)
            reloadFolders()
            reloadAllIndexedLibraryMedia()
        } catch {
            AuroraLogger.database.error("Failed to remove folder \(id): \(error.localizedDescription, privacy: .private)")
            lastErrorMessage = error.localizedDescription
        }
    }

    func reloadFolders() {
        guard let db = database else {
            indexedFolders = []
            return
        }
        indexedFolders = (try? db.fetchIndexedFolders()) ?? []
    }

    private func releaseActiveFolderLeaseAsync() async {
        let urls = Array(activeFolderScopeURLs.values)
        activeFolderScopeURLs.removeAll()
        for url in urls {
            await leaseManager.release(url)
        }
    }

    func releaseActiveFileLeasesAsync() async {
        let urls = activeFileScopeURLs
        activeFileScopeURLs = []
        for url in urls {
            await leaseManager.release(url)
        }
    }

    private func releaseActiveSubtitleLeasesAsync() async {
        let urls = activeSubtitleScopeURLs
        activeSubtitleScopeURLs = []
        for url in urls {
            await leaseManager.release(url)
        }
    }

    private func persistLastVideoFiles(urls: [URL], index: Int) {
        let bookmarks: [Data] = urls.compactMap { url in
            try? BookmarkManager.createBookmark(for: url, readOnly: true)
        }
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Self.lastVideoFolderIDKey)
        defaults.set(bookmarks, forKey: Self.lastVideoBookmarksKey)
        defaults.set(index, forKey: Self.lastVideoIndexKey)
    }

    func persistLastVideoFolder(folderID: Int64, index: Int) {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Self.lastVideoBookmarksKey)
        defaults.set(folderID, forKey: Self.lastVideoFolderIDKey)
        defaults.set(index, forKey: Self.lastVideoIndexKey)
    }

    private func clearPersistedVideos() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Self.lastVideoBookmarksKey)
        defaults.removeObject(forKey: Self.lastVideoFolderIDKey)
        defaults.removeObject(forKey: Self.lastVideoIndexKey)
    }

    private func restoreLastVideosOnLaunch() {
        // Phase 4: Restore ALL authorized folders on launch in insertion order,
        // load cached DB records immediately, and land on Home showing all folders together.
        guard !indexedFolders.isEmpty else {
            return
        }

        reloadAllIndexedLibraryMedia()
        selectedFolderFilterID = nil
        activeMediaKind = nil
        selectedDestination = .home
        selectedGridItemURL = visibleMediaItems.first?.url

        let foldersToRestore = indexedFolders
        Task { [weak self] in
            guard let self else { return }
            for folder in foldersToRestore {
                guard let folderID = folder.id, let bookmarkData = folder.bookmarkData else { continue }
                do {
                    let resolved = try BookmarkManager.resolveBookmark(bookmarkData, refreshIfStale: true, readOnly: false)
                    if let refreshed = resolved.refreshedBookmarkData {
                        try? self.database?.updateFolderBookmark(id: folderID, bookmarkData: refreshed)
                    }
                    guard await self.leaseManager.acquire(resolved.url) else { continue }
                    self.activeFolderScopeURLs[folderID] = resolved.url
                    await self.indexFolderAndWatch(folder, rootURL: resolved.url)
                } catch {
                    AuroraLogger.fileAccess.error("Failed to restore folder \(folder.displayName, privacy: .private): \(error.localizedDescription, privacy: .private)")
                }
            }
            if self.selectedGridItemURL == nil {
                self.selectedGridItemURL = self.visibleMediaItems.first?.url
            }
        }
    }

    private func restoreBookmarksOnLaunch() {
        guard let db = database else { return }
        for folder in indexedFolders {
            guard let folderID = folder.id, let data = folder.bookmarkData else { continue }
            do {
                let resolved = try BookmarkManager.resolveBookmark(data, refreshIfStale: true, readOnly: false)
                if let refreshed = resolved.refreshedBookmarkData {
                    try? db.updateFolderBookmark(id: folderID, bookmarkData: refreshed)
                }
                let isReachable = FileManager.default.fileExists(atPath: resolved.url.path)
                try? db.updateFolderOnlineStatus(volumeUUID: folder.volumeUUID, isOnline: isReachable)
            } catch {
                AuroraLogger.fileAccess.error("Bookmark resolution failed for \(folder.canonicalPath, privacy: .private): \(error.localizedDescription, privacy: .private)")
                try? db.updateFolderOnlineStatus(volumeUUID: folder.volumeUUID, isOnline: false)
            }
        }
        reloadFolders()
    }

    private func handleVolumeEvent(_ event: VolumeMountObserver.Event) {
        guard let db = database else { return }
        switch event {
        case let .mounted(volumeUUID, _):
            try? db.updateFolderOnlineStatus(volumeUUID: volumeUUID, isOnline: true)
        case let .unmounted(volumeUUID, _):
            try? db.updateFolderOnlineStatus(volumeUUID: volumeUUID, isOnline: false)
        }
        reloadFolders()
    }

    private struct CatalogOpenResult {
        let database: AuroraDatabase?
        let fallbackError: String?
        let dbURL: URL?
        let backupDirectory: URL?
        let backups: [URL]
    }

    private static func discoverBackups(in directory: URL) -> [URL] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return files
            .filter { $0.lastPathComponent.hasPrefix("catalog-backup-") && $0.pathExtension == "sqlite" }
            .sorted { lhs, rhs in
                let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if lDate != rDate { return lDate > rDate }
                return lhs.lastPathComponent > rhs.lastPathComponent
            }
    }

    private static func openCatalogDatabase() -> CatalogOpenResult {
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
            return CatalogOpenResult(
                database: try? AuroraDatabase.inMemory(),
                fallbackError: nil,
                dbURL: nil,
                backupDirectory: nil,
                backups: []
            )
        }

        let fm = FileManager.default
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let dbDir = appSupport.appendingPathComponent("AURORA", isDirectory: true)
            let dbURL = dbDir.appendingPathComponent("catalog.sqlite")
            let backupDir = dbDir.appendingPathComponent("Backups", isDirectory: true)
            let backups = discoverBackups(in: backupDir)
            do {
                let opened = try AuroraDatabase.open(at: dbURL, backupDirectory: backupDir)
                return CatalogOpenResult(
                    database: opened,
                    fallbackError: nil,
                    dbURL: dbURL,
                    backupDirectory: backupDir,
                    backups: backups
                )
            } catch {
                AuroraLogger.database.error("Falling back to in-memory database: \(error.localizedDescription, privacy: .private)")
                return CatalogOpenResult(
                    database: try? AuroraDatabase.inMemory(),
                    fallbackError: error.localizedDescription,
                    dbURL: dbURL,
                    backupDirectory: backupDir,
                    backups: backups
                )
            }
        }

        return CatalogOpenResult(
            database: try? AuroraDatabase.inMemory(),
            fallbackError: "Application Support directory is unavailable.",
            dbURL: nil,
            backupDirectory: nil,
            backups: []
        )
    }

    func createVerifiedBackup() async throws {
        guard let database, let directory = catalogBackupDirectory, !isUsingInMemoryDatabase else {
            throw AuroraError.operationFailed(reason: "No on-disk library is open.")
        }
        try await Task.detached(priority: .utility) {
            let fm = FileManager.default
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let token = UUID().uuidString
            let stage = directory.appendingPathComponent(".pending-\(token).sqlite")
            defer { try? fm.removeItem(at: stage) }
            try database.backupDatabase(to: stage)
            try AuroraDatabase.validateBackup(at: stage)
            try fm.moveItem(at: stage, to: directory.appendingPathComponent("catalog-backup-\(token).sqlite"))
        }.value
        availableBackupURLs = Self.discoverBackups(in: directory)
    }

    func restoreDatabaseFromLatestBackup() {
        guard let latestBackup = availableBackupURLs.first,
              let dbURL = catalogDBURL,
              let backupDir = catalogBackupDirectory
        else { return }

        let fm = FileManager.default
        guard isUsingInMemoryDatabase, activeIndexTasks.isEmpty else {
            lastErrorMessage = "Restore requires an inactive on-disk library and no indexing tasks."
            return
        }
        let recovery = dbURL.deletingLastPathComponent().appendingPathComponent("recovery-\(UUID().uuidString)", isDirectory: true)
        let staged = recovery.appendingPathComponent("candidate.sqlite")
        var moved: [(URL, URL)] = []
        var installed = false
        let parts = ["", "-wal", "-shm", "-journal"].map { URL(fileURLWithPath: dbURL.path + $0) }
        do {
            try fm.createDirectory(at: recovery, withIntermediateDirectories: true)
            try fm.copyItem(at: latestBackup, to: staged)
            try AuroraDatabase.validateBackup(at: staged)
            for original in parts where fm.fileExists(atPath: original.path) {
                let saved = recovery.appendingPathComponent(original.lastPathComponent)
                try fm.moveItem(at: original, to: saved)
                moved.append((original, saved))
            }
            try fm.moveItem(at: staged, to: dbURL)
            installed = true
            let reopened = try AuroraDatabase.open(at: dbURL)
            self.database = reopened
            let monitor = ConnectivityMonitor.shared
            self.indexingService = IndexingService(
                database: reopened,
                networkStatusProvider: { monitor.isOnlineSnapshot }
            )
            self.sqliteVersion = (try? reopened.sqliteVersion()) ?? ""
            self.databaseFallbackError = nil
            self.isDatabaseFallbackAlertPresented = false
            self.availableBackupURLs = Self.discoverBackups(in: backupDir)

            _ = try? reopened.markInterruptedRuns()
            reloadFolders()
            reloadOrganizationMetadata()
            restoreBookmarksOnLaunch()
            reloadAllIndexedLibraryMedia()
        } catch {
            let reason = error.localizedDescription
            do {
                if installed {
                    for part in parts where fm.fileExists(atPath: part.path) {
                        try fm.moveItem(at: part, to: recovery.appendingPathComponent("failed-" + part.lastPathComponent))
                    }
                }
                for (original, saved) in moved.reversed() { try fm.moveItem(at: saved, to: original) }
                lastErrorMessage = "Failed to restore backup: \(reason)"
            } catch {
                lastErrorMessage = "Restore and rollback failed. Preserve the files in \(recovery.path) for recovery."
            }
        }
    }

    private nonisolated static func discoverMediaURLs(in rootURL: URL) -> (photos: [URL], videos: [URL]) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return ([], [])
        }
        var photos: [URL] = []
        var videos: [URL] = []
        while let fileURL = enumerator.nextObject() as? URL {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true
            else { continue }
            let standardized = fileURL.standardizedFileURL
            if ImageFormatRegistry.isSupportedImageURL(standardized) {
                photos.append(standardized)
            } else if VideoFormatRegistry.isSupportedVideoURL(standardized) {
                videos.append(standardized)
            }
        }
        photos.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        videos.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return (photos, videos)
    }

    nonisolated static func discoverPhotoURLs(in rootURL: URL) -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }
        var urls: [URL] = []
        while let fileURL = enumerator.nextObject() as? URL {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
               values.isRegularFile == true,
               ImageFormatRegistry.isSupportedImageURL(fileURL)
            {
                urls.append(fileURL.standardizedFileURL)
            }
        }
        return urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    nonisolated static func discoverVideoURLs(in rootURL: URL) -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }
        var urls: [URL] = []
        while let fileURL = enumerator.nextObject() as? URL {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
               values.isRegularFile == true,
               VideoFormatRegistry.isSupportedVideoURL(fileURL)
            {
                urls.append(fileURL.standardizedFileURL)
            }
        }
        return urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
