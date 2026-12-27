//
//  HomeLauncherView.swift
//  AURORA
//
//  Native macOS Home with two states: a calm launcher when the library is empty,
//  and a borderless overview (recent, favorites, folders) once it has content.
//  The whole canvas is a drag-and-drop target.
//

import AppKit
import AuroraCore
import AuroraDesignSystem
import AVFoundation
import ImageIO
import os
import SwiftUI
import UniformTypeIdentifiers

private func loc(_ key: String.LocalizationValue) -> String {
    String(localized: key, bundle: .main)
}

private let allowedURLSchemes: Set<String> = ["http", "https", "rtsp", "rtmp", "mms", "file"]

/// Home's own search state. The field updates `text` at once; the library is only queried
/// after typing pauses, so a keystroke never waits on the database.
@MainActor
@Observable
final class HomeSearchModel {
    private(set) var text = ""
    /// The query the results on screen belong to. Empty means Home shows its normal content.
    private(set) var appliedQuery = ""
    @ObservationIgnored private var pending: Task<Void, Never>?

    func type(_ value: String, in container: AppContainer) {
        guard value != text else { return }
        text = value
        pending?.cancel()
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            clearResults(in: container)
            return
        }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.apply(in: container)
        }
    }

    /// Runs the search now, through the same pipeline as the library grid.
    func apply(in container: AppContainer) {
        pending?.cancel()
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query != appliedQuery, container.isHomeSurfaceActive else { return }
        container.clearOrganizationFilters()
        container.updateSearchQuery(query)
        appliedQuery = query
    }

    func reset(in container: AppContainer) {
        pending?.cancel()
        text = ""
        clearResults(in: container)
    }

    /// The deliberate jump: the query stays on the container and All Media takes it over.
    func showAllInLibrary(_ container: AppContainer) {
        apply(in: container)
        // Forget it here first, so leaving Home does not clear what All Media is about to show.
        text = ""
        appliedQuery = ""
        container.selectedDestination = .allMedia
    }

    private func clearResults(in container: AppContainer) {
        guard !appliedQuery.isEmpty else { return }
        appliedQuery = ""
        container.updateSearchQuery("")
    }
}

struct HomeLauncherView: View {
    @Bindable var container: AppContainer
    let search: HomeSearchModel
    @AppStorage(HomeStyle.preference) private var homeStyle = HomeStyle.overview
    @State private var banner: CGImage?
    /// Known before the image decodes, so the recent-item hero never flashes first.
    @State private var hasBanner: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(container: AppContainer, search: HomeSearchModel) {
        self.container = container
        self.search = search
        let cached = HomeWallpaperStore.cachedImage
        _banner = State(initialValue: cached)
        // The disk is only checked before the first decode of the session.
        _hasBanner = State(initialValue: cached != nil
            || FileManager.default.fileExists(atPath: HomeWallpaperStore.fileURL.path))
    }

    private var isLibraryEmpty: Bool {
        container.allMediaItems.isEmpty && container.indexedFolders.isEmpty
    }

    private var showsLauncher: Bool {
        homeStyle == .launcher || isLibraryEmpty
    }

    var body: some View {
        ZStack {
            AuroraDesignTokens.Colors.windowBackground
                .ignoresSafeArea()

            Group {
                if !search.appliedQuery.isEmpty {
                    HomeSearchResults(container: container, search: search)
                } else if showsLauncher {
                    HomeEmptyState(container: container)
                } else {
                    HomeLibraryOverview(container: container, hasBanner: hasBanner, banner: banner)
                }
            }
            .transition(.opacity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await reloadBanner() }
        .onReceive(NotificationCenter.default.publisher(for: HomeWallpaperStore.didChangeNotification)) { _ in
            Task { await reloadBanner() }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: showsLauncher)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: search.appliedQuery.isEmpty)
        .libraryFileDrop(container: container)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(loc("home.drop.accessibility.label"))
        .accessibilityHint(loc("home.drop.accessibility.hint"))
    }

    private func reloadBanner() async {
        let image = await HomeWallpaperStore.load()
        banner = image
        hasBanner = image != nil
    }

}

// MARK: - Shared File Drop

extension View {
    /// Drop target shared by the empty Home surface and the empty library sections.
    func libraryFileDrop(container: AppContainer, isEnabled: Bool = true) -> some View {
        modifier(LibraryFileDrop(container: container, isEnabled: isEnabled))
    }
}

