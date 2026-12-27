//
//  ContentView.swift
//  AURORA
//
//  Phase 1.3–4.0 — Native macOS NavigationSplitView shell with Unified Grid/List Library,
//  Photo Viewer, Video Player, FTS5 Search, Drag-and-Drop & Rich Preview Inspector.
//

import AuroraCore
import AuroraDesignSystem
import MediaImageEngine
import MediaVideoEngine
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var container: AppContainer
    /// Held here so results survive a trip into a viewer and back.
    @State private var homeSearch = HomeSearchModel()
    /// Per window. The toolbar button, View menu and divider all update it natively.
    @State private var columnVisibility: NavigationSplitViewVisibility =
        UserDefaults.standard.object(forKey: "aurora.sidebarVisible") as? Bool == false ? .detailOnly : .all
    /// Set only while the expanded viewer has the window to itself.
    @State private var visibilityBeforeExpanding: NavigationSplitViewVisibility?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Explicit, because the private state above would otherwise make the memberwise initializer private.
    init(container: AppContainer) {
        self.container = container
    }

    private func setSidebarHiddenForExpandedViewer(_ isExpanded: Bool) {
        let target: NavigationSplitViewVisibility
        if isExpanded {
            visibilityBeforeExpanding = columnVisibility
            target = .detailOnly
        } else if let previous = visibilityBeforeExpanding {
            visibilityBeforeExpanding = nil
            target = previous
        } else {
            return
        }
        withAnimation(reduceMotion ? nil : .default) { columnVisibility = target }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(container: container)
                .navigationSplitViewColumnWidth(min: 215, ideal: 236, max: 300)
        } detail: {
            InspectorHost(container: container, homeSearch: homeSearch)
        }
        .background(
            ViewerTitlebarStyle(
                isViewerActive: container.activeMediaKind != nil,
                showsViewerTitle: container.activeMediaKind == .photo || container.activeMediaKind == .video
            )
            .allowsHitTesting(false)
        )
        .onChange(of: container.isViewerExpanded, initial: true) { _, isExpanded in
            setSidebarHiddenForExpandedViewer(isExpanded)
        }
        .onChange(of: columnVisibility) { _, visibility in
            // The expanded viewer's temporary hide is not the user's preference.
            guard visibilityBeforeExpanding == nil else { return }
            UserDefaults.standard.set(visibility != .detailOnly, forKey: "aurora.sidebarVisible")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if UserDefaults.standard.bool(forKey: "aurora.lockWhenInactive") { container.lockAllVaultSections() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            container.lockAllVaultSections()
        }
        .onChange(of: container.isHomeSurfaceActive) { _, isHome in
            guard isHome, container.isInspectorPresented else { return }
            container.isInspectorPresented = false
        }
        .onChange(of: container.selectedDestination) { previous, destination in
            if destination == .home {
                // Home starts clean; a query typed in a library section does not follow.
                if !container.searchQuery.isEmpty { container.updateSearchQuery("") }
            } else if previous == .home {
                homeSearch.reset(in: container)
            }
        }
        .toolbar(.visible, for: .windowToolbar)
        .toolbar {
            // While the grid is up, MediaGridView places these itself so they land in sequence.
            // On the empty Home launcher, the main canvas already has Open / Open URL / WebConnect.
            let isEmptyHome = container.selectedDestination == .home
                && container.allMediaItems.isEmpty
                && container.indexedFolders.isEmpty
                && homeSearch.text.isEmpty
            if container.activeMediaKind == nil
                && !container.selectedDestination.isProtectedVault
                && !container.showsMediaGrid
                && !isEmptyHome {
                LibraryImportToolbar(container: container)
            }
        }
        .fileImporter(
            isPresented: $container.isUnifiedImporterPresented,
            allowedContentTypes: [.folder] + ImageFormatRegistry.allowedContentTypes() + VideoFormatRegistry.allowedVideoContentTypes(),
            allowsMultipleSelection: true
        ) { result in
            if case let .success(urls) = result {
                container.handleDroppedURLs(urls)
            } else if case let .failure(error) = result {
                container.lastErrorMessage = error.localizedDescription
            }
        }
        .sheet(isPresented: $container.isOpenURLSheetPresented) {
            OpenURLSheetView(container: container)
        }
        .sheet(isPresented: $container.isWebConnectSheetPresented) {
            WebConnectSheetView(container: container)
        }
        .sheet(isPresented: $container.isCreateCollectionSheetPresented) {
            CollectionNameSheetView(title: "New Collection", confirmLabel: "Create", name: "") { name in
                container.createCollection(name: name)
            }
        }
        .sheet(item: $container.collectionToRename) { col in
            CollectionNameSheetView(title: "Rename Collection", confirmLabel: "Rename", name: col.name) { newName in
                container.renameCollection(id: col.id, name: newName)
            }
        }
        .sheet(item: $container.itemToRename) { item in
            RenameMediaSheetView(item: item) { newBaseName in
                container.renameMediaItem(item, toNewBaseName: newBaseName)
            }
        }
        .sheet(isPresented: $container.isDuplicateFinderPresented) {
            DuplicateFinderSheetView(container: container)
        }
        .sheet(isPresented: $container.isBatchRenamePresented) {
            BatchRenameSheetView(container: container)
        }
        .sheet(isPresented: $container.isBatchConvertPresented) {
            BatchConvertSheetView(container: container)
        }
        .sheet(isPresented: $container.isContactSheetPresented) {
            ContactSheetSheetView(container: container)
        }
        .sheet(isPresented: $container.isCommandPalettePresented) {
            CommandPaletteView(container: container)
        }
        .sheet(isPresented: $container.isChangeVaultPasswordPresented) {
            ChangeVaultPasswordSheetView(container: container)
        }
        .alert(
            "Move to Recently Deleted?",
            isPresented: $container.isTrashConfirmPresented,
            presenting: container.itemToTrash
        ) { item in
            Button("Move to Recently Deleted", role: .destructive) {
                let wasOnScreen = container.activeMediaKind == .photo
                    && container.activePhotoURL?.standardizedFileURL == item.url
                container.moveToRecentlyDeleted(item)
                container.itemToTrash = nil
                // Never leave a trashed photo on screen.
                if wasOnScreen && container.activeMediaKind == .photo
                    && container.activePhotoURL?.standardizedFileURL == item.url {
                    container.returnToGrid()
                }
            }
            Button("Cancel", role: .cancel) {
                container.itemToTrash = nil
            }
        } message: { item in
            Text("\(item.fileName) will be moved to AURORA's Recently Deleted section. Your original file on disk will not be moved to macOS Bin.")
        }
        .alert(
            "Move \(container.itemsToTrash.count) Items to Recently Deleted?",
            isPresented: $container.isBatchTrashConfirmPresented
        ) {
            Button("Move to Recently Deleted", role: .destructive) {
                container.moveToRecentlyDeleted(container.itemsToTrash)
                container.itemsToTrash = []
            }
            Button("Cancel", role: .cancel) {
                container.itemsToTrash = []
            }
        } message: {
            Text("Your original files on disk will not be moved to macOS Bin.")
        }
        .alert(
            container.itemsToPermanentlyDelete.count == 1 ? "Remove Item from Library?" : "Remove \(container.itemsToPermanentlyDelete.count) Items from Library?",
            isPresented: $container.isBatchPermanentDeleteConfirmPresented
        ) {
            Button("Remove from Library", role: .destructive) {
                container.permanentlyDeleteMediaItems(container.itemsToPermanentlyDelete)
                container.itemsToPermanentlyDelete = []
            }
            Button("Cancel", role: .cancel) {
                container.itemsToPermanentlyDelete = []
            }
        } message: {
            Text("This removes catalog metadata, including ratings, flags and saved versions. Original files stay on disk. To bring items back, remove their folder from AURORA and add it again.")
        }
        .alert(
            "Empty Recently Deleted?",
            isPresented: $container.isEmptyRecentlyDeletedConfirmPresented
        ) {
            Button("Remove All from Library", role: .destructive) {
                container.emptyRecentlyDeleted()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All items in Recently Deleted will be removed from AURORA's catalog. Original files on disk remain untouched. To bring items back, remove their folder from AURORA and add it again.")
        }
        .fileImporter(
            isPresented: $container.isFolderImporterPresented,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: true
        ) { result in
            container.handleImportedFolders(result)
        }
        .fileImporter(
            isPresented: $container.isPhotoImporterPresented,
            allowedContentTypes: ImageFormatRegistry.allowedContentTypes(),
            allowsMultipleSelection: true
        ) { result in
            container.handleImportedPhotos(result)
        }
        .fileImporter(
            isPresented: $container.isVideoImporterPresented,
            allowedContentTypes: VideoFormatRegistry.allowedVideoContentTypes(),
            allowsMultipleSelection: true
        ) { result in
            container.handleImportedVideos(result)
        }
        .fileImporter(
            isPresented: $container.isSubtitleImporterPresented,
            allowedContentTypes: VideoFormatRegistry.allowedSubtitleContentTypes(),
            allowsMultipleSelection: false
        ) { result in
            container.handleImportedSubtitle(result)
        }
        .alert(
            Text("photo.error.title", bundle: .main),
            isPresented: Binding(
                get: {
                    container.lastErrorMessage != nil
                        && container.activeMediaKind == nil
                },
                set: { if !$0 { container.lastErrorMessage = nil } }
            )
        ) {
            Button(role: .cancel) {
                container.lastErrorMessage = nil
            } label: {
                Text("OK")
            }
        } message: {
            Text(container.lastErrorMessage ?? "")
        }
        .environment(\.folderAccessGeneration, container.folderAccessGeneration)
        .alert(
            "Temporary Database Active",
            isPresented: $container.isDatabaseFallbackAlertPresented
        ) {
            if !container.availableBackupURLs.isEmpty {
                Button("Restore Latest Backup") {
                    container.restoreDatabaseFromLatestBackup()
                }
            }
            Button("Continue Temporarily", role: .cancel) {}
        } message: {
            Text(
                container.availableBackupURLs.isEmpty
                    ? "AURORA couldn't open catalog.sqlite (\(container.databaseFallbackError ?? "unknown error")). Changes made in this session (favorites, tags, edits) will not be saved when you quit."
                    : "AURORA couldn't open catalog.sqlite (\(container.databaseFallbackError ?? "unknown error")). Changes made in this session won't be saved. You can restore your latest backup now."
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("foundation.accessibility.window_label", bundle: .main))
    }
}

/// Library / Import cluster. Open and Open URL live in the Home header and the File menu.
struct LibraryImportToolbar: ToolbarContent {
    let container: AppContainer

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .automatic) {
            Button {
                container.addFoldersFromPanel()
            } label: {
                Label {
                    Text("toolbar.add_folder", bundle: .main)
                } icon: {
                    Image(systemName: "folder.badge.plus")
                }
            }
            .help(container.toolbarHelp("toolbar.add_folder.help", shortcut: "⌥⌘O"))
            .accessibilityLabel(Text("toolbar.add_folder.accessibility", bundle: .main))

            Button {
                container.openWebConnectFromPanel()
            } label: {
                Label("WebConnect", systemImage: "globe")
            }
            .help("WebConnect (⇧⌘L)")
            .accessibilityLabel("WebConnect")
        }
    }
}

/// Splits neighbouring toolbar items into separate glass pills on macOS 26 and later.
struct ToolbarClusterBreak: ToolbarContent {
    var body: some ToolbarContent {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed)
        }
        #else
        ToolbarItemGroup(placement: .automatic) {}
        #endif
    }
}

#Preview {
    ContentView(container: AppContainer())
        .frame(width: AuroraDesignTokens.Layout.defaultWindowWidth, height: AuroraDesignTokens.Layout.defaultWindowHeight)
}
