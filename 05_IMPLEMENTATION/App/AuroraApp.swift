//
//  AuroraApp.swift
//  AURORA
//
//  Phase 1.3–3.0 — Native macOS SwiftUI application entry point with Photo & Video shortcuts.
//

import AppKit
import AuroraCore
import AuroraDesignSystem
import SwiftUI

@main
struct AuroraApp: App {
    @State private var container = AppContainer()
    @State private var dockIconSync = DockIconAppearanceSync()

    init() {
        // Windows share one `AppContainer`, so a tab would only mirror the first window.
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    var body: some Scene {
        WindowGroup {
            ContentView(container: container)
                .frame(
                    minWidth: AuroraDesignTokens.Layout.minWindowWidth,
                    minHeight: AuroraDesignTokens.Layout.minWindowHeight
                )
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    container.shutdown()
                }
        }
        .defaultSize(
            width: AuroraDesignTokens.Layout.defaultWindowWidth,
            height: AuroraDesignTokens.Layout.defaultWindowHeight
        )
        .windowResizability(.contentMinSize)
        .commands {
            // View → Show/Hide Sidebar (⌃⌘S).
            SidebarCommands()

            CommandGroup(replacing: .newItem) {
                Button {
                    container.openUnifiedFromPanel()
                } label: {
                    Text("home.action.open.title", bundle: .main)
                }
                .keyboardShortcut(container.shortcut(for: .openMedia))

                Button {
                    container.addFoldersFromPanel()
                } label: {
                    Text("menu.add_folder", bundle: .main)
                }
                .keyboardShortcut("o", modifiers: [.command, .option])

                Button {
                    container.openURLFromPanel()
                } label: {
                    Text("home.action.open_url.title", bundle: .main)
                }
                .keyboardShortcut(container.shortcut(for: .openURL))

                Button {
                    container.openWebConnectFromPanel()
                } label: {
                    Text("WebConnect…")
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])

                Divider()

                Button {
                    container.openPhotosFromPanel()
                } label: {
                    Text("toolbar.open_photos", bundle: .main)
                }

                Button {
                    container.openVideosFromPanel()
                } label: {
                    Text("toolbar.open_videos", bundle: .main)
                }
            }

            CommandGroup(after: .textEditing) {
                Divider()
                Button("Find…") {
                    container.requestSearchFocus()
                }
                .keyboardShortcut(container.shortcut(for: .find))
            }

            CommandGroup(after: .sidebar) {
                Button("Home") { container.selectedDestination = .home }
                    .keyboardShortcut(container.shortcut(for: .goHome))
                Button("All Media") { container.selectedDestination = .allMedia }
                    .keyboardShortcut(container.shortcut(for: .goAllMedia))
                Button("Photos") { container.selectedDestination = .photos }
                    .keyboardShortcut(container.shortcut(for: .goPhotos))
                Button("Videos") { container.selectedDestination = .videos }
                    .keyboardShortcut(container.shortcut(for: .goVideos))
                Button("Favorites") { container.selectedDestination = .favorites }
                    .keyboardShortcut(container.shortcut(for: .goFavorites))

                Divider()

                Button {
                    guard container.canToggleInspector else { return }
                    withAnimation(.smooth(duration: 0.22)) {
                        container.isInspectorPresented.toggle()
                    }
                } label: {
                    Text(container.isInspectorPresented ? "menu.hide_inspector" : "menu.show_inspector", bundle: .main)
                }
                .keyboardShortcut(container.shortcut(for: .toggleInspector))
                .disabled(!container.canToggleInspector)

                Button {
                    container.toggleMiniPlayer()
                } label: {
                    Text("video.mini_player", bundle: .main)
                }
                .keyboardShortcut(container.shortcut(for: .toggleMiniPlayer))
                .disabled(container.videoEngine == nil)

                Divider()

                Button {
                    container.rotateLeft()
                } label: {
                    Text("photo.rotate_left", bundle: .main)
                }
                .keyboardShortcut(container.shortcut(for: .rotateLeft))
                .disabled(container.currentImage == nil)

                Button {
                    container.rotateRight()
                } label: {
                    Text("photo.rotate_right", bundle: .main)
                }
                .keyboardShortcut(container.shortcut(for: .rotateRight))
                .disabled(container.currentImage == nil)

                Divider()

                GridZoomMenuItems(container: container)
            }

            CommandMenu("Playback") {
                Button {
                    container.videoEngine?.togglePlayPause()
                } label: {
                    Text("video.play_pause", bundle: .main)
                }
                .disabled(container.videoEngine == nil || container.activeMediaKind != .video)

                Button {
                    container.stepMedia(by: -1)
                } label: {
                    Text(container.activeMediaKind == .photo ? "photo.previous" : "video.previous", bundle: .main)
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command])
                .disabled(!container.canStepMediaBackward || container.activeMediaKind == nil)

                Button {
                    container.stepMedia(by: 1)
                } label: {
                    Text(container.activeMediaKind == .photo ? "photo.next" : "video.next", bundle: .main)
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command])
                .disabled(!container.canStepMediaForward || container.activeMediaKind == nil)