private struct LibraryFileDrop: ViewModifier {
    let container: AppContainer
    let isEnabled: Bool
    @State private var isDropTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                dropOverlay
                    .opacity(isDropTargeted ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(!isDropTargeted)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isDropTargeted)
            .onDrop(of: isEnabled ? [UTType.fileURL] : [], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers: providers)
            }
    }

    private var dropOverlay: some View {
        ZStack {
            AuroraDesignTokens.Colors.windowBackground
                .opacity(0.92)
                .ignoresSafeArea()

            VStack(spacing: AuroraDesignTokens.Spacing.medium) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 42, weight: .light))
                    .accessibilityHidden(true)
                Text(loc("home.drop.title"))
                    .font(.headline)
            }
            .foregroundStyle(.primary)
        }
        .overlay(
            RoundedRectangle(cornerRadius: AuroraDesignTokens.Radius.large, style: .continuous)
                .strokeBorder(AuroraDesignTokens.Colors.accent, style: StrokeStyle(lineWidth: 1.5, dash: [8, 6]))
                .padding(20)
        )
    }

    // MARK: - Drop Handling

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }

        // Providers stay on the main actor; only Sendable (index, URL?) values cross over.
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
}

// MARK: - Empty State

private struct HomeEmptyState: View {
    let container: AppContainer
    @Environment(\.colorScheme) private var colorScheme

    private var logo: Image {
        colorScheme == .dark
            ? Image(nsImage: DockIconAppearanceSync.darkIcon)
            : Image("AuroraLogoLight")
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                // Side by side when there is room, stacked in narrow windows.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 56) {
                        brand(iconSize: 112)
                            .frame(width: 230)
                        LaunchActions(container: container)
                    }
                    VStack(spacing: AuroraDesignTokens.Spacing.large) {
                        brand(iconSize: 80)
                        LaunchActions(container: container)
                    }
                }
                .padding(.horizontal, AuroraDesignTokens.Spacing.xLarge)
                // Equal top and bottom: clears the hint without moving the centre.
                .padding(.vertical, 40)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        // An overlay takes no layout space, so it cannot push the content off centre.
        .overlay(alignment: .bottom) {
            Label(loc("home.drop.hint"), systemImage: "arrow.down.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.bottom, AuroraDesignTokens.Spacing.large)
        }
    }

    private func brand(iconSize: CGFloat) -> some View {
        VStack(spacing: AuroraDesignTokens.Spacing.small) {
            // Dark: the app's own icon. Light: a matching plate with the same
            // canvas padding, so one shared frame means no layout jump.
            logo
                .resizable()
                .interpolation(.high)
                .frame(width: iconSize, height: iconSize)
                .accessibilityHidden(true)

            Text(loc("app.title"))
                .font(.system(size: 28, weight: .semibold))
                .tracking(1)
                .accessibilityAddTraits(.isHeader)
            Text(String(localized: "home.brand.subtitle",
                        defaultValue: "View, play, and organize your media.",
                        bundle: .main))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }
}

private struct LaunchActions: View {
    let container: AppContainer

    var body: some View {
        VStack(spacing: 10) {
            LaunchRow(
                title: loc("home.action.open.title"),
                subtitle: loc("home.action.open.subtitle"),
                hint: loc("home.action.open.hint"),
                systemImage: "folder",
                shortcut: container.shortcutLabel(for: .openMedia) ?? "",
                isPrimary: true
            ) {
                container.openUnifiedFromPanel()
            }
            LaunchRow(
                title: loc("home.action.open_url.title"),
                subtitle: loc("home.action.open_url.subtitle"),
                hint: loc("home.action.open_url.hint"),
                systemImage: "link",
                shortcut: container.shortcutLabel(for: .openURL) ?? ""
            ) {
                container.openURLFromPanel()
            }
            LaunchRow(
                title: "WebConnect",
                subtitle: loc("home.action.webconnect.subtitle"),
                hint: loc("home.action.webconnect.hint"),
                systemImage: "globe",
                shortcut: "⇧⌘L"
            ) {
                container.openWebConnectFromPanel()
            }
        }
        .frame(width: 360)
    }
}

private struct LaunchRow: View {
    let title: String
    let subtitle: String
    let hint: String
    let systemImage: String
    let shortcut: String
    var isPrimary = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: AuroraDesignTokens.Spacing.medium) {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isPrimary ? AuroraDesignTokens.Colors.accent : Color.secondary)
                    .frame(width: 24)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: isPrimary ? .semibold : .medium))
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: AuroraDesignTokens.Spacing.small)

                if !shortcut.isEmpty {
                    Text(shortcut)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        // Negative padding draws a keycap without changing layout.
                        .background {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(AuroraDesignTokens.Palette.keycapFill)
                                .padding(.horizontal, -6)
                                .padding(.vertical, -3)
                        }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .buttonStyle(LaunchRowStyle(isPrimary: isPrimary))
        .pointerStyle(.link)
        .accessibilityLabel(title)
        .accessibilityHint(hint)
    }
}

private struct LaunchRowStyle: ButtonStyle {
    let isPrimary: Bool

    func makeBody(configuration: Configuration) -> some View {
        Highlight(isPrimary: isPrimary, configuration: configuration)
    }

