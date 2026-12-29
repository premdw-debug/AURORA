//
//  MediaGridView.swift
//  AURORA
//
//  Phase 4 — Unified Grid & List library browser with FTS5 search, sorting,
//  drag-and-drop, favorites, missing-file badges, live indexing status, and keyboard navigation.
//

import AppKit
import AuroraCore
import AuroraDatabase
import AuroraDesignSystem
import AVFoundation
import CoreGraphics
import MediaImageEngine
import MediaVideoEngine
import SwiftUI
import UniformTypeIdentifiers

enum MediaKind: String, Hashable, Sendable {
    case photo
    case video
    case webStream
}

enum LibraryViewMode: String, CaseIterable, Identifiable, Sendable {
    case grid
    case list

    var id: String { rawValue }
}

/// Grid zoom settings shared by the toolbar slider, the keyboard and the View menu.
enum GridZoom {
    static let sizeKey = "mediaGrid.thumbnailSize"
    static let viewModeKey = "mediaGrid.viewMode"
    static let range: ClosedRange<Double> = 92...240
    static let defaultSize: Double = 148
    /// Visual stops spaced to reliably change column counts across standard macOS window widths.
    static let stops: [Double] = [92, 118, 148, 186, 240]

    static func larger(than size: Double) -> Double {
        if let next = stops.first(where: { $0 > size + 1 }) {
            return next
        }
        return range.upperBound
    }

    static func smaller(than size: Double) -> Double {
        if let prev = stops.last(where: { $0 < size - 1 }) {
            return prev
        }
        return range.lowerBound
    }
}

enum LibraryGrouping: String, CaseIterable, Sendable {
    case folders = "Folders", year = "Years", month = "Months", day = "Days", flat = "None"

    func sections(_ items: [MediaLibraryItem], useCaptureDate: Bool) -> [MediaFolderSection] {
        guard !items.isEmpty else { return [] }
        if self == .flat {
            return [MediaFolderSection(id: "flat", folderID: nil, folderName: "", folderPath: nil, items: items)]
        }
        let calendar = Calendar.current
        let unit: Calendar.Component = self == .day ? .day : (self == .month ? .month : .year)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.setLocalizedDateFormatFromTemplate(self == .day ? "yMMMMd" : (self == .month ? "yMMMM" : "y"))
        var groups: [Date: [MediaLibraryItem]] = [:]
        for item in items {
            let date = useCaptureDate ? item.capturedAt ?? item.modifiedAt : item.modifiedAt
            let key = date.flatMap { calendar.dateInterval(of: unit, for: $0)?.start } ?? .distantPast
            groups[key, default: []].append(item)
        }
        return groups.keys.sorted(by: >).map { date in
            MediaFolderSection(id: "date-\(date.timeIntervalSince1970)", folderID: nil,
                folderName: date == .distantPast ? "Unknown date" : formatter.string(from: date),
                folderPath: nil, items: groups[date] ?? [])
        }
    }
}

struct MediaFolderSection: Identifiable, Hashable, Sendable {
    let id: String
    let folderID: Int64?
    let folderName: String
    let folderPath: String?
    let items: [MediaLibraryItem]
}

struct MediaLibraryItem: Identifiable, Hashable, Sendable {
    let url: URL
    let kind: MediaKind
    let fileName: String
    let fileSizeBytes: Int64
    let mediaID: Int64?
    let folderID: Int64?
    let capturedAt: Date?
    let modifiedAt: Date?
    let width: Int?
    let height: Int?
    let isFavorite: Bool
    let rating: Int
    let isMissing: Bool
    /// Parent directory, computed once so grouping does not rebuild URLs on every section switch.
    let directoryPath: String

    var id: URL { url }

    var fileSizeLabel: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    var dimensionsLabel: String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return "\(width) × \(height)"
    }

    init(url: URL, kind: MediaKind, record: MediaItemRecord? = nil, folderID: Int64? = nil) {
        let standardized = url.standardizedFileURL
        self.url = standardized
        self.directoryPath = standardized.deletingLastPathComponent().path
        self.kind = kind
        self.fileName = record?.fileName ?? standardized.lastPathComponent
        self.capturedAt = record?.capturedAt
        self.mediaID = record?.id
        self.folderID = record?.folderID ?? folderID
        self.width = record?.width
        self.height = record?.height
        self.isFavorite = record?.isFavorite ?? false
        self.rating = record?.rating ?? 0
        self.isMissing = record?.missingAt != nil

        if let record {
            self.fileSizeBytes = record.fileSize
            self.modifiedAt = record.modifiedAt
        } else {
            let attrs = try? FileManager.default.attributesOfItem(atPath: standardized.path)
            self.fileSizeBytes = (attrs?[.size] as? Int64) ?? 0
            self.modifiedAt = attrs?[.modificationDate] as? Date
        }
    }
}

/// Bounded in-memory video thumbnail and duration loader backed by AVFoundation.
actor VideoThumbnailLoader {
    static let shared = VideoThumbnailLoader()

    struct VideoPreview: Sendable {
        let image: CGImage?
        let duration: Double?
    }

    private nonisolated let memory = VideoPreviewMemory(countLimit: 240)
    /// Generators are expensive; a screenful of tiles must not start them all at once.
    private let gate = DecodeGate(limit: 3)

    /// Readable during view rendering, so a re-mounted tile shows its frame immediately.
    nonisolated func cachedPreview(for url: URL) -> VideoPreview? {
        memory.preview(for: url)
    }

    func preview(for url: URL) async -> VideoPreview {
        let key = url.standardizedFileURL
        if let cached = memory.preview(for: key) {
            return cached
        }
        await gate.acquire()
        let result = await generatePreview(for: key)
        await gate.release()
        return result
    }

    private func generatePreview(for key: URL) async -> VideoPreview {
        // Another tile may have produced it while this one waited.
        if let cached = memory.preview(for: key) {
            return cached
        }

        // Tiles that scrolled away before their turn do no decoding work (nothing is cached).
        guard !Task.isCancelled else { return VideoPreview(image: nil, duration: nil) }

        let asset = AVURLAsset(url: key)
        var durationSeconds: Double?
        if let cmDuration = try? await asset.load(.duration) {
            let secs = CMTimeGetSeconds(cmDuration)
            if secs.isFinite && secs > 0 {
                durationSeconds = secs
            }
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 420, height: 420)

        let targetSeconds = min(max((durationSeconds ?? 0) * 0.1, 0.2), 3.0)
        let targetTime = CMTime(seconds: targetSeconds, preferredTimescale: 600)

        let cgImage: CGImage? = await withCheckedContinuation { continuation in
            generator.generateCGImageAsynchronously(for: targetTime) { image, _, _ in
                continuation.resume(returning: image)
            }
        }

        let result = VideoPreview(image: cgImage, duration: durationSeconds)
        // Never cache a failure: the file may become readable once folder access is restored.
        guard cgImage != nil else { return result }
        memory.insert(result, for: key)
        return result
    }
}

/// `@unchecked Sendable` is sound: the only member is `NSCache`, which is documented as thread-safe.
private final class VideoPreviewMemory: @unchecked Sendable {
    private final class Entry {
        let preview: VideoThumbnailLoader.VideoPreview
        init(_ preview: VideoThumbnailLoader.VideoPreview) { self.preview = preview }
    }

    private let cache = NSCache<NSURL, Entry>()

    init(countLimit: Int) {
        cache.countLimit = countLimit
    }

    func preview(for url: URL) -> VideoThumbnailLoader.VideoPreview? {
        cache.object(forKey: url as NSURL)?.preview
    }

    func insert(_ preview: VideoThumbnailLoader.VideoPreview, for url: URL) {
        cache.setObject(Entry(preview), forKey: url as NSURL)
    }
}

extension EnvironmentValues {
    @Entry var folderAccessGeneration: Int = 0
}

private struct ThumbnailRequest: Hashable {
    let url: URL
    let accessGeneration: Int
}

