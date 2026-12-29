//
//  SidebarView.swift
//  AURORA
//

import AuroraCore
import AuroraDesignSystem
import MediaImageEngine
import MediaVideoEngine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Shell Columns
//
// Each column is its own view so that Observation tracks its reads separately: indexing progress,
// playback snapshots or selection changes no longer re-evaluate the whole split view.

struct SidebarView: View {
    @Bindable var container: AppContainer
    @AppStorage("aurora.hiddenSmartCollections") private var hiddenSmartCollectionsData = ""
    @AppStorage("aurora.smartCollectionNames") private var smartCollectionNamesData = ""
    @State private var smartCollectionToRename: SmartCollectionKind?

    private var hiddenSmartCollections: Set<String> {
        Set(hiddenSmartCollectionsData.split(separator: ",").map(String.init))
    }

    private var smartCollectionNames: [String: String] {
        guard let data = smartCollectionNamesData.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        return decoded
    }

    private func displayTitle(for kind: SmartCollectionKind) -> String {
        let custom = smartCollectionNames[kind.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? kind.title : custom
    }

    private func renameSmartCollection(_ kind: SmartCollectionKind, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        var names = smartCollectionNames
        if trimmed.isEmpty || trimmed == kind.title {
            names.removeValue(forKey: kind.rawValue)
        } else {
            names[kind.rawValue] = trimmed
        }
        if let data = try? JSONEncoder().encode(names),
           let json = String(data: data, encoding: .utf8) {
            smartCollectionNamesData = json
        }
    }

    private func resetSmartCollectionName(_ kind: SmartCollectionKind) {
        renameSmartCollection(kind, to: kind.title)
    }

    private func hideSmartCollection(_ kind: SmartCollectionKind) {
        var hidden = hiddenSmartCollections
        hidden.insert(kind.rawValue)
        hiddenSmartCollectionsData = hidden.sorted().joined(separator: ",")
        if container.selectedSmartCollection == kind {
            container.selectedSmartCollection = nil
        }
    }

    private func restoreHiddenSmartCollections() {
        hiddenSmartCollectionsData = ""
    }

    var body: some View {
        let folderCounts = container.folderItemCounts
        let hiddenSmart = hiddenSmartCollections
        let customNames = smartCollectionNames
        let visibleSmartCollections = SmartCollectionKind.allCases.filter { !hiddenSmart.contains($0.rawValue) }

        return List(selection: $container.selectedDestination) {
            Section {
                ForEach(SidebarDestination.allCases) { destination in
                    if destination != .openedFiles || !container.openedMediaItems.isEmpty || container.selectedDestination == .openedFiles {
                        SidebarRow(
                            title: Text(String(localized: destination.titleKey, bundle: .main)),
                            systemImage: destination.systemImage
                        ) {
                            // Locked vault sections report no count.
                            SidebarCount(value: sidebarCount(for: destination))
                            if destination.isProtectedVault {
                                Image(systemName: container.isVaultSectionUnlocked(destination) ? "lock.open.fill" : "lock.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .frame(width: SidebarMetrics.accessoryWidth)
                                    .accessibilityLabel(container.isVaultSectionUnlocked(destination) ? "Unlocked" : "Locked")
                            }
                        }
                        .tag(destination)
                    }
                }
            } header: {
                Text("sidebar.section.library", bundle: .main)
            }

            Section {
                ForEach(visibleSmartCollections) { kind in
                    let isActive = container.selectedSmartCollection == kind
                    let title = displayTitle(for: kind)
                    let isRenamed = customNames[kind.rawValue] != nil
                    SidebarRow(title: Text(title), systemImage: kind.systemImage, isActive: isActive) {}
                        .sidebarFilterRow(isActive: isActive) {
                            container.selectSmartCollectionFilter(kind)
                        }
                        .contextMenu {
                            Button("Rename…") {
                                smartCollectionToRename = kind
                            }
                            if isRenamed {
                                Button("Reset Default Name") {
                                    resetSmartCollectionName(kind)
                                }
                            }
                            Divider()
                            Button("Hide from Sidebar", role: .destructive) {
                                hideSmartCollection(kind)
                            }
                        }
                }

                if container.collections.isEmpty {
                    Button {
                        container.isCreateCollectionSheetPresented = true
                    } label: {
                        Label("New Collection…", systemImage: "plus")
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    ForEach(container.collections) { col in
                        let isActive = container.selectedCollectionID == col.id
                        SidebarRow(title: Text(col.name), systemImage: "rectangle.stack", isActive: isActive) {
                            SidebarCount(value: col.itemCount)
                        }
                        .sidebarFilterRow(isActive: isActive) {
                            container.selectCollectionFilter(col.id)
                        }
                        .contextMenu {
                            Button("Rename…") {
                                container.collectionToRename = col
                            }
                            Button("Delete Collection", role: .destructive) {
                                container.deleteCollection(id: col.id)
                            }
                        }
                    }
                }
            } header: {
                Text("sidebar.section.collections", bundle: .main)
                    .contextMenu {
                        Button("Show Hidden Collections") {
                            restoreHiddenSmartCollections()
                        }
                        .disabled(hiddenSmart.isEmpty)
                    }
            }
            if !container.tags.isEmpty {
                Section {
                    ForEach(container.tags) { tag in
                        let isActive = container.selectedTagName == tag.name
                        SidebarRow(title: Text(tag.name), systemImage: "tag", isActive: isActive) {
                            SidebarCount(value: tag.usageCount)
                        }
                        .sidebarFilterRow(isActive: isActive) {
                            container.selectTagFilter(tag.name)
                        }
                        .contextMenu {
                            Button("Delete Tag", role: .destructive) {
                                container.deleteTag(id: tag.id)
                            }
                        }
                    }
                } header: {
                    Text("Tags")
                }
            }

            Section {
                if container.indexedFolders.isEmpty {
                    Text("sidebar.folders.empty", bundle: .main)
                        .font(AuroraDesignTokens.Typography.caption)
                        .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
                } else {
                    ForEach(container.indexedFolders) { folder in
                        let isFiltered = container.selectedFolderFilterID == folder.id
                        let cloudOffline = folder.isCloud && !container.isNetworkAvailable
                        let folderIcon = folder.isCloud ? (cloudOffline ? "icloud.slash" : "icloud") : "folder"
                        SidebarRow(
                            title: Text(verbatim: folder.displayName),
                            systemImage: folderIcon,
                            isActive: isFiltered
                        ) {
                            if !folder.isOnline || cloudOffline {
                                Image(systemName: "exclamationmark.triangle")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel("Offline")
                            }
                            if let progress = container.indexingProgress, progress.folderID == folder.id {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                SidebarCount(value: folderCounts[folder.id])
                            }
                        }
                        .sidebarFilterRow(isActive: isFiltered) {
                            container.openMedia(in: folder)
                        }
                        .help(cloudOffline
                            ? "Offline — connect to the internet to access \(folder.cloudProviderName)"
                            : folder.canonicalPath)
                        .contextMenu {
                            if container.selectedFolderFilterID != nil {
                                Button {
                                    container.selectedFolderFilterID = nil
                                } label: {
                                    Text("Show All Folders")
                                }
                                Divider()
                            }
                            Button {
                                container.openPhotos(in: folder)
                            } label: {
                                Text("folder.browse_photos", bundle: .main)
                            }
                            Button {
                                container.openVideos(in: folder)
                            } label: {
                                Text("folder.browse_videos", bundle: .main)
                            }
                            if let id = folder.id {
                                Button(role: .destructive) {
                                    container.removeFolder(id: id)
                                } label: {
                                    Text("folder.remove", bundle: .main)
                                }
                            }
                        }
                    }
                }
            } header: {
                SidebarHeader(
                    title: Text("sidebar.section.folders", bundle: .main),
                    addLabel: Text("toolbar.add_folder.accessibility", bundle: .main),
                    onAddLocal: { container.addFoldersFromPanel() },
                    onAddCloud: { container.addGoogleDriveFolder() }
                )
            }
        }
        .listStyle(.sidebar)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleSidebarDrop(providers: providers)
        }
        .sheet(item: $smartCollectionToRename) { kind in
            CollectionNameSheetView(
                title: "Rename Collection",
                confirmLabel: "Rename",
                name: displayTitle(for: kind)
            ) { newName in
                renameSmartCollection(kind, to: newName)
            }
        }
    }

    private func handleSidebarDrop(providers: [NSItemProvider]) -> Bool {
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

    private func sidebarCount(for destination: SidebarDestination) -> Int? {
        switch destination {
        case .home:
            return nil
        case .allMedia:
            return container.allMediaItems.count
        case .photos:
            return container.photoMediaItems.count
        case .videos:
            return container.videoMediaItems.count
        case .openedFiles:
            return container.openedMediaItems.count
        case .favorites:
            return container.favoriteMediaItems.count
        case .hidden:
            return container.isVaultSectionUnlocked(.hidden) ? container.hiddenMediaItems.count : nil
        case .recentlyDeleted:
            return container.isVaultSectionUnlocked(.recentlyDeleted) ? container.recentlyDeletedMediaItems.count : nil
        }
    }
}

// MARK: - Sidebar Components

private enum SidebarMetrics {
    /// Shared width for the lock and add glyphs so they form one trailing column.
    static let accessoryWidth: CGFloat = 16
    /// Keeps header buttons clear of the split-view divider.
    static let headerTrailingInset: CGFloat = 8
}

private struct SidebarRow<Accessory: View>: View {
    let title: Text
    let systemImage: String
    var isActive: Bool = false
    @ViewBuilder let accessory: Accessory

    /// `.increased` while the row sits on the emphasized selection highlight.
    @Environment(\.backgroundProminence) private var backgroundProminence

    private var iconStyle: AnyShapeStyle {
        if backgroundProminence == .increased { return AnyShapeStyle(.white) }
        return isActive ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)
    }

    var body: some View {
        HStack(spacing: 6) {
            Label {
                title
                    .lineLimit(1)
                    .truncationMode(.middle)
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(iconStyle)
            }
            Spacer(minLength: 4)
            accessory
        }
    }
}

private struct SidebarCount: View {
    let value: Int?

    var body: some View {
        if let value, value > 0 {
            Text(value, format: .number)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
        }
    }
}

private struct SidebarHeader: View {
    let title: Text
    let addLabel: Text
    let onAddLocal: () -> Void
    let onAddCloud: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack {
            title
            Spacer()
            Menu {
                Button("Add Local Folder…", action: onAddLocal)
                Button("Add Google Drive…", action: onAddCloud)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: SidebarMetrics.accessoryWidth, height: SidebarMetrics.accessoryWidth)
                    .background(
                        isHovering ? AnyShapeStyle(AuroraDesignTokens.Palette.sidebarHover) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .onHover { isHovering = $0 }
            .help(addLabel)
            .accessibilityLabel(addLabel)
        }
        .padding(.trailing, SidebarMetrics.headerTrailingInset)
    }
}

extension View {
    /// Tap-to-filter row whose highlight bleeds outward, so its content stays
    /// aligned with the selectable Library rows.
    fileprivate func sidebarFilterRow(isActive: Bool, action: @escaping () -> Void) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isActive ? AnyShapeStyle(AuroraDesignTokens.Palette.sidebarActive) : AnyShapeStyle(.clear))
                    .padding(.horizontal, -6)
                    .padding(.vertical, -3)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { action() }
    }
}