    private struct Highlight: View {
        let isPrimary: Bool
        let configuration: ButtonStyleConfiguration

        @State private var isHovered = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: AuroraDesignTokens.Radius.large, style: .continuous)
            let tint = isPrimary ? AuroraDesignTokens.Colors.accent : Color.primary
            let isLight = colorScheme == .light
            let base = isPrimary ? (isLight ? 0.08 : 0.14) : (isLight ? 0.035 : 0.05)
            let fill = tint.opacity(configuration.isPressed ? base + 0.10 : isHovered ? base + 0.05 : base)
            let edge = isLight && contrast == .increased
                ? (isPrimary ? 0.9 : 0.4)
                : (isPrimary ? (isLight ? 0.38 : 0.45) : (isLight ? 0.11 : 0.09))
            let border = tint.opacity(edge)
            configuration.label
                .background(shape.fill(fill))
                .overlay(shape.strokeBorder(border, lineWidth: 1))
                .contentShape(shape)
                .contentShape(.focusEffect, shape)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
                .onHover { isHovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

// MARK: - Library Overview

enum HomeStyle: String {
    case overview, launcher
    static let preference = "aurora.home.style"
}

enum HomeBannerSize: String {
    case compact, standard, off
    static let preference = "aurora.home.bannerSize"
}

private struct HomeLibraryOverview: View {
    @AppStorage(HomeBannerSize.preference) private var bannerSize = HomeBannerSize.compact
    let container: AppContainer
    let hasBanner: Bool
    let banner: CGImage?

    private var summary: String {
        let photos = loc("home.summary.photos \(container.photoMediaItems.count)")
        let videos = loc("home.summary.videos \(container.videoMediaItems.count)")
        return loc("home.summary.format \(photos) \(videos)")
    }

    var body: some View {
        let played = container.recentlyPlayedMediaItems
        let hasPlayed = !played.isEmpty
        let items = hasPlayed ? played : container.recentMediaItems
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header

                let featuresItem = bannerSize != .off && !hasBanner
                if bannerSize != .off {
                    if hasBanner {
                        HomeBanner(image: banner, compact: bannerSize == .compact)
                    } else if let featured = items.first {
                        HomeHero(container: container, item: featured, isRecentlyPlayed: hasPlayed,
                                 compact: bannerSize == .compact)
                            .id(featured.url)
                    }
                }

                // A video belongs in Continue Watching only if the player will resume it.
                let remaining = featuresItem ? Array(items.dropFirst()) : items
                let resumable = remaining.filter { $0.kind == .video && VideoResumeStore.shared.position(for: $0.url) != nil }
                if !resumable.isEmpty {
                    VStack(alignment: .leading, spacing: AuroraDesignTokens.Spacing.medium) {
                        sectionTitle(loc("Continue Watching"))
                        HomeShelf(container: container, items: resumable)
                    }
                }
                let shelfItems = remaining.filter { !resumable.contains($0) }
                if !shelfItems.isEmpty {
                    mediaSection(
                        hasPlayed ? loc("Recently Viewed") : loc("home.section.recent"),
                        loc("home.section.recent.see_all.accessibility"),
                        .allMedia,
                        shelfItems
                    )
                }

                if !container.favoriteMediaItems.isEmpty {
                    mediaSection(loc("home.section.favorites"), loc("home.section.favorites.see_all.accessibility"),
                                 .favorites, Array(container.favoriteMediaItems.prefix(8)))
                }

                folders
            }
            .frame(maxWidth: 1100, alignment: .leading)
            .padding(.horizontal, AuroraDesignTokens.Spacing.xxLarge)
            .padding(.top, AuroraDesignTokens.Spacing.xLarge)
            .padding(.bottom, AuroraDesignTokens.Spacing.xxLarge)
            .frame(maxWidth: .infinity)
        }
    }

