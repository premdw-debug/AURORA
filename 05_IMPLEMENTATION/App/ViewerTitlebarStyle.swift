//
//  ViewerTitlebarStyle.swift
//  AURORA
//

import AuroraCore
import AuroraDesignSystem
import MediaImageEngine
import MediaVideoEngine
import SwiftUI
import UniformTypeIdentifiers

/// Styles the host window's titlebar to match the media viewer.
struct ViewerTitlebarStyle: NSViewRepresentable {
    var isViewerActive: Bool
    var showsViewerTitle: Bool

    func makeNSView(context: Context) -> StyleView {
        StyleView(frame: .zero)
    }

    func updateNSView(_ view: StyleView, context: Context) {
        view.isViewerActive = isViewerActive
        view.showsViewerTitle = showsViewerTitle
        view.apply()
    }

    final class StyleView: NSView {
        var isViewerActive = false
        var showsViewerTitle = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        /// Writes only what differs, so transitions don't trigger redundant titlebar redraws.
        func apply() {
            guard let window else { return }
            let transparent = isViewerActive
            let separator: NSTitlebarSeparatorStyle = isViewerActive ? .none : .automatic
            let title: NSWindow.TitleVisibility = isViewerActive && !showsViewerTitle ? .hidden : .visible
            let background: NSColor = isViewerActive ? .black : .windowBackgroundColor
            // A titled viewer needs light text on its black titlebar, even in Light Mode.
            let appearance = isViewerActive && showsViewerTitle ? NSAppearance(named: .darkAqua) : nil

            if window.titlebarAppearsTransparent != transparent { window.titlebarAppearsTransparent = transparent }
            if window.titlebarSeparatorStyle != separator { window.titlebarSeparatorStyle = separator }
            if window.titleVisibility != title { window.titleVisibility = title }
            if window.backgroundColor != background { window.backgroundColor = background }
            if window.appearance?.name != appearance?.name { window.appearance = appearance }

            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                if let button = window.standardWindowButton(kind), button.isHidden { button.isHidden = false }
            }
        }
    }
}
