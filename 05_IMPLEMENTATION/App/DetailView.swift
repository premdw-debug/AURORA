//
//  DetailView.swift
//  AURORA
//

import AuroraCore
import AuroraDesignSystem
import MediaImageEngine
import MediaVideoEngine
import SwiftUI
import UniformTypeIdentifiers

struct DetailView: View {
    @Bindable var container: AppContainer
    let homeSearch: HomeSearchModel
    @FocusState private var isSearchFocused: Bool

    @ViewBuilder
    var body: some View {
        let destination = container.selectedDestination
        if container.activeMediaKind == .photo {
            PhotoViewerView(container: container)
                // Viewers stay dark so media is judged against a neutral, dim surround.
                .environment(\.colorScheme, .dark)
                .tint(Color.white)
        } else if container.activeMediaKind == .video {
            VideoPlayerView(container: container)
                // Viewers stay dark so media is judged against a neutral, dim surround.
                .environment(\.colorScheme, .dark)
                .tint(Color.white)
        } else if container.activeMediaKind == .webStream, let session = container.webStream {
            WebStreamView(
                session: session,
                recorder: container.streamRecorder,
                isViewerExpanded: container.isViewerExpanded,
                isMiniPlayerPresented: container.isWebStreamMiniPlayerPresented,
                onToggleMiniPlayer: { container.toggleWebStreamMiniPlayer() },
                onToggleExpanded: { container.toggleViewerExpanded() },
                onClose: { container.closeWebStream() }
            )
            .id(ObjectIdentifier(session))
            .environment(\.colorScheme, .dark)
            .tint(Color.white)
            .navigationTitle("")
        } else if destination.isProtectedVault && !container.isVaultSectionUnlocked(destination) {
            VaultLockView(
                container: container,
                destination: destination,
                sectionTitle: String(localized: destination.titleKey, bundle: .main),
                systemImage: destination.systemImage
            )
            .id(destination)
            .navigationTitle(Text(String(localized: destination.titleKey, bundle: .main)))
        } else if destination == .home && container.allMediaItems.isEmpty
                    && container.indexedFolders.isEmpty && homeSearch.text.isEmpty {
            // Nothing to search yet, so this branch has no .searchable field.
            HomeLauncherView(container: container, search: homeSearch)
                .navigationTitle(Text(String(localized: destination.titleKey, bundle: .main)))
        } else if destination == .home || container.showsMediaGrid {
            Group {
                if destination == .home {
                    HomeLauncherView(container: container, search: homeSearch)
                        .navigationTitle(Text(String(localized: destination.titleKey, bundle: .main)))
                } else {
                    MediaGridView(container: container, isSearchFocused: $isSearchFocused)
                }
            }
            .searchable(
                text: Binding(
                    get: {
                        container.selectedDestination == .home ? homeSearch.text : container.searchQuery
                    },
                    set: { newValue in
                        if container.selectedDestination != .home {
                            container.updateSearchQuery(newValue, debounce: true)
                        } else if container.activeMediaKind == nil {
                            // Ignores writes made while the field is torn down for a viewer.
                            homeSearch.type(newValue, in: container)
                        }
                    }
                ),
                placement: .toolbar,
                prompt: "Search files, tags, text or labels"
            )
            .searchFocused($isSearchFocused)
            .onChange(of: container.searchFocusTrigger) { _, _ in
                Task { @MainActor in
                    isSearchFocused = true
                }
            }
            .onSubmit(of: .search) {
                if container.selectedDestination == .home {
                    homeSearch.apply(in: container)
                }
                guard isSearchFocused else { return }
                isSearchFocused = false
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
        } else {
            emptySection(destination)
        }
    }

    private func emptySection(_ destination: SidebarDestination) -> some View {
        var image = destination.systemImage
        var title = String(localized: destination.emptyTitleKey, bundle: .main)
        var message = String(localized: destination.emptyMessageKey, bundle: .main)
        var canAddFolder = [.allMedia, .photos, .videos].contains(destination)
        var canOpenFiles = canAddFolder || destination == .openedFiles

        // Sidebar filters get their own copy and no import actions.
        let filter: (String, String.LocalizationValue, String.LocalizationValue)? =
            if container.selectedCollectionID != nil {
                ("rectangle.stack", "empty.collection.title", "empty.collection.message")
            } else if container.selectedTagName != nil {
                ("tag", "empty.tag.title", "empty.tag.message")
            } else if let kind = container.selectedSmartCollection {
                (kind.systemImage, "empty.smart.title", "empty.smart.message")
            } else {
                nil
            }
        if let filter, !destination.isProtectedVault {
            image = filter.0
            title = String(localized: filter.1, bundle: .main)
            message = String(localized: filter.2, bundle: .main)
            canAddFolder = false
            canOpenFiles = false
        }

        return AuroraEmptyStateView(
            systemImage: image,
            title: title,
            message: message,
            primaryTitle: canAddFolder ? String(localized: "empty.action.add_folder", bundle: .main) : nil,
            primaryAction: canAddFolder ? { @MainActor [container] in container.addFoldersFromPanel() } : nil,
            secondaryTitle: canOpenFiles ? String(localized: "empty.action.open_files", bundle: .main) : nil,
            secondaryAction: canOpenFiles ? { @MainActor [container] in container.openUnifiedFromPanel() } : nil,
            footnote: canOpenFiles ? String(localized: "home.drop.hint", bundle: .main) : nil
        )
        .libraryFileDrop(container: container, isEnabled: canOpenFiles)
        .navigationTitle(Text(String(localized: destination.titleKey, bundle: .main)))
    }
}