    /// Title on the leading edge, open actions trailing; stacks when the column is narrow.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: AuroraDesignTokens.Spacing.medium) {
                titleBlock
                Spacer(minLength: AuroraDesignTokens.Spacing.medium)
                openActions
            }
            VStack(alignment: .leading, spacing: AuroraDesignTokens.Spacing.medium) {
                titleBlock
                openActions
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: AuroraDesignTokens.Spacing.xSmall) {
            Text(loc("app.title"))
                .font(.system(size: 24, weight: .bold))
                .tracking(4)
                .accessibilityAddTraits(.isHeader)
            Text(summary)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .fixedSize()
    }

    private var openActions: some View {
        HStack(spacing: AuroraDesignTokens.Spacing.small) {
            Button {
                container.openUnifiedFromPanel()
            } label: {
                Label(loc("home.action.open.title"), systemImage: "photo.on.rectangle.angled")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(HomeButtonStyle(kind: .secondary))
            .help(container.toolbarHelp("toolbar.open_media.help", shortcut: container.shortcutLabel(for: .openMedia)))
            .accessibilityHint(loc("home.action.open.hint"))

            Button {
                container.openURLFromPanel()
            } label: {
                Label(loc("home.action.open_url.title"), systemImage: "link")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(HomeButtonStyle(kind: .secondary))
            .help(container.toolbarHelp("toolbar.open_url.help", shortcut: container.shortcutLabel(for: .openURL)))
            .accessibilityHint(loc("home.action.open_url.hint"))
        }
        .fixedSize()
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private func mediaSection(
        _ title: String,
        _ seeAllLabel: String,
        _ destination: SidebarDestination,
        _ items: [MediaLibraryItem]
    ) -> some View {
        VStack(alignment: .leading, spacing: AuroraDesignTokens.Spacing.medium) {
            HStack {
                sectionTitle(title)
                Spacer()
                Button(loc("home.section.see_all")) {
                    container.clearOrganizationFilters()
                    container.selectedDestination = destination
                }
                .buttonStyle(HomeButtonStyle(kind: .quiet))
                .accessibilityLabel(seeAllLabel)
                .accessibilityHint(loc("home.section.see_all.hint"))
            }

            HomeShelf(container: container, items: items)
        }
    }

    private var folders: some View {
        let counts = container.folderItemCounts
        return VStack(alignment: .leading, spacing: AuroraDesignTokens.Spacing.medium) {
            sectionTitle(loc("home.section.folders"))

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 240), spacing: AuroraDesignTokens.Spacing.medium)],
                spacing: AuroraDesignTokens.Spacing.medium
            ) {
                ForEach(container.indexedFolders) { folder in
                    folderTile(folder, count: counts[folder.id] ?? 0)
                }
                addFolderTile
            }
        }
    }

    private func folderTile(_ folder: IndexedFolderRecord, count: Int) -> some View {
        Button {
            container.clearOrganizationFilters()
            container.openMedia(in: folder)
        } label: {
            HStack(spacing: AuroraDesignTokens.Spacing.medium) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(Color(nsColor: .systemBlue))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: folder.displayName)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(loc("home.folder.count \(count)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: AuroraDesignTokens.Spacing.small)
                Image(systemName: folder.isOnline ? "circle.fill" : "circle")
                    .font(.system(size: 7))
                    .foregroundStyle(folder.isOnline ? AnyShapeStyle(AuroraDesignTokens.Palette.onlineStatus) : AnyShapeStyle(.secondary))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
                    .help(folder.isOnline ? "Folder is available" : "Folder is unavailable")
            }
        }
        .buttonStyle(HomeButtonStyle(kind: .tile))
        .help(folder.canonicalPath)
        .accessibilityLabel(folder.isOnline
            ? loc("home.folder.accessibility.online \(folder.displayName)")
            : loc("home.folder.accessibility.offline \(folder.displayName)"))
        .accessibilityValue(loc("home.folder.count \(count)"))
        .accessibilityHint(loc("home.folder.accessibility.hint"))
    }

    private var addFolderTile: some View {
        Button {
            container.addFoldersFromPanel()
        } label: {
            HStack(spacing: AuroraDesignTokens.Spacing.medium) {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add Folder")
                        .font(.body.weight(.medium))
                    Text("Index photos and videos")
                        .font(.caption)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
        }
        .buttonStyle(HomeButtonStyle(kind: .media))
        .padding(8)
        .frame(maxHeight: .infinity)
        .overlay {
            RoundedRectangle(cornerRadius: AuroraDesignTokens.Radius.large, style: .continuous)
                .strokeBorder(AuroraDesignTokens.Palette.dashedBorder, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .allowsHitTesting(false)
        }
        .accessibilityLabel("Add Folder")
    }
}

// MARK: - Featured Banner

/// A full-size frame for the banner; the shared thumbnail loader is capped too small for it.
private func largeVideoFrame(for url: URL) async -> CGImage? {
    let asset = AVURLAsset(url: url)
    var durationSeconds: Double?
    if let cmDuration = try? await asset.load(.duration) {
        let secs = CMTimeGetSeconds(cmDuration)
        if secs.isFinite && secs > 0 {
            durationSeconds = secs
        }
    }
    let targetSeconds = min(max((durationSeconds ?? 0) * 0.1, 0.2), 3.0)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 1920, height: 1920)
    return try? await generator.image(at: CMTime(seconds: targetSeconds, preferredTimescale: 600)).image
}

/// Computes a clamped height synchronously during layout so live column resizes (e.g. toggling the
/// inspector or resizing the window) never trigger a `@State` mutation / extra layout pass per frame.
private struct ClampedAspectRatioLayout: Layout {
    let ratio: CGFloat
    let minHeight: CGFloat
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 800
        let height = min(max(width * ratio, minHeight), maxHeight)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let childProposal = ProposedViewSize(bounds.size)
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: childProposal)
        }
    }
}

