//
//  MiniPlayerWindowController.swift
//  AURORA
//
//  Phase 3 — Floating Always-On-Top Mini-Player Window (DEC-15).
//

import AppKit
import MediaVideoEngine

/// Manages a floating, always-on-top mini-player window that borrows the live `VideoSurfaceView`
/// without recreating the underlying `libmpv` instance.
@MainActor
final class MiniPlayerWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private weak var engine: LibMPVEngine?
    private var onCloseHandler: (() -> Void)?

    var isPresented: Bool {
        window != nil
    }

    func show(engine: LibMPVEngine, onClose: @escaping () -> Void) {
        self.engine = engine
        self.onCloseHandler = onClose

        if let existing = window {
            attachSurface(from: engine, to: existing)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let initialFrame = NSRect(x: 0, y: 0, width: 480, height: 270)
        let win = NSWindow(
            contentRect: initialFrame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = engine.snapshot.metadata?.fileName ?? "AURORA Mini-Player"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.level = .floating
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.minSize = NSSize(width: 280, height: 158)
        win.aspectRatio = NSSize(width: 16, height: 9)
        win.isReleasedWhenClosed = false
        win.delegate = self

        if let screen = NSScreen.main?.visibleFrame {
            let x = screen.maxX - initialFrame.width - 28
            let y = screen.minY + 28
            win.setFrameOrigin(NSPoint(x: x, y: y))
        }

        attachSurface(from: engine, to: win)
        win.makeKeyAndOrderFront(nil)
        self.window = win
    }

    func updateTitle(_ title: String) {
        window?.title = title
    }

    func close() {
        guard let win = window else { return }
        win.delegate = nil
        win.orderOut(nil)
        win.contentView = nil
        self.window = nil
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = window else { return }
        win.delegate = nil
        win.contentView = nil
        self.window = nil
        onCloseHandler?()
    }

    private func attachSurface(from engine: LibMPVEngine, to window: NSWindow) {
        let surface = engine.surfaceView
        surface.removeFromSuperview()
        surface.frame = window.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 480, height: 270)
        surface.autoresizingMask = [.width, .height]
        window.contentView = surface
    }
}