/// VoiceOver support for grid tiles and list rows, which open through tap gestures.
private struct MediaItemAccessibility: ViewModifier {
    let item: MediaLibraryItem
    let isSelected: Bool
    let open: () -> Void
    let toggleFavorite: () -> Void

    private var label: String {
        var parts = [item.kind == .video
            ? String(localized: "home.media.accessibility.video \(item.fileName)", bundle: .main)
            : String(localized: "home.media.accessibility.photo \(item.fileName)", bundle: .main)]
        if item.isFavorite { parts.append(String(localized: "media.accessibility.favorite", bundle: .main)) }
        if item.isMissing { parts.append(String(localized: "media.accessibility.missing", bundle: .main)) }
        return parts.joined(separator: ", ")
    }

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityHint(String(localized: "home.media.accessibility.hint", bundle: .main))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { open() }
            .accessibilityActions {
                if item.mediaID != nil {
                    Button(String(localized: item.isFavorite ? "media.action.unfavorite" : "media.action.favorite", bundle: .main)) {
                        toggleFavorite()
                    }
                }
            }
    }
}

/// Shared thumbnail view used across Grid tiles, List rows, and Inspector preview.
struct MediaThumbnailView: View {
    let item: MediaLibraryItem
    let thumbnailService: ThumbnailService
    let maxPixelSize: Int
    let contentMode: ContentMode

    @State private var thumbnail: CGImage?
    @State private var durationSeconds: Double?
    @State private var loadedURL: URL?
    @Environment(\.folderAccessGeneration) private var accessGeneration

    init(
        item: MediaLibraryItem,
        thumbnailService: ThumbnailService,
        maxPixelSize: Int = 360,
        contentMode: ContentMode = .fill
    ) {
        self.item = item
        self.thumbnailService = thumbnailService
        self.maxPixelSize = maxPixelSize
        self.contentMode = contentMode
    }

    /// This view's own result, else whatever memory already holds for the item.
    private var displayImage: CGImage? {
        if loadedURL == item.url, let thumbnail { return thumbnail }
        let cached = item.kind == .photo
            ? thumbnailService.cachedThumbnail(for: item.url, maxPixelSize: maxPixelSize)
            : VideoThumbnailLoader.shared.cachedPreview(for: item.url)?.image
        return cached
    }

    var body: some View {
        ZStack {
            Color(nsColor: .quaternaryLabelColor)

            if let image = displayImage {
                Image(decorative: image, scale: 1.0, orientation: .up)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Image(systemName: item.kind == .video ? "film" : "photo")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: ThumbnailRequest(url: item.url, accessGeneration: accessGeneration)) {
            // An access change only retries thumbnails that are still blank.
            guard thumbnail == nil || loadedURL != item.url else { return }
            if item.kind == .photo {
                let image = try? await thumbnailService.thumbnail(for: item.url, maxPixelSize: maxPixelSize)
                guard !Task.isCancelled else { return }
                thumbnail = image
            } else {
                let preview = await VideoThumbnailLoader.shared.preview(for: item.url)
                guard !Task.isCancelled else { return }
                thumbnail = preview.image
                durationSeconds = preview.duration
            }
            loadedURL = item.url
        }
    }
}

private struct SearchToolbarSlot: ToolbarContent {
    var body: some ToolbarContent {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            DefaultToolbarItem(kind: .search, placement: .automatic)
        }
        #else
        ToolbarItemGroup(placement: .automatic) {}
        #endif
    }
}