/// The user's own artwork, shown clean. `image` is nil only while it decodes.
private struct HomeBanner: View {
    @Environment(\.colorScheme) private var colorScheme
    let image: CGImage?
    let compact: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        ClampedAspectRatioLayout(ratio: compact ? 0.28 : 0.375, minHeight: compact ? 180 : 240, maxHeight: compact ? 280 : 375) {
            Color(nsColor: .quaternaryLabelColor)
                .overlay {
                    if let image {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .allowsHitTesting(false)
                    }
                }
                .clipShape(shape)
                .overlay { shape.strokeBorder(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12), lineWidth: 0.5) }
        }
        .background {
            shape.fill(Color(nsColor: .quaternaryLabelColor))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.22 : 0.13), radius: 16, y: 8)
        }
        .accessibilityElement()
        .accessibilityLabel("Home banner")
        .accessibilityAddTraits(.isImage)
    }
}

private struct HomeHero: View {
    @Environment(\.colorScheme) private var colorScheme
    let container: AppContainer
    let item: MediaLibraryItem
    let isRecentlyPlayed: Bool
    let compact: Bool

    private var canResume: Bool {
        item.kind == .video && VideoResumeStore.shared.position(for: item.url) != nil
    }

    @State private var videoFrame: (url: URL, image: CGImage)?
    @State private var photo: CGImage?
    @State private var photoFailed = false
    @Environment(\.folderAccessGeneration) private var accessGeneration

    private var cacheKey: String {
        "\(item.url.path)|\(item.fileSizeBytes)|\(item.modifiedAt?.timeIntervalSince1970 ?? 0)"
    }

    private var details: String {
        [item.dimensionsLabel, item.fileSizeLabel, item.modifiedAt?.formatted(date: .abbreviated, time: .omitted)]
            .compactMap(\.self)
            .joined(separator: " · ")
    }