                Divider()

                Button {
                    container.videoEngine?.seek(by: -10)
                } label: {
                    Text("video.skip_back", bundle: .main)
                }
                .disabled(container.videoEngine == nil || container.activeMediaKind != .video)

                Button {
                    container.videoEngine?.seek(by: 10)
                } label: {
                    Text("video.skip_forward", bundle: .main)
                }
                .disabled(container.videoEngine == nil || container.activeMediaKind != .video)

                Divider()

                Button {
                    container.videoEngine?.toggleMute()
                } label: {
                    Text("video.mute", bundle: .main)
                }
                .disabled(container.videoEngine == nil || container.activeMediaKind != .video)

                Button {
                    container.videoEngine?.setLoop(!container.videoSnapshot.isLooping)
                } label: {
                    Text("video.loop", bundle: .main)
                }
                .disabled(container.videoEngine == nil || container.activeMediaKind != .video)

                Divider()

                Button {
                    container.toggleSlideshow()
                } label: {
                    Text(container.isSlideshowActive ? "Stop Slideshow" : "Start Slideshow")
                }
                .keyboardShortcut(container.shortcut(for: .toggleSlideshow))
                .disabled(container.photoMediaItems.isEmpty)

                Divider()

                Button {
                    NSApp.keyWindow?.toggleFullScreen(nil)
                } label: {
                    Text("photo.fullscreen", bundle: .main)
                }
                .keyboardShortcut("f", modifiers: [.command, .control])
            }

            CommandMenu("Tools") {
                Button("Find Exact Duplicates…") {
                    container.isDuplicateFinderPresented = true
                }
                .keyboardShortcut(container.shortcut(for: .findDuplicates))
                .disabled(container.visibleMediaItems.count < 2)

                Button("Batch Rename…") {
                    container.isBatchRenamePresented = true
                }
                .keyboardShortcut(container.shortcut(for: .batchRename))
                .disabled(container.targetItemsForBatchTools.isEmpty)

                Button("Batch Convert & Resize…") {
                    container.isBatchConvertPresented = true
                }
                .keyboardShortcut(container.shortcut(for: .batchConvert))
                .disabled(!container.targetItemsForBatchTools.contains { $0.kind == .photo })

                Button("Generate Contact Sheet…") {
                    container.isContactSheetPresented = true
                }
                .keyboardShortcut(container.shortcut(for: .contactSheet))
                .disabled(!container.targetItemsForBatchTools.contains { $0.kind == .photo })

                Divider()

                Button("Command Palette…") {
                    container.isCommandPalettePresented.toggle()
                }
                .keyboardShortcut("k", modifiers: [.command])
            }
        }

        Settings {
            SettingsRootView(container: container)
        }
    }
}

/// A view of its own, so the menu items refresh when the stored size or view mode changes.
private struct GridZoomMenuItems: View {
    let container: AppContainer

    @AppStorage(GridZoom.sizeKey) private var thumbnailSize: Double = GridZoom.defaultSize
    @AppStorage(GridZoom.viewModeKey) private var viewMode: LibraryViewMode = .grid

    private var isUnavailable: Bool {
        let dest = container.selectedDestination
        let isVaultLocked = dest.isProtectedVault && !container.unlockedVaultSections.contains(dest)
        return !container.isShowingMediaGrid || viewMode != .grid || dest == .home || isVaultLocked
    }