struct MediaGridView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var container: AppContainer

    @AppStorage(GridZoom.sizeKey) private var thumbnailSize: Double = GridZoom.defaultSize
    @AppStorage(GridZoom.viewModeKey) private var viewMode: LibraryViewMode = .grid
    /// Mirrors `thumbnailSize` so that changes from any source can animate the layout.
    @State private var layoutSize: Double?
    @State private var isDraggingSlider = false
    @State private var isDropTargeted = false
    @State private var keyMonitor = WindowKeyMonitor()
    @State private var contentWidth: CGFloat
    @AppStorage("aurora.fitThumbnails") private var fitThumbnails = false
    @State private var nativeItem: MediaLibraryItem?
    @State private var comparison: [MediaLibraryItem] = []
    @State private var scrollRequest = 0
    @State private var marquee = MarqueeSelection()
    @State private var viewportHeight: CGFloat = 0
    /// Resets itself when a drag ends or is cancelled.
    @GestureState private var isDragGestureActive = false
    var isSearchFocused: FocusState<Bool>.Binding

    private static let tileSpacing: CGFloat = 6
    private static let gridPadding: CGFloat = 16

    init(container: AppContainer, isSearchFocused: FocusState<Bool>.Binding) {
        self.container = container
        self.isSearchFocused = isSearchFocused
        _contentWidth = State(initialValue: container.lastLibraryWidth)
    }

    private var displayedItems: [MediaLibraryItem] {
        container.visibleMediaItems
    }

    /// Only for arrow-key movement. The grid sizes its own columns during layout, so reading
    /// the unobserved width here costs no re-render while the width changes.
    private var columnCount: Int {
        let usable = container.lastLibraryWidth - 2 * Self.gridPadding + Self.tileSpacing
        return max(1, Int(usable / (CGFloat(layoutSize ?? thumbnailSize) + Self.tileSpacing)))
    }

    private var selectedItem: MediaLibraryItem? {
        guard let url = container.selectedGridItemURL else { return nil }
        return container.visibleItem(for: url)
    }

    /// Computed with the item list, so title and status bar are right on the first frame.
    private var summary: LibrarySummary { container.visibleSummary }

    private var hasOrganizationFilter: Bool {
        container.selectedFolderFilterID != nil
            || container.selectedCollectionID != nil
            || container.selectedSmartCollection != nil
            || container.selectedTagName != nil
    }

    private var filteredFolder: IndexedFolderRecord? {
        guard let id = container.selectedFolderFilterID else { return nil }
        return container.indexedFolders.first { $0.id == id }
    }

    private var libraryTitle: String {
        filteredFolder?.displayName
            ?? String(localized: container.selectedDestination.titleKey, bundle: .main)
    }

    /// Chip text for collection, smart collection and tag filters. A folder filter is shown in the title instead.
    private var filterLabel: String? {
        if let smart = container.selectedSmartCollection { return smart.title }
        if let id = container.selectedCollectionID {
            return container.collections.first { $0.id == id }?.name ?? "Collection"
        }
        if let tag = container.selectedTagName { return "#\(tag)" }
        return nil
    }

    private var hasDestinationActions: Bool {
        let destination = container.selectedDestination
        if destination == .openedFiles { return !container.openedMediaItems.isEmpty }
        return destination.isProtectedVault && container.isVaultSectionUnlocked(destination)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                if filterLabel != nil || hasDestinationActions {
                    contextStrip
                }
                if let cloudFolder = filteredFolder, cloudFolder.isCloud, !container.isNetworkAvailable {
                    ContentUnavailableView {
                        Label("Connect to the internet to access \(cloudFolder.cloudProviderName)", systemImage: "icloud.slash")
                    } description: {
                        Text("AURORA doesn’t download or modify your cloud files while offline.")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if displayedItems.isEmpty {
                    if container.isSearching { Color.clear } else { emptyState }
                } else {
                    if viewMode == .list {
                        ListColumnHeader(
                            columns: ListColumns(width: contentWidth),
                            order: container.librarySortOrder,
                            select: { container.librarySortOrder = $0 }
                        )
                        Divider().opacity(colorScheme == .dark ? 0.5 : 1)
                    }
                    library
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .disabled(container.isSearching)
            .overlay(alignment: .top) {
                if container.isSearching {
                    ProgressView().progressViewStyle(.linear).accessibilityLabel("Searching")
                }
            }
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
                        .background(Color.accentColor.opacity(0.06))
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers: providers)
            }

            Divider()
            statusBar
        }
        .background(Color(nsColor: .textBackgroundColor))
        .sheet(isPresented: Binding(get: { !comparison.isEmpty }, set: { if !$0 { comparison = [] } })) {
            PhotoComparison(items: comparison, container: container)
        }
        .sheet(item: $nativeItem) { item in NativePreview(item: item) }
        .navigationTitle(libraryTitle)
        .navigationSubtitle(summary.count == 1 ? "1 item" : "\(summary.count) items")
        .toolbar { libraryToolbar }
        .toolbarBackground(Color(nsColor: .textBackgroundColor), for: .windowToolbar)
        .onAppear { installKeyboardShortcuts() }
        .onChange(of: thumbnailSize, initial: true) { _, size in
            // Never animate the mount itself: it would ease every tile of the incoming section.
            guard layoutSize != nil else {
                layoutSize = size
                return
            }
            // A slider drag tracks the pointer directly; every other change eases.
            withAnimation(isDraggingSlider ? nil : .easeOut(duration: 0.14)) {
                layoutSize = size
            }
        }
        .onDisappear { keyMonitor.stop() }
        // The revision changes exactly when the item list is recomputed; no array comparison needed.
        .onChange(of: container.visibleContentRevision, initial: true) { _, _ in
            container.pruneSelectionToVisible()
        }
    }

    // MARK: Library

    private var library: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Group {
                    if viewMode == .grid { grid } else { list }
                }
                // Fill the viewport, so a drag can begin below the last row.
                .frame(maxWidth: .infinity, minHeight: viewportHeight, alignment: .top)
                .contentShape(Rectangle())
                .background(MarqueeScrollProbe(marquee: marquee))
                .overlay(alignment: .topLeading) { MarqueeOverlay(marquee: marquee) }
                .simultaneousGesture(marqueeGesture)
                .coordinateSpace(.named("library"))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    container.lastLibraryWidth = width
                    // State changes only when the list view gains or loses a column.
                    if ListColumns(width: contentWidth) != ListColumns(width: width) {
                        withAnimation(InspectorMotion.animation) { contentWidth = width }
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
            .onDisappear { marquee.release() }
            .onChange(of: isDragGestureActive) { _, isActive in
                if !isActive { marquee.release() }
            }
            .onChange(of: marqueeContext) { _, _ in marquee.abort() }
            .onAppear { reveal(with: proxy) }
            .onChange(of: scrollRequest) { _, _ in reveal(with: proxy) }
            .onChange(of: viewMode) { _, _ in scrollRequest &+= 1 }
            .onChange(of: container.librarySortOrder) { _, _ in scrollRequest &+= 1 }
        }
    }

    /// A change here moves tiles around, so a drag in progress cannot carry on.
    private var marqueeContext: String {
        let folder = String(describing: container.selectedFolderFilterID)
        return "\(container.selectedDestination) \(folder) \(filterLabel ?? "") "
            + "\(container.librarySortOrder) \(container.searchQuery) \(thumbnailSize) \(viewMode)"
    }

    private var marqueeGesture: some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named("library"))
            .updating($isDragGestureActive) { _, isActive, _ in isActive = true }
            .onChanged { value in
                guard !marquee.isAborted else { return }
                // Begin once: `startLocation` can shift after the content scrolls.
                if marquee.start == nil {
                    leaveSearchField()
                    marquee.begin(
                        at: value.startLocation,
                        selection: Set(container.selectedGridItemURLs),
                        flags: NSEvent.modifierFlags,
                        onSelect: { applySelection($0) }
                    )
                }
                marquee.pointerMoved(to: value.location)
            }
            .onEnded { _ in marquee.release() }
    }

    /// Reaches `target` through the existing selection calls, in as few steps as possible.
    private func applySelection(_ target: Set<URL>) {
        var current = Set(container.selectedGridItemURLs)
        // Start over when that is cheaper than removing items one at a time (e.g. after ⌘A).
        if current.subtracting(target).count > target.count + 1,
           let anchor = target.first ?? current.first {
            container.selectSingle(anchor)
            current = [anchor]
        }
        // Additions first, so the selection is never briefly empty.
        for url in target.subtracting(current) { container.toggleSelection(url) }
        for url in current.subtracting(target) { container.toggleSelection(url) }
    }

    private func reveal(with proxy: ScrollViewProxy) {
        guard let url = container.selectedGridItemURL else { return }
        // Wait one turn so a freshly switched layout exists before scrolling.
        Task { @MainActor in proxy.scrollTo(url) }
    }

    private var showsSectionHeaders: Bool {
        if container.grouping != .folders { return container.grouping != .flat }
        let sections = container.visibleMediaSections
        // A lone section for the filtered folder would only repeat the window title.
        if sections.count == 1, let folder = filteredFolder, let section = sections.first,
           section.folderName == folder.displayName || section.folderPath == folder.displayName {
            return false
        }
        return sections.count > 1 || sections.first?.folderID != nil
    }

    private var grid: some View {
        let showHeaders = showsSectionHeaders
        // Adaptive columns are resolved by layout itself, so a width change and the matching
        // column change happen in the same animated pass.
        let columns = [GridItem(
            .adaptive(minimum: CGFloat(layoutSize ?? thumbnailSize)),
            spacing: Self.tileSpacing,
            alignment: .top
        )]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: Self.tileSpacing) {
            ForEach(container.visibleMediaSections) { section in
                Section {
                    ForEach(section.items) { item in
                        interactive(
                            MediaGridTile(
                                item: item, fit: fitThumbnails,
                                flag: item.mediaID.flatMap { container.reviewFlags[$0] },
                                isSelected: container.selectedGridItemURLs.contains(item.url),
                                thumbnailService: container.thumbnailService
                            )
                            .equatable(),
                            item: item
                        )
                    }
                } header: {
                    if showHeaders { FolderSectionHeader(section: section) }
                }
            }
        }
        .padding(.horizontal, Self.gridPadding)
        .padding(.bottom, Self.gridPadding)
        .padding(.top, showHeaders ? 0 : Self.gridPadding)
    }

    private var list: some View {
        let showHeaders = showsSectionHeaders
        let columns = ListColumns(width: contentWidth)
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(container.visibleMediaSections) { section in
                Section {
                    ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                        interactive(
                            MediaListRow(
                                item: item,
                                columns: columns,
                                isAlternate: !index.isMultiple(of: 2),
                                isSelected: container.selectedGridItemURLs.contains(item.url),
                                thumbnailService: container.thumbnailService,
                                onToggleFavorite: { container.toggleFavorite(for: item.url) }
                            ),
                            item: item
                        )
                    }
                } header: {
                    if showHeaders {
                        FolderSectionHeader(section: section)
                            .padding(.horizontal, ListColumns.inset)
                    }
                }
            }
        }
        .padding(.bottom, 6)
    }

    /// Selection, opening, context menu and accessibility shared by tiles and rows.
    private func interactive(_ content: some View, item: MediaLibraryItem) -> some View {
        content
            // Content coordinates do not change on scroll, so this only fires on relayout.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("library")) } action: {
                marquee.frames[item.url] = $0
            }
            .onAppear { marquee.appeared(item.url) }
            .onDisappear { marquee.disappeared(item.url) }
            .modifier(MediaItemAccessibility(
                item: item,
                isSelected: container.selectedGridItemURLs.contains(item.url),
                open: { container.openMediaItem(item) },
                toggleFavorite: { container.toggleFavorite(for: item.url) }
            ))
            // Simultaneous, so a single click selects without waiting out the double-click delay.
            .onTapGesture {
                leaveSearchField()
                handleClick(on: item)
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                guard !marquee.blocksClicks,
                      NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty else { return }
                container.openMediaItem(item)
            })
            .contextMenu { DeferredMenuContent { itemContextMenu(for: item) } }
    }

    private func handleClick(on item: MediaLibraryItem) {
        guard !marquee.blocksClicks else { return }
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift) && !flags.contains(.command) {
            container.selectRange(to: item.url, in: displayedItems)
        } else if flags.contains(.command) {
            container.toggleSelection(item.url)
        } else {
            container.selectSingle(item.url)
        }
    }

    private var emptyState: some View {
        let query = container.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return ContentUnavailableView {
            Label(
                query.isEmpty ? "No Matching Items" : "No Results for “\(query)”",
                systemImage: query.isEmpty ? "line.3.horizontal.decrease.circle" : "magnifyingglass"
            )
        } description: {
            Text(hasOrganizationFilter
                ? "Nothing matches with the active filter."
                : "Try a filename, tag or words from an indexed photo.")
        } actions: {
            if !container.searchQuery.isEmpty {
                Button("Clear Search") { container.updateSearchQuery("") }
                    .buttonStyle(.borderedProminent)
            }
            if hasOrganizationFilter {
                Button("Clear Filters") { container.clearOrganizationFilters() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        if container.selectedFolderFilterID != nil {
            ToolbarItem(placement: .navigation) {
                Button {
                    container.selectedFolderFilterID = nil
                } label: {
                    Label("Show All Folders", systemImage: "chevron.backward")
                }
                .help("Show All Folders")
            }
        }

        // Zoom
        // Always present: an item that comes and goes would shift its neighbours.
        ToolbarItemGroup(placement: .automatic) {
            Slider(value: $thumbnailSize, in: GridZoom.range) {
                Text("Thumbnail size")
            } onEditingChanged: { editing in
                isDraggingSlider = editing
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 90)
            .disabled(viewMode != .grid)
            .help("Thumbnail size")

            Picker("View", selection: $viewMode) {
                Image(systemName: "square.grid.2x2")
                    .accessibilityLabel("Grid")
                    .tag(LibraryViewMode.grid)
                Image(systemName: "list.bullet")
                    .accessibilityLabel("List")
                    .tag(LibraryViewMode.list)
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("View mode")
            .help("Toggle Grid or List view")

            Menu {
                Picker("Group by", selection: $container.grouping) {
                    ForEach(LibraryGrouping.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                if container.grouping != .folders && container.grouping != .flat {
                    Toggle("Prefer capture date when available", isOn: $container.useCaptureDate)
                }
                if viewMode == .grid { Toggle("Show uncropped thumbnails", isOn: $fitThumbnails) }
                Section("Sort By") {
                    sortMenuItem("Name (A–Z)", order: .nameAsc)
                    sortMenuItem("Name (Z–A)", order: .nameDesc)
                    sortMenuItem("Date Modified (Newest)", order: .modifiedDesc)
                    sortMenuItem("Date Modified (Oldest)", order: .modifiedAsc)
                    sortMenuItem("Size (Largest)", order: .sizeDesc)
                    sortMenuItem("Size (Smallest)", order: .sizeAsc)
                    sortMenuItem("Media Type", order: .typeAsc)
                }
                if viewMode == .grid {
                    Picker("Thumbnail Size", selection: $thumbnailSize) {
                        Text("Small").tag(104.0)
                        Text("Medium").tag(148.0)
                        Text("Large").tag(212.0)
                    }
                    .pickerStyle(.inline)
                }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
            .help("Sort order")
        }

        // Library and import
        if !container.selectedDestination.isProtectedVault {
            ToolbarClusterBreak()
            LibraryImportToolbar(container: container)
        }

        selectionToolbar

        ToolbarClusterBreak()

        // Claims the search field's place, so the Inspector button lands after it.
        SearchToolbarSlot()
        ToolbarClusterBreak()
    }

    /// Kept apart so the main builder stays within its ten-item limit.
    @ToolbarContentBuilder
    private var selectionToolbar: some ToolbarContent {
        if !container.isSearching && !container.selectedGridItemURLs.isEmpty {
            ToolbarClusterBreak()
            ToolbarItemGroup(placement: .automatic) {
                selectionActions
            }
        }
    }

    @ViewBuilder
    private var selectionActions: some View {
        let items = container.selectedGridItems
        switch container.selectedDestination {
        case .recentlyDeleted:
            Button {
                if items.count == 1, let item = items.first {
                    container.restoreFromRecentlyDeleted(item)
                } else {
                    container.restoreFromRecentlyDeleted(items)
                }
            } label: {
                Label("Restore", systemImage: "arrow.uturn.backward")
            }
            .disabled(items.isEmpty)
            .help("Restore")
        case .hidden:
            shareLink(for: items)
            trashButton(for: items)
        default:
            favoriteButton(for: items)
            shareLink(for: items)
            trashButton(for: items)
        }
    }

    private func shareLink(for items: [MediaLibraryItem]) -> some View {
        ShareLink(items: items.map(\.url)) {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        .disabled(items.isEmpty)
        .help("Share")
    }

    private func favoriteButton(for items: [MediaLibraryItem]) -> some View {
        let isFavorite = !items.isEmpty && items.allSatisfy(\.isFavorite)
        let title = isFavorite ? "Remove from Favorites" : "Add to Favorites"

        return Button {
            if items.count == 1, let item = items.first {
                container.toggleFavorite(for: item.url)
            } else {
                // The same rule as the context menu, which ignores unindexed items.
                container.setFavorite(!container.selection.allFavorite, for: items)
            }
        } label: {
            Label(title, systemImage: isFavorite ? "heart.fill" : "heart")
                .foregroundStyle(isFavorite ? Color.red : Color.primary)
        }
        .disabled(!items.contains { $0.mediaID != nil })
        .help(title)
    }

    /// Both paths go through the existing confirmation alerts.
    private func trashButton(for items: [MediaLibraryItem]) -> some View {
        Button {
            if items.count == 1, let item = items.first {
                container.itemToTrash = item
                container.isTrashConfirmPresented = true
            } else {
                container.itemsToTrash = items
                container.isBatchTrashConfirmPresented = true
            }
        } label: {
            Label("Delete", systemImage: "trash")
        }
        .disabled(items.isEmpty || items.contains { container.isCloudURL($0.url) })
        .help("Move to Recently Deleted")
    }

    /// Only present while a filter, vault section or Opened Files needs its own actions.
    private var contextStrip: some View {
        HStack(spacing: 10) {
            if let filterLabel {
                Button {
                    container.clearOrganizationFilters()
                } label: {
                    HStack(spacing: 4) {
                        Text(filterLabel).lineLimit(1)
                        Image(systemName: "xmark.circle.fill")
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                }
                .buttonStyle(.plain)
                .help("Clear active filter")
                .accessibilityLabel("Clear filter \(filterLabel)")
            }

            Spacer(minLength: 0)

            destinationActions
        }
        .padding(.horizontal, Self.gridPadding)
        .padding(.top, 8)
    }

    @ViewBuilder
    private var destinationActions: some View {
        let destination = container.selectedDestination
        Group {
            if destination.isProtectedVault && container.isVaultSectionUnlocked(destination) {
                Button {
                    container.isChangeVaultPasswordPresented = true
                } label: {
                    Label("Password…", systemImage: "key")
                }
                .help("Change vault password")

                if destination == .recentlyDeleted && !container.recentlyDeletedMediaItems.isEmpty {
                    Button(role: .destructive) {
                        container.isEmptyRecentlyDeletedConfirmPresented = true
                    } label: {
                        Label("Empty", systemImage: "trash.slash")
                    }
                    .help("Empty Recently Deleted")
                }

                Button {
                    container.lockVault(destination)
                } label: {
                    Label("Lock", systemImage: "lock.fill")
                }
                .help("Lock this section")
            }

            if destination == .openedFiles && !container.openedMediaItems.isEmpty {
                Button(role: .destructive) {
                    container.clearOpenedFiles()
                } label: {
                    Label("Clear", systemImage: "xmark.circle")
                }
                .help("Clear all individually opened files")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    @ViewBuilder
    private func itemContextMenu(for item: MediaLibraryItem) -> some View {
        if container.selectedGridItemURLs.count > 1 && container.selectedGridItemURLs.contains(item.url) {
            batchContextMenu(clicked: item)
        } else {
            singleContextMenu(for: item)
        }
    }

    @ViewBuilder
    private func batchContextMenu(clicked item: MediaLibraryItem) -> some View {
        let selection = container.selection
        let count = selection.items.count
        if !container.selectedDestination.isProtectedVault, (2...4).contains(count),
           selection.items.allSatisfy({ $0.kind == .photo }) {
            Button("Compare Photos…") { comparison = selection.items }
        }
        Button(item.kind == .video ? "Play" : "View") {
            container.openMediaItem(item)
        }
        Divider()
        switch container.selectedDestination {
        case .recentlyDeleted:
            Button("Restore \(count) Items") {
                container.restoreFromRecentlyDeleted(container.selectedGridItems)
            }
            Button("Remove \(count) Items from Library…", role: .destructive) {
                container.itemsToPermanentlyDelete = container.selectedGridItems
                container.isBatchPermanentDeleteConfirmPresented = true
            }
        case .hidden:
            Button("Unhide \(count) Items") {
                container.unhideMediaItems(container.selectedGridItems)
            }
            batchTrashButton(count: count)
        case .openedFiles:
            Button("Reveal \(count) Items in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(container.selectedGridItems.map(\.url))
            }
            Button("Remove \(count) Items from Opened", role: .destructive) {
                container.removeFromOpenedFiles(container.selectedGridItems)
            }
        default:
            if selection.hasIndexed {
                Button(selection.allFavorite ? "Unfavorite \(count) Items" : "Favorite \(count) Items") {
                    container.setFavorite(!selection.allFavorite, for: container.selectedGridItems)
                }
                Menu("Add \(count) Items to Collection") {
                    ForEach(container.collections) { col in
                        Button(col.name) {
                            container.addMediaItems(container.selectedGridItems, toCollection: col.id)
                        }
                    }
                    Divider()
                    Button("New Collection…") {
                        container.isCreateCollectionSheetPresented = true
                    }
                }
                Button("Tag \(count) Items in Inspector…") {
                    container.isInspectorPresented = true
                }
                Divider()
                Button("Hide \(count) Items") {
                    container.hideMediaItems(container.selectedGridItems)
                }
                .disabled(container.selectedGridItemURLs.contains { container.isCloudURL($0) })
            }
            Button("Batch Rename \(count) Items…") {
                container.isBatchRenamePresented = true
            }
            batchTrashButton(count: count)
        }
    }

    private func batchTrashButton(count: Int) -> some View {
        Button("Move \(count) Items to Recently Deleted…", role: .destructive) {
            container.itemsToTrash = container.selectedGridItems
            container.isBatchTrashConfirmPresented = true
        }
        .disabled(container.selectedGridItemURLs.contains { container.isCloudURL($0) })
    }

    @ViewBuilder
    private func singleContextMenu(for item: MediaLibraryItem) -> some View {
        Button(item.kind == .video ? "Play" : "View") {
            container.openMediaItem(item)
        }
        if container.selectedDestination == .recentlyDeleted {
            Divider()
            Button("Restore") {
                container.restoreFromRecentlyDeleted(item)
            }
            Button("Remove from Library…", role: .destructive) {
                container.itemsToPermanentlyDelete = [item]
                container.isBatchPermanentDeleteConfirmPresented = true
            }
        } else if container.selectedDestination == .hidden {
            Divider()
            Button("Unhide") {
                container.unhideMediaItem(item)
            }
            Button("Move to Recently Deleted…", role: .destructive) {
                container.itemToTrash = item
                container.isTrashConfirmPresented = true
            }
            .disabled(container.isCloudURL(item.url))
        } else if container.selectedDestination == .openedFiles {
            Divider()
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
            Button("Remove from Opened", role: .destructive) {
                container.removeFromOpenedFiles(item)
            }
        } else {
            if item.mediaID != nil {
                if item.kind == .video || ImageAdjustmentEngine.isRAWURL(item.url) {
                    Button(item.kind == .video ? "System Player & Picture in Picture…" : "Inspect RAW at 100%…") {
                        guard !container.isProtectedLibraryURL(item.url) else { return }
                        container.videoEngine?.pause()
                        nativeItem = item
                    }
                }
                if let id = item.mediaID, let db = container.database {
                    if item.kind == .photo {
                        Button("Compare Similar Photos…") {
                            Task {
                                do {
                                    let ids = try await Task.detached { try db.similarPhotos(id) }.value
                                    let matches = ([id] + ids).compactMap { key in container.allMediaItems.first { $0.mediaID == key } }
                                    if matches.first?.mediaID == id && matches.count > 1 { comparison = matches }
                                    else { container.lastErrorMessage = "No close matches. Run Index New Media in Settings first." }
                                } catch { container.lastErrorMessage = error.localizedDescription }
                            }
                        }
                    }
                    if let partner = try? db.pairedMedia(id), let other = container.allMediaItems.first(where: { $0.mediaID == partner }) {
                        Button(item.kind == .photo ? "Play Live Photo Motion" : "View Live Photo Still") {
                            if let current = container.allMediaItems.first(where: { $0.mediaID == other.mediaID }) { container.openMediaItem(current) }
                        }
                    }
                }
                if item.kind == .photo { PhotoReviewMenu(container: container, item: item) }
                Button(item.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
                    container.toggleFavorite(for: item.url)
                }
                Menu("Add to Collection") {
                    if container.collections.isEmpty {
                        Text("No collections yet")
                    } else {
                        let memberIDs = container.collectionIDs(for: item.url)
                        ForEach(container.collections) { col in
                            Button {
                                if memberIDs.contains(col.id) {
                                    container.removeMedia(url: item.url, fromCollection: col.id)
                                } else {
                                    container.addMedia(url: item.url, toCollection: col.id)
                                }
                            } label: {
                                HStack {
                                    Text(col.name)
                                    if memberIDs.contains(col.id) {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    Button("New Collection…") {
                        container.isCreateCollectionSheetPresented = true
                    }
                }
            }
            Divider()
            if item.mediaID != nil {
                Button("Hide") {
                    container.hideMediaItem(item)
                }
                .disabled(container.isCloudURL(item.url))
            }
            Button("Rename…") {
                container.itemToRename = item
            }
            .disabled(container.isCloudURL(item.url))
            Button("Move to Recently Deleted…", role: .destructive) {
                container.itemToTrash = item
                container.isTrashConfirmPresented = true
            }
            .disabled(container.isCloudURL(item.url))
        }
    }

    private func sortMenuItem(_ title: LocalizedStringKey, order: MediaSortOrder) -> some View {
        Toggle(title, isOn: Binding(
            get: { container.librarySortOrder == order },
            set: { _ in container.librarySortOrder = order }
        ))
    }

    // MARK: Status bar

    private var statusBar: some View {
        HStack(spacing: 12) {
            Text("\(summary.count) items · \(summary.photos) photos · \(summary.videos) videos · \(summary.sizeLabel)")
                .lineLimit(1)

            let selection = container.selection
            if selection.items.count > 1 {
                Text("Selected: \(selection.items.count) (\(ByteCountFormatter.string(fromByteCount: selection.totalBytes, countStyle: .file)))")
                    .lineLimit(1)
            } else if let item = selectedItem {
                Text("Selected: 1 · \(item.fileName) (\(item.fileSizeLabel))")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(-1)
            }

            if let progress = container.indexingProgress {
                Spacer(minLength: 0)
                ProgressView().controlSize(.mini)
                Text("Indexing \(progress.folderName)… \(progress.scannedCount)")
                    .lineLimit(1)
            } else {
                // Shown only if it fits, decided during layout rather than from stored width.
                ViewThatFits(in: .horizontal) {
                    Text("Drop folders to add • Double-click to open")
                        .foregroundStyle(AuroraDesignTokens.Palette.quietText)
                        .lineLimit(1)
                        .fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }

        let (stream, continuation) = AsyncStream.makeStream(of: (Int, URL?).self)
        for (index, provider) in fileProviders.enumerated() {
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { @Sendable data, _ in
                continuation.yield((index, data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) }))
            }
        }

        let expected = fileProviders.count
        Task { @MainActor in
            var results: [(Int, URL?)] = []
            for await result in stream {
                results.append(result)
                if results.count == expected { break }
            }
            continuation.finish()
            let urls = results.sorted { $0.0 < $1.0 }.compactMap(\.1)
            if !urls.isEmpty {
                container.handleDroppedURLs(urls)
            }
        }
        return true
    }

    // MARK: Selection and keyboard

    private func leaveSearchField() {
        guard isSearchFocused.wrappedValue else { return }
        isSearchFocused.wrappedValue = false
        // The toolbar search field can keep first responder after the focus state clears.
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    private func installKeyboardShortcuts() {
        keyMonitor.start { event in
            // WindowKeyMonitor already skips text views; the focus check covers the search field explicitly.
            guard container.isShowingMediaGrid, !container.isSearching, !isSearchFocused.wrappedValue else { return false }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            // The View menu owns ⌘=, ⌘− and ⌘0. This adds ⌘+ (⇧⌘= or a dedicated + key).
            if viewMode == .grid, flags.subtracting(.shift) == .command,
               event.charactersIgnoringModifiers == "+" {
                thumbnailSize = GridZoom.larger(than: thumbnailSize)
                return true
            }
            let items = displayedItems
            guard !items.isEmpty else { return false }
            if event.window === NSApp.mainWindow, !event.isARepeat {
                let selected = container.selectedGridItems
                if !selected.isEmpty {
                    if container.currentBinding(for: .copySelectedMedia).matches(event) {
                        copySelectedMedia(selected)
                        return true
                    }
                    if container.currentBinding(for: .moveToRecentlyDeleted).matches(event),
                       container.selectedDestination != .recentlyDeleted,
                       container.selectedDestination != .openedFiles {
                        let trashable = selected.filter { $0.mediaID != nil }
                        guard !trashable.isEmpty else { return false }
                        container.moveToRecentlyDeleted(trashable)
                        return true
                    }
                }
            }
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "a" {
                container.selectAllVisible()
                return true
            }
            guard flags.isEmpty else { return false }
            switch event.keyCode {
            case 53: // Escape
                guard container.selectedGridItemURLs.count > 1 else { return false }
                container.collapseSelection()
            case 36, 49: // Return or Space
                if !event.isARepeat { container.openMediaItem(selectedItem ?? items[0]) }
            case 123: moveHorizontally(by: -1, in: items)
            case 124: moveHorizontally(by: 1, in: items)
            case 126: moveVertically(by: -1, in: items)
            case 125: moveVertically(by: 1, in: items)
            default: return false
            }
            return true
        }
    }

    private func copySelectedMedia(_ items: [MediaLibraryItem]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(items.map { $0.url as NSURL })
    }

    private func select(_ url: URL) {
        container.selectSingle(url)
        scrollRequest &+= 1
    }

    private func moveHorizontally(by delta: Int, in items: [MediaLibraryItem]) {
        guard let index = items.firstIndex(where: { $0.url == container.selectedGridItemURL }) else {
            select(items[0].url)
            return
        }
        select(items[min(max(index + delta, 0), items.count - 1)].url)
    }

    /// Moves one visual row, keeping the column, including across folder sections.
    private func moveVertically(by direction: Int, in items: [MediaLibraryItem]) {
        guard viewMode == .grid else {
            moveHorizontally(by: direction, in: items)
            return
        }
        let sections = container.visibleMediaSections
        let columns = columnCount
        for (sectionIndex, section) in sections.enumerated() {
            guard let index = section.items.firstIndex(where: { $0.url == container.selectedGridItemURL })
            else { continue }
            let column = index % columns
            let row = index / columns
            let lastRow = (section.items.count - 1) / columns
            let targetRow = row + direction

            if (0...lastRow).contains(targetRow) {
                select(section.items[min(targetRow * columns + column, section.items.count - 1)].url)
                return
            }
            let neighbor = sectionIndex + direction
            guard sections.indices.contains(neighbor), !sections[neighbor].items.isEmpty else { return }
            let next = sections[neighbor].items
            let rowStart = direction > 0 ? 0 : (next.count - 1) / columns * columns
            select(next[min(rowStart + column, next.count - 1)].url)
            return
        }
        select(items[0].url)
    }
}

/// Builds a menu in its own `body`, keeping that work out of each tile's render pass.
private struct DeferredMenuContent<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

struct LibrarySummary {
    var count = 0
    var photos = 0
    var videos = 0
    var sizeLabel = ""

    init(_ items: [MediaLibraryItem]) {
        var bytes: Int64 = 0
        for item in items {
            if item.kind == .photo { photos += 1 }
            if item.kind == .video { videos += 1 }
            bytes += item.fileSizeBytes
        }
        count = items.count
        sizeLabel = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct MediaGridTile: View, Equatable {
    @Environment(\.colorScheme) private var colorScheme
    /// Skips the tile's body unless what it shows has changed. Its own state still updates it.
    nonisolated static func == (lhs: MediaGridTile, rhs: MediaGridTile) -> Bool {
        lhs.item == rhs.item && lhs.fit == rhs.fit && lhs.flag == rhs.flag && lhs.isSelected == rhs.isSelected
    }

    let item: MediaLibraryItem
    let fit: Bool
    let flag: ReviewFlag?
    let isSelected: Bool
    let thumbnailService: ThumbnailService

    @State private var thumbnail: CGImage?
    @State private var durationSeconds: Double?
    @State private var loadedURL: URL?
    @State private var isHovering = false
    @Environment(\.folderAccessGeneration) private var accessGeneration

    private static let pixelSize = 480

    private var displayImage: CGImage? {
        thumbnail ?? (item.kind == .photo
            ? thumbnailService.cachedThumbnail(for: item.url, maxPixelSize: Self.pixelSize)
            : VideoThumbnailLoader.shared.cachedPreview(for: item.url)?.image)
    }

    private var displayDuration: Double? {
        guard item.kind == .video else { return nil }
        return durationSeconds ?? VideoThumbnailLoader.shared.cachedPreview(for: item.url)?.duration
    }

    var body: some View {
        Color(nsColor: .quaternaryLabelColor)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image = displayImage {
                    Image(decorative: image, scale: 1.0, orientation: .up)
                        .resizable()
                        .aspectRatio(contentMode: fit ? .fit : .fill)
                        .allowsHitTesting(false)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: item.kind == .video ? "film" : "photo")
                            .font(.system(size: 24, weight: .light))
                        Text(item.fileName)
                            .font(.system(size: 9.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 6)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .clipped()
            .overlay {
                Rectangle()
                    .fill(AuroraDesignTokens.Palette.thumbnailHoverWash)
                    .opacity(isHovering ? 1 : 0)
                    .allowsHitTesting(false)
            }
            // Badges are overlays of the square, so they cannot drift with a .fill image.
            .overlay(alignment: .topLeading) {
                HStack(spacing: 4) {
                    if let flag {
                        Image(systemName: flag == .pick ? "flag.fill" : "xmark.circle.fill")
                            .foregroundStyle(flag == .pick ? Color.mint : Color.orange)
                            .accessibilityLabel(flag == .pick ? "Pick" : "Rejected")
                    }
                    if item.isFavorite {
                        Image(systemName: "heart.fill").foregroundStyle(.red)
                    }
                    if item.isMissing {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
                .font(.system(size: 11, weight: .bold))
                .shadow(color: .black.opacity(0.5), radius: 1.5, y: 1)
                .padding(6)
            }
            .overlay(alignment: .bottomLeading) {
                if item.kind == .video {
                    Text(displayDuration.map { VideoMetadata.formatTime($0) } ?? item.url.pathExtension.uppercased())
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.black.opacity(0.6)))
                        .padding(5)
                }
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white, Color.accentColor)
                    .shadow(color: .black.opacity(colorScheme == .light ? 0.4 : 0), radius: 1.5, y: 0.5)
                    .padding(5)
                    .opacity(isSelected ? 1 : 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isSelected ? AnyShapeStyle(Color.accentColor)
                            : AnyShapeStyle(isHovering ? AuroraDesignTokens.Palette.thumbnailHoverBorder : AuroraDesignTokens.Palette.thumbnailBorder),
                        lineWidth: isSelected ? 3 : 1
                    )
            }
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(AuroraDesignTokens.Palette.selectionInnerRing, lineWidth: 1)
                        .padding(3)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .help(item.fileName)
            .task(id: ThumbnailRequest(url: item.url, accessGeneration: accessGeneration)) {
                // An access change only retries thumbnails that are still blank.
                guard thumbnail == nil || loadedURL != item.url else { return }
                if item.kind == .photo {
                    let image = try? await thumbnailService.thumbnail(for: item.url, maxPixelSize: Self.pixelSize)
                    guard !Task.isCancelled else { return }
                    thumbnail = image
                } else {
                    let preview = await VideoThumbnailLoader.shared.preview(for: item.url)
                    guard !Task.isCancelled else { return }
                    thumbnail = preview.image
                    durationSeconds = preview.duration
                }
                loadedURL = item.url
            }
    }
}

private struct FolderSectionHeader: View {
    let section: MediaFolderSection

    /// The location above this folder, or nil when the path would only repeat its name.
    private var parentPath: String? {
        guard var path = section.folderPath, !path.isEmpty, path != section.folderName else { return nil }
        for separator in [" / ", "/"] where path.hasSuffix(separator + section.folderName) {
            path.removeLast(separator.count + section.folderName.count)
            break
        }
        return path.isEmpty || path == section.folderName ? nil : path
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: section.id.hasPrefix("date-") ? "calendar" : (section.folderID != nil ? "folder.fill" : "photo.stack"))
                .foregroundStyle(Color.accentColor)
            Text(section.folderName)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .layoutPriority(1)
            Text("\(section.items.count)")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(Capsule().fill(AuroraDesignTokens.Palette.countFill))
            if let path = parentPath {
                Text(path)
                    .font(.system(size: 10.5))
                    .foregroundStyle(AuroraDesignTokens.Palette.quietText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path)
            }
            Rectangle()
                .fill(AuroraDesignTokens.Palette.hairline)
                .frame(height: 1)
        }
        .padding(.top, 16)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Column widths shared by the header and rows; narrow windows drop the least useful columns.
private struct ListColumns: Equatable {
    static let inset: CGFloat = 14
    static let spacing: CGFloat = 12
    static let thumbnail: CGFloat = 44
    static let type: CGFloat = 52
    static let dimensions: CGFloat = 90
    static let size: CGFloat = 76
    static let modified: CGFloat = 132
    static let favorite: CGFloat = 24

    let showsType: Bool
    let showsDimensions: Bool

    init(width: CGFloat) {
        showsType = width >= 580
        showsDimensions = width >= 700
    }
}

private struct ListColumnHeader: View {
    let columns: ListColumns
    let order: MediaSortOrder
    let select: (MediaSortOrder) -> Void

    var body: some View {
        HStack(spacing: ListColumns.spacing) {
            Color.clear.frame(width: ListColumns.thumbnail, height: 1)
            column("Name", primary: .nameAsc, secondary: .nameDesc)
                .frame(maxWidth: .infinity, alignment: .leading)
            if columns.showsType {
                column("Type", primary: .typeAsc, secondary: nil)
                    .frame(width: ListColumns.type, alignment: .leading)
            }
            if columns.showsDimensions {
                Text("Dimensions")
                    .frame(width: ListColumns.dimensions, alignment: .leading)
            }
            column("Size", primary: .sizeDesc, secondary: .sizeAsc)
                .frame(width: ListColumns.size, alignment: .trailing)
            column("Modified", primary: .modifiedDesc, secondary: .modifiedAsc)
                .frame(width: ListColumns.modified, alignment: .trailing)
            Color.clear.frame(width: ListColumns.favorite, height: 1)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, ListColumns.inset)
        .frame(height: 26)
    }

    /// First click applies `primary`; clicking the active column flips to `secondary`.
    private func column(_ title: LocalizedStringKey, primary: MediaSortOrder, secondary: MediaSortOrder?) -> some View {
        let isActive = order == primary || order == secondary
        let isAscending = order == .nameAsc || order == .sizeAsc || order == .modifiedAsc || order == .typeAsc
        return Button {
            select(order == primary ? secondary ?? primary : primary)
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if isActive {
                    Image(systemName: isAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
            }
            .foregroundStyle(isActive ? Color.primary : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isActive ? (isAscending ? "Ascending" : "Descending") : "")
    }
}

private struct MediaListRow: View {
    let item: MediaLibraryItem
    let columns: ListColumns
    let isAlternate: Bool
    let isSelected: Bool
    let thumbnailService: ThumbnailService
    let onToggleFavorite: () -> Void

    @State private var isHovering = false

    private var fill: AuroraDesignTokens.AdaptiveStyle {
        if isSelected { return AuroraDesignTokens.Palette.rowSelected }
        if isHovering { return AuroraDesignTokens.Palette.rowHover }
        return isAlternate ? AuroraDesignTokens.Palette.rowStripe : AuroraDesignTokens.Palette.rowPlain
    }

    var body: some View {
        HStack(spacing: ListColumns.spacing) {
            MediaThumbnailView(item: item, thumbnailService: thumbnailService, maxPixelSize: 96, contentMode: .fill)
                .frame(width: ListColumns.thumbnail, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

            HStack(spacing: 6) {
                Text(item.fileName)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if item.isMissing {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .help("File missing on disk")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Group {
                if columns.showsType {
                    Text(item.kind == .video ? "Video" : "Photo")
                        .frame(width: ListColumns.type, alignment: .leading)
                }
                if columns.showsDimensions {
                    Text(item.dimensionsLabel ?? "—")
                        .frame(width: ListColumns.dimensions, alignment: .leading)
                }
                Text(item.fileSizeLabel)
                    .frame(width: ListColumns.size, alignment: .trailing)
                Text(item.modifiedAt?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                    .frame(width: ListColumns.modified, alignment: .trailing)
            }
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)

            Button(action: onToggleFavorite) {
                Image(systemName: item.isFavorite ? "heart.fill" : "heart")
                    .foregroundStyle(item.isFavorite ? Color.red : Color.secondary.opacity(0.6))
            }
            .buttonStyle(.plain)
            .frame(width: ListColumns.favorite)
            .disabled(item.mediaID == nil)
            .opacity(item.mediaID != nil ? 1 : 0.25)
        }
        .padding(.horizontal, ListColumns.inset)
        .frame(height: 40)
        .background(fill)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }
}

// MARK: - Marquee Selection

/// Drag state and tile frames. Only `rect` is observed, so dragging redraws the
/// rectangle alone and frame updates never re-run the grid's body.
@MainActor
@Observable
private final class MarqueeSelection {
    private(set) var rect: CGRect?
    @ObservationIgnored var frames: [URL: CGRect] = [:]
    @ObservationIgnored private(set) var start: CGPoint?
    @ObservationIgnored private var visible: Set<URL> = []
    /// Tiles scrolled away mid-drag still count until the drag ends.
    @ObservationIgnored private var leaving: Set<URL> = []
    @ObservationIgnored private var snapshot: Set<URL> = []
    @ObservationIgnored private var flags: NSEvent.ModifierFlags = []
    @ObservationIgnored private var lastTarget: Set<URL>?
    @ObservationIgnored private var endedAt: TimeInterval = 0
    @ObservationIgnored private var onSelect: ((Set<URL>) -> Void)?
    @ObservationIgnored private var scrollTask: Task<Void, Never>?
    /// Fills the scroll content, so its coordinates match the "library" space.
    @ObservationIgnored weak var probe: NSView?
    /// Set when the content changes mid-drag; the rest of that drag is ignored.
    @ObservationIgnored private(set) var isAborted = false

    private static let edgeBand: CGFloat = 44
    private static let minSpeed: CGFloat = 60
    private static let maxSpeed: CGFloat = 1600

    /// Stops the mouse-up of a drag from also counting as a click.
    var blocksClicks: Bool {
        start != nil || ProcessInfo.processInfo.systemUptime - endedAt < 0.15
    }

    func appeared(_ url: URL) {
        visible.insert(url)
        leaving.remove(url)
    }

    func disappeared(_ url: URL) {
        if start == nil { visible.remove(url) } else { leaving.insert(url) }
    }

    func begin(
        at point: CGPoint,
        selection: Set<URL>,
        flags: NSEvent.ModifierFlags,
        onSelect: @escaping (Set<URL>) -> Void
    ) {
        self.onSelect = onSelect
        start = point
        snapshot = selection
        self.flags = flags
        lastTarget = nil
    }

    func pointerMoved(to point: CGPoint) {
        update(to: pointer()?.point ?? point)
        if scrollTask == nil, (pointer()?.speed ?? 0) != 0 { startScrolling() }
    }

    private func update(to point: CGPoint) {
        if let target = drag(to: point) { onSelect?(target) }
    }

    /// The mouse in content coordinates, and the scroll speed it asks for (points per second).
    private func pointer() -> (point: CGPoint, speed: CGFloat)? {
        guard let probe, let window = probe.window, let scroll = probe.enclosingScrollView else { return nil }
        let inWindow = window.mouseLocationOutsideOfEventStream
        let clip = scroll.contentView
        let y = clip.convert(inWindow, from: nil).y
        let fromMin = y - clip.bounds.minY
        let fromMax = clip.bounds.maxY - y
        let insets = clip.contentInsets
        let fromTop = (clip.isFlipped ? fromMin : fromMax) - insets.top
        let fromBottom = (clip.isFlipped ? fromMax : fromMin) - insets.bottom

        // 0 at the inner side of the band, 1 at the edge, 2 one band beyond it.
        func speed(_ distance: CGFloat) -> CGFloat {
            let depth = (Self.edgeBand - distance) / Self.edgeBand
            guard depth > 0 else { return 0 }
            let t = min(depth / 2, 1)
            return Self.minSpeed + (Self.maxSpeed - Self.minSpeed) * t * t
        }
        let velocity = fromTop < fromBottom ? -speed(fromTop) : speed(fromBottom)
        return (probe.convert(inWindow, from: nil), velocity)
    }

    /// Runs only while the pointer is in an edge band, including when it is held still.
    private func startScrolling() {
        scrollTask = Task { @MainActor [weak self] in
            var last = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled, let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let elapsed = min(now - last, 1.0 / 30)
                last = now
                if !self.step(elapsed) { break }
            }
            // A cancelled task must not clear a newer one.
            if !Task.isCancelled { self?.scrollTask = nil }
        }
    }

    private func step(_ elapsed: TimeInterval) -> Bool {
        // The button check covers a mouse-up that never reached the gesture.
        guard start != nil, NSEvent.pressedMouseButtons & 1 != 0,
              let speed = pointer()?.speed, speed != 0,
              let scroll = probe?.enclosingScrollView else { return false }
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y += (clip.isFlipped ? speed : -speed) * CGFloat(elapsed)
        let origin = clip.constrainBoundsRect(bounds).origin
        if origin != clip.bounds.origin {
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
        }
        // Also at the very end, to pick up tiles that reported their frames late.
        if let point = pointer()?.point { update(to: point) }
        return true
    }

    private func stopScrolling() {
        scrollTask?.cancel()
        scrollTask = nil
    }

    /// The mouse is up, or the view is gone.
    func release() {
        end()
        // After an aborted drag, this mouse-up must not count as a click either.
        if isAborted { endedAt = ProcessInfo.processInfo.systemUptime }
        isAborted = false
    }

    func abort() {
        guard start != nil else { return }
        end()
        isAborted = true
    }

    /// Returns the new selection, or nil if it has not changed since the last move.
    func drag(to point: CGPoint) -> Set<URL>? {
        guard let start else { return nil }
        let box = CGRect(
            x: min(start.x, point.x), y: min(start.y, point.y),
            width: abs(point.x - start.x), height: abs(point.y - start.y)
        )
        rect = box
        let hits = Set(visible.filter { frames[$0]?.intersects(box) == true })
        let target: Set<URL> = if flags.contains(.command) {
            snapshot.symmetricDifference(hits)
        } else if flags.contains(.shift) {
            snapshot.union(hits)
        } else {
            hits
        }
        guard target != lastTarget else { return nil }
        lastTarget = target
        return target
    }

    func end() {
        guard start != nil else { return }
        stopScrolling()
        onSelect = nil
        start = nil
        rect = nil
        visible.subtract(leaving)
        leaving = []
        endedAt = ProcessInfo.processInfo.systemUptime
    }
}

/// Gives the marquee the AppKit scroll view behind the SwiftUI `ScrollView`.
private struct MarqueeScrollProbe: NSViewRepresentable {
    let marquee: MarqueeSelection

    final class ProbeView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        marquee.probe = view
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        marquee.probe = view
    }
}

private struct MarqueeOverlay: View {
    let marquee: MarqueeSelection

    var body: some View {
        if let rect = marquee.rect {
            RoundedRectangle(cornerRadius: 2)
                .fill(AuroraDesignTokens.Palette.marqueeFill)
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(AuroraDesignTokens.Palette.marqueeBorder, lineWidth: 1))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(AuroraDesignTokens.Palette.marqueeHalo, lineWidth: 1).padding(-1))
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}


/// Compare previews, never modify the files. Zoom and drag are shared by all panes.
private struct PhotoComparison: View {
    let items: [MediaLibraryItem]
    let container: AppContainer
    @Environment(\.dismiss) private var dismiss
    @State private var scale = 1.0
    @State private var offset: CGSize = .zero
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Compare Photos").font(.headline)
                Spacer()
                Slider(value: $scale, in: 1...4) { Text("Shared zoom") }.frame(width: 220)
                Button("Fit") { scale = 1; offset = .zero }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            GeometryReader { geo in
                let height = items.count > 2 ? (geo.size.height - 10) / 2 : geo.size.height
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(items) { item in
                        VStack(spacing: 5) {
                            Color.black.overlay {
                                MediaThumbnailView(item: item, thumbnailService: container.thumbnailService,
                                                   maxPixelSize: 1440, contentMode: .fit)
                                    .scaleEffect(CGFloat(scale))
                                    .offset(x: offset.width + drag.width, y: offset.height + drag.height)
                            }
                            .clipped().contentShape(Rectangle())
                            .gesture(DragGesture().updating($drag) { value, state, _ in state = value.translation }
                                .onEnded { value in
                                    offset.width += value.translation.width
                                    offset.height += value.translation.height
                                })
                            Text(item.fileName).lineLimit(1).truncationMode(.middle)
                            HStack {
                                Text(item.dimensionsLabel ?? item.fileSizeLabel).foregroundStyle(.secondary)
                                if item.mediaID != nil {
                                    Menu("Rate") {
                                        ForEach(0...5, id: \.self) { value in
                                            Button(value == 0 ? "Clear rating" : "\(value) stars") {
                                                container.setRating(value, for: item.url)
                                            }
                                        }
                                    }.fixedSize()
                                }
                            }.font(.caption)
                        }.frame(height: height)
                    }
                }
            }
        }.padding(16).frame(minWidth: 620, idealWidth: 940, minHeight: 420, idealHeight: 640)
    }
}


struct PhotoReviewMenu: View {
    let container: AppContainer
    let item: MediaLibraryItem

    var body: some View {
        let flag = item.mediaID.flatMap { container.reviewFlags[$0] }
        Menu {
            Button("Pick (K)") { container.setReviewFlag(.pick, for: item) }
            Button("Reject (X)") { container.setReviewFlag(.reject, for: item) }
            Button("Clear Flag (B)") { container.setReviewFlag(nil, for: item) }.disabled(flag == nil)
        } label: {
            Label(flag == .pick ? "Picked" : (flag == .reject ? "Rejected" : "Review"),
                  systemImage: flag == .pick ? "flag.fill" : (flag == .reject ? "xmark.circle" : "flag"))
        }
        .help("Photo review flags never move or delete a file")
    }
}