    private var eyebrow: String {
        guard isRecentlyPlayed else { return loc("home.hero.eyebrow") }
        return loc(canResume ? "Continue Watching" : "Recently Viewed")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        return ClampedAspectRatioLayout(ratio: compact ? 0.30 : 0.44, minHeight: compact ? 200 : 280, maxHeight: compact ? 310 : 440) {
            Color.clear
                .overlay { artwork.allowsHitTesting(false) }
                .clipped()
                .overlay {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.40),
                            .init(color: .black.opacity(0.45), location: 0.70),
                            .init(color: .black.opacity(0.85), location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .bottomLeading) { caption }
                .clipShape(shape)
                .overlay { shape.strokeBorder(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12), lineWidth: 0.5).allowsHitTesting(false) }
                .contentShape(shape)
        }
        .background {
            shape.fill(Color(nsColor: .quaternaryLabelColor))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.22 : 0.13), radius: 16, y: 8)
        }
        // The caption sits on media, so it uses the dark appearance in both modes.
        .environment(\.colorScheme, .dark)
            .task(id: "\(cacheKey)#\(accessGeneration)") {
                let url = item.url
                let key = cacheKey
                // Coming back to Home reuses the decoded artwork.
                guard HeroArtworkCache.image(for: key) == nil else { return }
                if item.kind == .video {
                    guard videoFrame?.url != url else { return }
                    if let image = await largeVideoFrame(for: url), !Task.isCancelled {
                        videoFrame = (url, image)
                        HeroArtworkCache.store(image, for: key)
                    }
                } else if photo == nil {
                    let image = await Task.detached(priority: .userInitiated) {
                        HomeWallpaperStore.decode(url)
                    }.value
                    guard !Task.isCancelled else { return }
                    photo = image
                    photoFailed = image == nil
                    if let image { HeroArtworkCache.store(image, for: key) }
                }
            }
    }

    @ViewBuilder
    private var artwork: some View {
        if let image = (item.kind == .photo ? photo : videoFrame?.image) ?? HeroArtworkCache.image(for: cacheKey) {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFill()
        } else if photoFailed {
            MediaThumbnailView(item: item, thumbnailService: container.thumbnailService, maxPixelSize: 1920)
        } else {
            ZStack {
                Color(nsColor: .quaternaryLabelColor)
                Image(systemName: item.kind == .video ? "film" : "photo")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var caption: some View {
        HStack(alignment: .bottom, spacing: AuroraDesignTokens.Spacing.large) {
            VStack(alignment: .leading, spacing: 3) {
                Text(eyebrow)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(verbatim: item.fileName)
                    .font(.title2.weight(.bold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: details)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                container.openMediaItem(item)
            } label: {
                Label(canResume ? loc("Resume") : loc(item.kind == .video ? "home.hero.play" : "home.hero.view"),
                      systemImage: item.kind == .video ? "play.fill" : "eye")
                    .font(.body.weight(.semibold))
            }
            .buttonStyle(HomeButtonStyle(kind: .primary))
            .accessibilityLabel(item.kind == .video
                ? loc("home.media.accessibility.video \(item.fileName)")
                : loc("home.media.accessibility.photo \(item.fileName)"))
            .accessibilityHint(loc("home.media.accessibility.hint"))
        }
        .padding(20)
    }
}

/// The most recent hero image. One entry: there is only ever one hero.
@MainActor
private enum HeroArtworkCache {
    private static var entry: (key: String, image: CGImage)?

    static func image(for key: String) -> CGImage? {
        entry?.key == key ? entry?.image : nil
    }

    static func store(_ image: CGImage, for key: String) {
        entry = (key, image)
    }
}

// MARK: - Search Results

private struct HomeSearchResults: View {
    let container: AppContainer
    let search: HomeSearchModel

    @State private var keyMonitor = WindowKeyMonitor()

    /// Enough to find something by eye; the full set is one click away.
    private static let limit = 60

    var body: some View {
        // Memoized by the container, and the same order the viewer steps through.
        let matches = container.visibleMediaItems

        Group {
            if container.isSearching {
                ProgressView("Searching…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matches.isEmpty {
                ContentUnavailableView {
                    Label("No Results for “\(search.appliedQuery)”", systemImage: "magnifyingglass")
                } description: {
                    Text("Try a filename, tag or words from an indexed photo.")
                } actions: {
                    Button("Clear Search") { search.reset(in: container) }
                }
            } else {
                results(matches)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            // Escape while the search field is not focused. In the field, AppKit clears it itself.
            keyMonitor.start { event in
                guard event.keyCode == 53,
                      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                      container.isHomeSurfaceActive
                else { return false }
                search.reset(in: container)
                return true
            }
        }
        .onDisappear { keyMonitor.stop() }
    }

    private func results(_ matches: [MediaLibraryItem]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AuroraDesignTokens.Spacing.medium) {
                HStack(spacing: AuroraDesignTokens.Spacing.small) {
                    Text(matches.count == 1 ? "1 result" : "\(matches.count) results")
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Clear") { search.reset(in: container) }
                    Button("View All in All Media") { search.showAllInLibrary(container) }
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 208, maximum: 208), spacing: 16, alignment: .top)],
                    alignment: .leading,
                    spacing: 12
                ) {
                    ForEach(Array(matches.prefix(Self.limit))) { item in
                        HomeMediaTile(container: container, item: item, alwaysShowsName: true)
                    }
                }

                if matches.count > Self.limit {
                    Text("Showing the first \(Self.limit). Keep typing to narrow the list, or view all in All Media.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 1100, alignment: .leading)
            .padding(.horizontal, AuroraDesignTokens.Spacing.xxLarge)
            .padding(.vertical, AuroraDesignTokens.Spacing.xLarge)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Media Tile

private struct HomeMediaTile: View {
    @Environment(\.colorScheme) private var colorScheme
    let container: AppContainer
    let item: MediaLibraryItem
    var alwaysShowsName = false

    @State private var isHovered = false
    @State private var duration: Double?
    @Environment(\.folderAccessGeneration) private var accessGeneration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AuroraDesignTokens.Radius.large, style: .continuous)

        return Button {
            container.openMediaItem(item)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                MediaThumbnailView(item: item, thumbnailService: container.thumbnailService)
                    .frame(width: 208, height: 117)
                    .overlay(alignment: .bottom) {
                        if item.kind == .video,
                           let position = VideoResumeStore.shared.position(for: item.url),
                           let length = duration ?? VideoThumbnailLoader.shared.cachedPreview(for: item.url)?.duration,
                           length.isFinite, length > position {
                            ProgressView(value: position, total: length)
                                .progressViewStyle(.linear)
                                .tint(.mint)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 2)
                                .allowsHitTesting(false)
                        }
                    }
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(Color.primary.opacity(isHovered ? (colorScheme == .dark ? 0.55 : 0.35) : (colorScheme == .dark ? 0.10 : 0.13)), lineWidth: isHovered ? 1.5 : 0.5)
                    }
                    .overlay(alignment: .bottomTrailing) { badge }
                    .shadow(color: .black.opacity(isHovered ? (colorScheme == .dark ? 0.30 : 0.16) : 0), radius: 8, y: 4)
                    .scaleEffect(isHovered && !reduceMotion ? 1.02 : 1)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)

                Text(verbatim: item.fileName)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: 208, alignment: .leading)
                    .opacity(isHovered || alwaysShowsName ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(HomeButtonStyle(kind: .media))
        .onHover { isHovered = $0 }
        .task(id: "\(item.url.path)#\(accessGeneration)") {
            // Served from the loader's cache when available.
            guard item.kind == .video, duration == nil else { return }
            duration = await VideoThumbnailLoader.shared.preview(for: item.url).duration
        }
        .help(item.fileName)
        .accessibilityLabel(item.kind == .video
            ? loc("home.media.accessibility.video \(item.fileName)")
            : loc("home.media.accessibility.photo \(item.fileName)"))
        .accessibilityHint(loc("home.media.accessibility.hint"))
    }

    @ViewBuilder
    private var badge: some View {
        if item.kind == .video {
            HStack(spacing: 3) {
                Image(systemName: "play.fill")
                if let duration = duration ?? VideoThumbnailLoader.shared.cachedPreview(for: item.url)?.duration {
                    Text(verbatim: Duration.seconds(duration).formatted(
                        .time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond)
                    ))
                    .monospacedDigit()
                }
            }
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(.regularMaterial, in: Capsule())
            .padding(5)
        }
    }
}

// MARK: - Shelf

private struct ShelfMetrics: Equatable {
    var offset: CGFloat = 0
    var viewport: CGFloat = 0
    var content: CGFloat = 0
}

/// Stores raw scroll metrics without invalidating `HomeShelf` on every resize animation frame.
@MainActor
private final class ShelfMetricsBox {
    var value = ShelfMetrics()
}

/// Horizontal row that fades whichever edge has more content and shows paging chevrons on hover.
private struct HomeShelf: View {
    let container: AppContainer
    let items: [MediaLibraryItem]

    @State private var metricsBox = ShelfMetricsBox()
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var position = ScrollPosition(edge: .leading)
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: AuroraDesignTokens.Spacing.medium) {
                ForEach(items) { item in
                    HomeMediaTile(container: container, item: item)
                }
            }
            .padding(.horizontal, AuroraDesignTokens.Spacing.xSmall)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
        .scrollPosition($position)
        .onScrollGeometryChange(for: ShelfMetrics.self) { geometry in
            ShelfMetrics(
                offset: geometry.contentOffset.x + geometry.contentInsets.leading,
                viewport: geometry.containerSize.width,
                content: geometry.contentSize.width
            )
        } action: { _, new in
            metricsBox.value = new
            let nextBack = new.offset > 1
            let nextForward = new.offset + new.viewport < new.content - 1
            if canGoBack != nextBack { canGoBack = nextBack }
            if canGoForward != nextForward { canGoForward = nextForward }
        }
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [canGoBack ? .clear : .black, .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 36)
                Color.black
                LinearGradient(colors: [.black, canGoForward ? .clear : .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 56)
            }
        }
        .overlay(alignment: .leading) {
            chevron("chevron.left", label: "Scroll left", isVisible: canGoBack, direction: -1)
        }
        .overlay(alignment: .trailing) {
            chevron("chevron.right", label: "Scroll right", isVisible: canGoForward, direction: 1)
        }
        .onHover { isHovered = $0 }
    }

    private func chevron(_ symbol: String, label: String, isVisible: Bool, direction: CGFloat) -> some View {
        let shown = isVisible && isHovered

        return Button {
            let current = metricsBox.value
            let limit = max(current.content - current.viewport, 0)
            let target = min(max(current.offset + direction * current.viewport * 0.8, 0), limit)
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                position.scrollTo(x: target)
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 32, height: 32)
                .background(.regularMaterial, in: Circle())
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 2)
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .accessibilityLabel(label)
        .accessibilityHidden(!isVisible)
    }
}