    var body: some View {
        Button("Zoom In") {
            thumbnailSize = GridZoom.larger(than: thumbnailSize)
        }
        .keyboardShortcut("=", modifiers: .command)
        .disabled(isUnavailable)

        Button("Zoom Out") {
            thumbnailSize = GridZoom.smaller(than: thumbnailSize)
        }
        .keyboardShortcut("-", modifiers: .command)
        .disabled(isUnavailable)

        Button("Reset Grid Size") {
            thumbnailSize = GridZoom.defaultSize
        }
        .keyboardShortcut("0", modifiers: .command)
        .disabled(isUnavailable)
    }
}

extension KeyboardShortcutBinding {
    /// Nil when the binding cannot safely become a menu shortcut.
    var swiftUIShortcut: KeyboardShortcut? {
        // Without ⌘ or ⌃ a menu shortcut would swallow ordinary typing.
        guard command || control else { return nil }
        // Reserved for the Command Palette, WebConnect, Add Folder, Sidebar and Full Screen.
        let isPalette = normalizedKey == "k" && command && !shift && !option && !control
        let isWebConnect = normalizedKey == "l" && command && shift && !option && !control
        let isAddFolder = normalizedKey == "o" && command && option && !shift && !control
        let isSidebar = normalizedKey == "s" && command && control && !shift && !option
        let isFullScreen = normalizedKey == "f" && command && control && !shift && !option
        guard !isPalette, !isWebConnect, !isAddFolder, !isSidebar, !isFullScreen, normalizedKey.count == 1, let character = normalizedKey.first
        else { return nil }

        var modifiers: EventModifiers = []
        if command { modifiers.insert(.command) }
        if shift { modifiers.insert(.shift) }
        if option { modifiers.insert(.option) }
        if control { modifiers.insert(.control) }
        return KeyboardShortcut(KeyEquivalent(character), modifiers: modifiers)
    }

    func matches(_ event: NSEvent) -> Bool {
        guard swiftUIShortcut != nil,
              let pressedKey = event.charactersIgnoringModifiers?.lowercased(),
              pressedKey == normalizedKey
        else { return false }

        var expected: NSEvent.ModifierFlags = []
        if command { expected.insert(.command) }
        if shift { expected.insert(.shift) }
        if option { expected.insert(.option) }
        if control { expected.insert(.control) }
        return event.modifierFlags.intersection([.command, .option, .control, .shift]) == expected
    }
}

extension AppContainer {
    func currentBinding(for action: AppShortcutAction) -> KeyboardShortcutBinding {
        _ = shortcutRevision // Observed, so views refresh after Settings changes.
        return shortcutStore.binding(for: action)
    }

    func shortcut(for action: AppShortcutAction) -> KeyboardShortcut? {
        currentBinding(for: action).swiftUIShortcut
    }

    func shortcutLabel(for action: AppShortcutAction) -> String? {
        let binding = currentBinding(for: action)
        return binding.swiftUIShortcut == nil ? nil : binding.displayString
    }

    /// Tooltip text, followed by the shortcut when there is one.
    func toolbarHelp(_ key: String.LocalizationValue, shortcut: String?) -> String {
        let title = String(localized: key, bundle: .main)
        guard let shortcut else { return title }
        return "\(title) (\(shortcut))"
    }
}

/// Keeps the Dock icon matched to the active Light / Dark appearance while AURORA is running.
@MainActor
final class DockIconAppearanceSync {
    /// Captured before any override so Dark Mode always restores the original bundled icon.
    static let darkIcon: NSImage = (NSApplication.shared.applicationIconImage.copy() as? NSImage)
        ?? NSApplication.shared.applicationIconImage

    private var appearanceObservation: NSKeyValueObservation?

    init() {
        _ = Self.darkIcon
        apply(for: NSApplication.shared.effectiveAppearance)
        appearanceObservation = NSApplication.shared.observe(
            \.effectiveAppearance,
            options: [.new]
        ) { [weak self] app, _ in
            let appearance = app.effectiveAppearance
            Task { @MainActor [weak self] in
                self?.apply(for: appearance)
            }
        }
    }

    private func apply(for appearance: NSAppearance) {
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let target: NSImage = isDark
            ? Self.darkIcon
            : (NSImage(named: "AuroraLogoLight") ?? Self.darkIcon)
        if NSApplication.shared.applicationIconImage !== target {
            NSApplication.shared.applicationIconImage = target
        }
    }
}