// MARK: - Button Style

private struct HomeButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, tile, media, quiet }

    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(kind: kind, configuration: configuration)
    }

    private struct StyledLabel: View {
        let kind: Kind
        let configuration: ButtonStyleConfiguration

        @State private var isHovered = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var shape: RoundedRectangle {
            RoundedRectangle(cornerRadius: AuroraDesignTokens.Radius.large, style: .continuous)
        }

        private var fill: Color {
            let pressed = configuration.isPressed
            switch kind {
            case .primary:
                return Color.primary.opacity(pressed ? 0.72 : (isHovered ? 1.0 : 0.88))
            case .secondary, .tile:
                return Color.primary.opacity(pressed ? 0.14 : (isHovered ? 0.10 : 0.05))
            case .media, .quiet:
                return Color.primary.opacity(pressed ? 0.12 : (isHovered ? 0.07 : 0))
            }
        }

        private var padding: EdgeInsets {
            switch kind {
            case .primary, .secondary: EdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14)
            case .tile: EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
            case .media: EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4)
            case .quiet: EdgeInsets(top: 3, leading: 8, bottom: 3, trailing: 8)
            }
        }

        var body: some View {
            configuration.label
                .foregroundStyle(kind == .primary
                    ? AuroraDesignTokens.Colors.windowBackground
                    : (kind == .quiet ? Color.secondary : Color.primary))
                .padding(padding)
                .background(shape.fill(fill))
                .overlay {
                    if kind == .secondary || kind == .tile {
                        shape.strokeBorder(AuroraDesignTokens.Palette.controlBorder, lineWidth: 0.5).allowsHitTesting(false)
                    }
                }
                .contentShape(shape)
                .contentShape(.focusEffect, shape)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
                .onHover { isHovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

// MARK: - Open URL Sheet

struct OpenURLSheetView: View {
    @Bindable var container: AppContainer
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFieldFocused: Bool
    @State private var didSubmit = false

    private var trimmedURL: String {
        container.openURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isValidURL: Bool {
        guard let url = URL(string: trimmedURL),
              let scheme = url.scheme?.lowercased(),
              allowedURLSchemes.contains(scheme)
        else { return false }
        return scheme == "file" ? !url.path.isEmpty : !(url.host() ?? "").isEmpty
    }

    private var showsError: Bool {
        !trimmedURL.isEmpty && !isValidURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AuroraDesignTokens.Spacing.large) {
            VStack(alignment: .leading, spacing: AuroraDesignTokens.Spacing.xSmall) {
                Text(loc("home.url.title"))
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(loc("home.url.message"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: AuroraDesignTokens.Spacing.small) {
                    TextField(
                        loc("home.url.field.label"),
                        text: $container.openURLInput,
                        prompt: Text(verbatim: loc("home.url.placeholder"))
                    )
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .focused($isFieldFocused)
                    .onSubmit(submit)
                    .accessibilityLabel(loc("home.url.field.label"))
                    .accessibilityHint(showsError ? loc("home.url.invalid_scheme") : loc("home.url.message"))

                    Button(loc("home.url.paste"), action: paste)
                        .accessibilityHint(loc("home.url.paste.hint"))
                }

                // Space is always reserved so the sheet does not jump while typing.
                Label(loc("home.url.invalid_scheme"), systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(showsError ? 1 : 0)
                    .accessibilityHidden(!showsError)
            }

            HStack {
                Spacer()
                Button(loc("common.cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(loc("home.url.submit"), action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValidURL)
            }
        }
        .padding(AuroraDesignTokens.Spacing.xLarge)
        .frame(width: 440)
        .onAppear { isFieldFocused = true }
    }

    private func paste() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        container.openURLInput = text.trimmingCharacters(in: .whitespacesAndNewlines)
        isFieldFocused = true
    }

    /// Return can reach both `onSubmit` and the default button, so open only once.
    private func submit() {
        guard isValidURL, !didSubmit else { return }
        didSubmit = true
        container.openMediaURL(trimmedURL)
        dismiss()
    }
}

// MARK: - Banner Storage

/// The banner image is copied into Application Support, so the sandbox needs no bookmark for it.
enum HomeWallpaperStore {
    static let didChangeNotification = Notification.Name("aurora.homeWallpaperDidChange")

    static var fileURL: URL {
        URL.applicationSupportDirectory.appending(path: "AURORA/home-wallpaper")
    }

    private static let cache = OSAllocatedUnfairLock<CGImage?>(initialState: nil)

    /// The decoded banner, if one has been loaded since it last changed.
    static var cachedImage: CGImage? { cache.withLock { $0 } }

    static func decode(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2880,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Returns the new wallpaper, or nil if the file could not be read or saved.
    static func save(from source: URL) async -> CGImage? {
        await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let image = decode(source) else { return nil }
            let directory = fileURL.deletingLastPathComponent()
            let tempURL = directory.appending(path: "home-wallpaper.tmp")
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                guard let destination = CGImageDestinationCreateWithURL(
                    tempURL as CFURL,
                    UTType.jpeg.identifier as CFString,
                    1,
                    nil
                ) else { return nil }
                let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
                CGImageDestinationAddImage(destination, image, options as CFDictionary)
                guard CGImageDestinationFinalize(destination) else {
                    try? FileManager.default.removeItem(at: tempURL)
                    return nil
                }
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tempURL)
                } else {
                    try FileManager.default.moveItem(at: tempURL, to: fileURL)
                }
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                return nil
            }
            cache.withLock { $0 = image }
            return image
        }.value
    }

    static func load() async -> CGImage? {
        if let cached = cachedImage { return cached }
        return await Task.detached(priority: .userInitiated) { () -> CGImage? in
            let image = decode(fileURL)
            cache.withLock { $0 = image }
            return image
        }.value
    }

    static func remove() {
        try? FileManager.default.removeItem(at: fileURL)
        cache.withLock { $0 = nil }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    static func notifyChanged() {
        cache.withLock { $0 = nil }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }
}

// Banner controls live in Settings → General.
