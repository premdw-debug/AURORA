//
//  PhotoViewerView.swift
//  AURORA
//
//  Phase 2 — Apple TV-inspired native macOS Photo Viewer powered by ImageIO (`MediaImageEngine`).
//

import AppKit
import AuroraCore
import AuroraDesignSystem
import MediaImageEngine
import SwiftUI
import Vision

struct PhotoViewerView: View {
    @Bindable var container: AppContainer

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingOriginal = false
    private var previewImage: CGImage? {
        showingOriginal ? container.rawCurrentImage ?? container.currentImage : container.currentImage
    }
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastMagnification: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero
    @State private var isFitToWindow: Bool = true
    @State private var isExportSheetPresented: Bool = false
    @State private var selectedExportFormat: ImageExportFormat = .jpeg
    @State private var exportQuality: Double = 0.92

    @AppStorage("aurora.controls.delay") private var controlsDelay = 3
    @State private var showControls: Bool = true
    @State private var isHoveringControls: Bool = false
    @State private var isPointerInside: Bool = false
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var lastHoverScheduleTime: CFAbsoluteTime = 0
    @State private var isInteracting: Bool = false
    @State private var hud = FeedbackHUDController()
    @State private var keyMonitor = WindowKeyMonitor()
    @State private var lastContainerSize: CGSize = CGSize(width: 1280, height: 720)
    @State private var isSlideshowPopoverPresented: Bool = false

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            // Stays below the toolbar, so the chrome never covers the top of a photo.
            canvasArea

            if container.currentImage != nil && showControls {
                edgeVignette
                if isPointerInside {
                    edgeNavigationButtons
                }
                floatingControlDeck
            }

            if container.isAdjustmentsPanelPresented && container.currentImage != nil {
                HStack {
                    Spacer()
                    PhotoAdjustmentsPanelView(container: container)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                        )
                        .padding(.top, 16)
                        .padding(.trailing, 16)
                        .padding(.bottom, 86)
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            if let payload = hud.payload {
                switch payload.style {
                case .center, .topTransport:
                    AppleTVFeedbackHUD(symbol: payload.symbol, text: payload.text)
                        .transition(.scale(scale: 0.94).combined(with: .opacity))
                case let .topCapsule(isForward):
                    VStack {
                        AppleTVNavigationCapsuleHUD(
                            symbol: payload.symbol,
                            text: payload.text,
                            isForward: isForward
                        )
                        .padding(.top, 20)
                        Spacer()
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if showingOriginal {
                Label("Original", systemImage: "photo.on.rectangle")
                    .font(.callout.weight(.medium)).foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.black.opacity(0.74), in: Capsule()).padding(16)
                    .allowsHitTesting(false)
            }
        }
        .transaction { if reduceMotion { $0.animation = nil; $0.disablesAnimations = true } }
        .background(Color.black)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onContinuousHover { phase in
            switch phase {
            case .active:
                isPointerInside = true
                revealControlsAndScheduleHide()
            case .ended:
                isPointerInside = false
                isHoveringControls = false
                scheduleControlsHide()
            }
        }
        .modifier(FilmstripInset(container: container))
        .navigationTitle(container.currentMetadata?.fileName ?? "")
        .navigationSubtitle(viewerSubtitle)
        .toolbar {
            PhotoViewerToolbar(
                container: container,
                isSlideshowPopoverPresented: $isSlideshowPopoverPresented,
                isExportSheetPresented: $isExportSheetPresented,
                stepFrame: { stepFrame(by: $0) }
            )
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        // The first decode finishes after `onAppear`; start the idle timer then.
        .onChange(of: container.isDecodingPhoto) { _, isDecoding in
            if !isDecoding { scheduleControlsHide() }
        }
        .onChange(of: controlsDelay) { _, _ in
            revealControlsPermanently()
            scheduleControlsHide()
        }
        .onChange(of: container.currentTransform.swapsDimensions) { _, _ in constrainPan() }
        .onChange(of: container.currentEditRecipe) { _, _ in showingOriginal = false }
        .onChange(of: container.currentFrameIndex) { _, _ in showingOriginal = false }
        .onChange(of: container.activePhotoURL) { _, _ in
            showingOriginal = false
            resetZoomAndPan()
            revealControlsAndScheduleHide()
        }
        .onChange(of: isExportSheetPresented) { _, presented in
            if presented {
                revealControlsPermanently()
            } else {
                scheduleControlsHide()
            }
        }
        .sheet(isPresented: $isExportSheetPresented) {
            exportSheet
        }
        .onAppear {
            NSApp.keyWindow?.makeFirstResponder(nil)
            revealControlsAndScheduleHide()
            installKeyboardShortcuts()
        }
        .task(id: "\(container.isSlideshowActive)-\(container.slideshowIntervalSeconds)") {
            guard container.isSlideshowActive else { return }
            while !Task.isCancelled && container.isSlideshowActive {
                let ns = UInt64(max(1.0, container.slideshowIntervalSeconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
                guard !Task.isCancelled && container.isSlideshowActive else { break }
                container.advanceSlideshow()
            }
        }
        .onDisappear {
            hideControlsTask?.cancel()
            keyMonitor.stop()
            container.stopSlideshow()
        }
    }

    // MARK: - Canvas

    @ViewBuilder
    private var canvasArea: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black

                if container.isDecodingPhoto && container.currentImage == nil {
                    if let url = container.activePhotoURL, let item = container.visibleItem(for: url),
                       let preview = container.thumbnailService.cachedThumbnail(for: item.url, maxPixelSize: 480) {
                        Image(decorative: preview, scale: 1).resizable().scaledToFit()
                    }
                    ProgressView().controlSize(.large).tint(.white)
                } else if let cgImage = previewImage {
                    let displaySize = fittedSize(
                        for: cgImage,
                        transform: container.currentTransform,
                        in: geometry.size
                    )
                    let activeScale = isFitToWindow ? 1.0 : zoomScale

                    Image(decorative: cgImage, scale: 1.0, orientation: .up)
                        .resizable()
                        .interpolation(isInteracting ? .medium : .high)
                        .frame(
                            width: container.currentTransform.swapsDimensions ? displaySize.height : displaySize.width,
                            height: container.currentTransform.swapsDimensions ? displaySize.width : displaySize.height
                        )
                        .scaleEffect(
                            x: container.currentTransform.flipHorizontal ? -1.0 : 1.0,
                            y: container.currentTransform.flipVertical ? -1.0 : 1.0
                        )
                        .rotationEffect(.degrees(container.currentTransform.rotationDegrees))
                        .scaleEffect(activeScale)
                        .offset(isFitToWindow ? .zero : constrained(panOffset, fitted: displaySize, viewport: geometry.size, scale: activeScale))
                        .id(container.isSlideshowActive ? "\(container.activePhotoURL?.path ?? "")-\(container.currentFrameIndex)" : "active-photo")
                        .transition(container.isSlideshowActive ? activeSlideshowTransition : .identity)
                        .animation(
                            container.isSlideshowActive && container.slideshowTransition != .none
                                ? .easeInOut(duration: 0.28)
                                : nil,
                            value: container.activePhotoURL
                        )
                        .gesture(magnificationGesture)
                        .simultaneousGesture(panGesture)
                        .onTapGesture(count: 1) {
                            revealControlsAndScheduleHide()
                        }
                        .onTapGesture(count: 2, coordinateSpace: .named("photoCanvas")) { point in
                            toggleFitAndActualSize(in: geometry.size, at: point)
                        }
                        .accessibilityLabel(Text(container.currentMetadata?.fileName ?? "Photo"))
                } else if let errorMessage = container.lastErrorMessage {
                    AuroraEmptyStateView(
                        systemImage: "exclamationmark.triangle",
                        title: String(localized: "photo.error.title", bundle: .main),
                        message: errorMessage
                    )
                } else {
                    AuroraEmptyStateView(
                        systemImage: "photo.on.rectangle.angled",
                        title: String(localized: "empty.photos.title", bundle: .main),
                        message: String(localized: "empty.photos.message", bundle: .main)
                    )
                }

                if container.isDecodingPhoto && container.currentImage != nil {
                    VStack {
                        HStack {
                            Spacer()
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                                .padding(10)
                                .background(AppleTVGlassBackground(cornerRadius: 14, opacity: 0.5))
                                .padding(20)
                        }
                        Spacer()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .coordinateSpace(name: "photoCanvas")
            .onAppear {
                lastContainerSize = geometry.size
            }
            .onChange(of: geometry.size) { _, newSize in
                lastContainerSize = newSize
                constrainPan()
            }
        }
    }

    // MARK: - Apple TV Chrome

    private var edgeVignette: some View {
        VStack(spacing: 0) {
            Spacer()

            LinearGradient(
                colors: [.clear, .black.opacity(0.5)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 110)
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    /// The one place the queue position is shown.
    private var viewerSubtitle: String {
        guard let meta = container.currentMetadata else { return "" }
        var parts: [String] = []
        if let index = container.currentQueueIndex, container.activeQueueItems.count > 1 {
            parts.append("\(index + 1) of \(container.activeQueueItems.count)")
        }
        parts.append(meta.dimensionsLabel)
        parts.append(meta.fileSizeLabel)
        if meta.frameCount > 1 {
            parts.append("Frame \(container.currentFrameIndex + 1)/\(meta.frameCount)")
        }
        if !container.currentTransform.isIdentity {
            parts.append(container.currentTransform.summaryLabel)
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var edgeNavigationButtons: some View {
        if container.photoURLs.count > 1 {
            HStack {
                if container.canStepBackward {
                    AppleTVEdgeChevron(systemImage: "chevron.left", helpText: "photo.previous") {
                        stepPhoto(by: -1)
                    }
                    .onHover { setHoveringControls($0) }
                    .padding(.leading, 14)
                }

                Spacer()

                if container.canStepForward {
                    AppleTVEdgeChevron(systemImage: "chevron.right", helpText: "photo.next") {
                        stepPhoto(by: 1)
                    }
                    .onHover { setHoveringControls($0) }
                    .padding(.trailing, 14)
                }
            }
            .transition(.opacity)
        }
    }

    private var floatingControlDeck: some View {
        VStack {
            Spacer()

            HStack(spacing: 8) {
                // Zoom cluster
                HStack(spacing: 4) {
                    AppleTVIconButton(
                        systemImage: "minus.magnifyingglass",
                        font: .system(size: 14, weight: .semibold),
                        size: 34,
                        isDisabled: container.currentImage == nil,
                        helpText: "photo.zoom_out"
                    ) {
                        adjustZoom(by: 0.8)
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            resetZoomAndPan()
                        }
                        hud.show(symbol: "arrow.up.left.and.arrow.down.right", text: "Fit")
                    } label: {
                        Text(isFitToWindow ? String(localized: "photo.fit", bundle: .main) : zoomLabel)
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.82))
                            .frame(minWidth: 46, minHeight: 28)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.white.opacity(0.06))
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(container.currentImage == nil)
                    .help("Fit to window (0). Right-click for zoom levels.")
                    .contextMenu {
                        Button("Fit to Window") { resetZoomAndPan() }
                        Divider()
                        ForEach([25, 50, 100, 200, 400], id: \.self) { percent in
                            Button("\(percent)%") { setPixelZoom(CGFloat(percent) / 100) }
                        }
                    }

                    AppleTVIconButton(
                        systemImage: "plus.magnifyingglass",
                        font: .system(size: 14, weight: .semibold),
                        size: 34,
                        isDisabled: container.currentImage == nil,
                        helpText: "photo.zoom_in"
                    ) {
                        adjustZoom(by: 1.25)
                    }
                }

                deckDivider

                if !container.currentEditRecipe.isIdentity && container.rawCurrentImage != nil {
                    Button { toggleOriginal() } label: {
                        Image(systemName: "rectangle.split.2x1")
                            .foregroundStyle(showingOriginal ? Color.mint : Color.white)
                            .frame(width: 32, height: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(showingOriginal ? "Show edits (O)" : "Show original (O)")
                    .accessibilityLabel(showingOriginal ? "Show edits" : "Show original")
                }
                // Transform cluster
                HStack(spacing: 4) {
                    AppleTVIconButton(
                        systemImage: "rotate.left",
                        font: .system(size: 14, weight: .semibold),
                        size: 34,
                        isDisabled: container.currentImage == nil,
                        helpText: "photo.rotate_left"
                    ) {
                        container.rotateLeft()
                        hud.show(symbol: "rotate.left", text: "Rotated -90°")
                    }

                    AppleTVIconButton(
                        systemImage: "rotate.right",
                        font: .system(size: 14, weight: .semibold),
                        size: 34,
                        isDisabled: container.currentImage == nil,
                        helpText: "photo.rotate_right"
                    ) {
                        container.rotateRight()
                        hud.show(symbol: "rotate.right", text: "Rotated +90°")
                    }

                    AppleTVIconButton(
                        systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                        font: .system(size: 13.5, weight: .semibold),
                        size: 34,
                        isActive: container.currentTransform.flipHorizontal,
                        isDisabled: container.currentImage == nil,
                        helpText: "photo.flip_horizontal"
                    ) {
                        container.toggleFlipHorizontal()
                        hud.show(
                            symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                            text: container.currentTransform.flipHorizontal ? "Flipped H" : "Unflipped H"
                        )
                    }

                    AppleTVIconButton(
                        systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down",
                        font: .system(size: 13.5, weight: .semibold),
                        size: 34,
                        isActive: container.currentTransform.flipVertical,
                        isDisabled: container.currentImage == nil,
                        helpText: "photo.flip_vertical"
                    ) {
                        container.toggleFlipVertical()
                        hud.show(
                            symbol: "arrow.up.and.down.righttriangle.up.righttriangle.down",
                            text: container.currentTransform.flipVertical ? "Flipped V" : "Unflipped V"
                        )
                    }

                    if !container.currentTransform.isIdentity {
                        AppleTVIconButton(
                            systemImage: "arrow.counterclockwise",
                            font: .system(size: 13.5, weight: .semibold),
                            size: 34,
                            helpText: "photo.reset_transform"
                        ) {
                            container.resetPhotoTransform()
                            hud.show(symbol: "arrow.counterclockwise", text: "Reset")
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(AppleTVGlassBackground(cornerRadius: 22, opacity: 0.54))
            .padding(.horizontal, 24)
            .padding(.bottom, 22)
            .onHover { setHoveringControls($0) }
        }
        .transition(.opacity)
    }

    private var deckDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.18))
            .frame(width: 1, height: 20)
            .padding(.horizontal, 2)
    }

    // MARK: - Export Sheet

    private var exportSheet: some View {
        VStack(alignment: .leading, spacing: AuroraDesignTokens.Spacing.large) {
            Text("photo.export.title", bundle: .main)
                .font(AuroraDesignTokens.Typography.headline)

            Picker(selection: $selectedExportFormat) {
                ForEach(ImageExportFormat.allCases) { format in
                    Text(format.displayName).tag(format)
                }
            } label: {
                Text("photo.export.format", bundle: .main)
            }

            if selectedExportFormat.supportsLossyQuality {
                VStack(alignment: .leading, spacing: AuroraDesignTokens.Spacing.xSmall) {
                    HStack {
                        Text("photo.export.quality", bundle: .main)
                        Spacer()
                        Text("\(Int((exportQuality * 100).rounded()))%")
                            .font(AuroraDesignTokens.Typography.numericCaption)
                            .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
                    }
                    Slider(value: $exportQuality, in: 0.2...1.0, step: 0.05)
                }
            }

            if !container.currentTransform.isIdentity {
                Text("photo.export.transform_note", bundle: .main)
                    .font(AuroraDesignTokens.Typography.caption)
                    .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
            }

            HStack {
                Spacer()
                Button(role: .cancel) {
                    isExportSheetPresented = false
                } label: {
                    Text("common.cancel", bundle: .main)
                }
                Button {
                    isExportSheetPresented = false
                    container.exportCurrentPhoto(
                        format: selectedExportFormat,
                        quality: exportQuality
                    )
                } label: {
                    Text("photo.export.save", bundle: .main)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(AuroraDesignTokens.Spacing.xLarge)
        .frame(width: 340)
    }

    // MARK: - Gestures

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                isInteracting = true
                isFitToWindow = false
                let delta = value / lastMagnification
                lastMagnification = value
                scaleBy(delta)
            }
            .onEnded { _ in
                lastMagnification = 1.0
                isInteracting = false
            }
    }

    private var panGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                guard !isFitToWindow else { return }
                isInteracting = true
                panOffset = CGSize(
                    width: dragStartOffset.width + value.translation.width,
                    height: dragStartOffset.height + value.translation.height
                )
                constrainPan(updateOrigin: false)
            }
            .onEnded { _ in
                dragStartOffset = panOffset
                isInteracting = false
            }
    }

    // MARK: - Keyboard Shortcuts (Window-Level)

    private func installKeyboardShortcuts() {
        keyMonitor.start { event in
            guard container.activeMediaKind == .photo else { return false }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

            switch event.keyCode {
            case 123: // Left Arrow
                if flags.isEmpty || flags == .command {
                    stepPhoto(by: -1)
                    return true
                }
            case 124: // Right Arrow
                if flags.isEmpty || flags == .command {
                    stepPhoto(by: 1)
                    return true
                }
            case 116: // Page Up
                stepPhoto(by: -1)
                return true
            case 121: // Page Down
                stepPhoto(by: 1)
                return true
            case 126: // Up Arrow (frame stepper for multi-page images)
                if flags.isEmpty, let meta = container.currentMetadata, meta.frameCount > 1 {
                    stepFrame(by: -1)
                    return true
                }
            case 125: // Down Arrow (frame stepper for multi-page images)
                if flags.isEmpty, let meta = container.currentMetadata, meta.frameCount > 1 {
                    stepFrame(by: 1)
                    return true
                }
            case 53: // Escape
                guard flags.isEmpty else { return false }
                if container.isViewerExpanded {
                    container.toggleViewerExpanded()
                    return true
                }
                if NSApp.keyWindow?.styleMask.contains(.fullScreen) == true {
                    return false
                }
                container.returnToGrid()
                return true
            case 49: // Space
                guard flags.isEmpty else { return false }
                if !event.isARepeat { toggleFitAndActualSize(in: lastContainerSize) }
                return true
            default:
                break
            }

            if flags.isEmpty, let url = container.activePhotoURL,
               let item = container.visibleItem(for: url), item.mediaID != nil,
               !container.selectedDestination.isProtectedVault {
                if ["k", "x", "b"].contains(key) {
                    if !event.isARepeat {
                        let decision: ReviewFlag? = key == "k" ? .pick : (key == "x" ? .reject : nil)
                        container.setReviewFlag(decision, for: item)
                    }
                    return true
                }
                if let stars = Int(key), (1...5).contains(stars) {
                    if !event.isARepeat { container.setRating(stars, for: url) }
                    return true
                }
                if key == "u" {
                    container.setRating(0, for: url)
                    return true
                }
                if key == "v" {
                    if !event.isARepeat { container.toggleFavorite(for: url) }
                    return true
                }
            }
            if flags.isEmpty {
                switch key {
                case "o":
                    if !event.isARepeat { toggleOriginal() }
                    return true
                case "p":
                    stepPhoto(by: -1)
                    return true
                case "n":
                    stepPhoto(by: 1)
                    return true
                case "+", "=":
                    adjustZoom(by: 1.25)
                    return true
                case "-", "_":
                    adjustZoom(by: 0.8)
                    return true
                case "0":
                    withAnimation(.easeInOut(duration: 0.18)) {
                        resetZoomAndPan()
                    }
                    hud.show(symbol: "arrow.up.left.and.arrow.down.right", text: "Fit")
                    return true
                case "r":
                    container.rotateRight()
                    hud.show(symbol: "rotate.right", text: "Rotated +90°")
                    return true
                case "f":
                    container.toggleViewerExpanded()
                    return true
                case "h":
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showControls.toggle()
                    }
                    return true
                default:
                    break
                }
            } else if flags == .shift && key == "r" {
                container.rotateLeft()
                hud.show(symbol: "rotate.left", text: "Rotated -90°")
                return true
            }

            return false
        }
    }

    private var activeSlideshowTransition: AnyTransition {
        switch container.slideshowTransition {
        case .crossfade:
            return .opacity
        case .slide:
            return .asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading))
        case .none:
            return .identity
        }
    }

    // MARK: - Helpers

    private func stepPhoto(by delta: Int) {
        revealControlsAndScheduleHide()
        let queue = container.activeQueueItems
        guard let idx = container.currentQueueIndex else { return }
        let target = idx + delta
        guard target >= 0 && target < queue.count else { return }
        container.stepMedia(by: delta)
    }

    private func stepFrame(by delta: Int) {
        guard let meta = container.currentMetadata, meta.frameCount > 1 else { return }
        let target = container.currentFrameIndex + delta
        guard target >= 0 && target < meta.frameCount else { return }
        revealControlsAndScheduleHide()
        container.selectFrame(at: target)
        hud.show(
            symbol: delta > 0 ? "chevron.down" : "chevron.up",
            text: "F\(target + 1)/\(meta.frameCount)",
            duration: 0.55,
            style: .topCapsule(isForward: delta > 0)
        )
    }

    private func toggleOriginal() {
        guard !container.currentEditRecipe.isIdentity, container.rawCurrentImage != nil else { return }
        showingOriginal.toggle()
        constrainPan()
        revealControlsAndScheduleHide()
    }

    private func toggleFitAndActualSize(in size: CGSize, at point: CGPoint? = nil) {
        guard let cgImage = previewImage else { return }
        revealControlsAndScheduleHide()
        withAnimation(.easeInOut(duration: 0.18)) {
            if isFitToWindow {
                let displaySize = fittedSize(for: cgImage, transform: container.currentTransform, in: size)
                isFitToWindow = false
                zoomScale = actualSizeScale(for: cgImage, fitted: displaySize)
                if let point {
                    panOffset = CGSize(width: (point.x - size.width / 2) * (1 - zoomScale),
                                       height: (point.y - size.height / 2) * (1 - zoomScale))
                }
                constrainPan()
                hud.show(symbol: "plus.magnifyingglass", text: "100%", duration: 0.65)
            } else {
                resetZoomAndPan()
                hud.show(symbol: "arrow.up.left.and.arrow.down.right", text: "Fit", duration: 0.65)
            }
        }
    }

    private func fittedSize(for image: CGImage, transform: ImageOrientationTransform, in containerSize: CGSize) -> CGSize {
        let imgW = CGFloat(transform.swapsDimensions ? image.height : image.width)
        let imgH = CGFloat(transform.swapsDimensions ? image.width : image.height)
        guard imgW > 0, imgH > 0, containerSize.width > 0, containerSize.height > 0 else {
            return .zero
        }
        let scale = min(containerSize.width / imgW, containerSize.height / imgH, 1.0)
        return CGSize(width: imgW * scale, height: imgH * scale)
    }

    private func actualSizeScale(for image: CGImage, fitted: CGSize) -> CGFloat {
        let fittedNaturalWidth = container.currentTransform.swapsDimensions ? fitted.height : fitted.width
        guard fittedNaturalWidth > 0 else { return 1.0 }
        return CGFloat(image.width) / (fittedNaturalWidth * displayScale)
    }

    private var pixelScale: CGFloat {
        guard let image = previewImage else { return 1 }
        let fitted = fittedSize(for: image, transform: container.currentTransform, in: lastContainerSize)
        return actualSizeScale(for: image, fitted: fitted)
    }

    private var zoomLabel: String { "\(Int((100 * zoomScale / pixelScale).rounded()))%" }

    private func setPixelZoom(_ ratio: CGFloat) {
        isFitToWindow = false
        scaleBy(ratio * pixelScale / zoomScale)
        revealControlsAndScheduleHide()
    }

    private func scaleBy(_ factor: CGFloat) {
        let previous = zoomScale
        let unit = pixelScale
        zoomScale = min(max(previous * factor, min(0.2, unit / 4)), max(8, unit * 4))
        panOffset = CGSize(width: panOffset.width * zoomScale / previous,
                           height: panOffset.height * zoomScale / previous)
        constrainPan()
    }

    private func constrained(_ offset: CGSize, fitted: CGSize, viewport: CGSize, scale: CGFloat) -> CGSize {
        let x = max(0, (fitted.width * scale - viewport.width) / 2)
        let y = max(0, (fitted.height * scale - viewport.height) / 2)
        return CGSize(width: min(x, max(-x, offset.width)), height: min(y, max(-y, offset.height)))
    }

    private func constrainPan(updateOrigin: Bool = true) {
        guard let image = previewImage else { return }
        let fitted = fittedSize(for: image, transform: container.currentTransform, in: lastContainerSize)
        panOffset = constrained(panOffset, fitted: fitted, viewport: lastContainerSize, scale: zoomScale)
        if updateOrigin { dragStartOffset = panOffset }
    }

    private func adjustZoom(by factor: CGFloat) {
        revealControlsAndScheduleHide()
        isFitToWindow = false
        scaleBy(factor)
        hud.show(
            symbol: factor > 1 ? "plus.magnifyingglass" : "minus.magnifyingglass",
            text: zoomLabel,
            duration: 0.6
        )
    }

    private func resetZoomAndPan() {
        isFitToWindow = true
        zoomScale = 1.0
        lastMagnification = 1.0
        panOffset = .zero
        dragStartOffset = .zero
    }

    private func setHoveringControls(_ hovering: Bool) {
        isHoveringControls = hovering
        if hovering { revealControlsPermanently() } else { scheduleControlsHide() }
    }

    private func revealControlsAndScheduleHide() {
        let now = CFAbsoluteTimeGetCurrent()
        if !showControls {
            withAnimation(.easeOut(duration: 0.2)) {
                showControls = true
            }
            lastHoverScheduleTime = now
            scheduleControlsHide()
            return
        }
        // Throttle Task reallocation during continuous hover motion.
        guard now - lastHoverScheduleTime >= 0.4 else { return }
        lastHoverScheduleTime = now
        scheduleControlsHide()
    }

    private func revealControlsPermanently() {
        hideControlsTask?.cancel()
        if !showControls {
            withAnimation(.easeOut(duration: 0.2)) {
                showControls = true
            }
        }
    }

    private func scheduleControlsHide() {
        hideControlsTask?.cancel()
        guard controlsDelay > 0, container.currentImage != nil, !isHoveringControls, !isExportSheetPresented else {
            return
        }
        hideControlsTask = Task {
            try? await Task.sleep(for: .seconds(controlsDelay))
            guard !Task.isCancelled,
                  container.currentImage != nil,
                  !isHoveringControls,
                  !isExportSheetPresented
            else { return }
            withAnimation(.easeInOut(duration: 0.35)) {
                showControls = false
            }
        }
    }
}

/// Native window toolbar for the photo viewer. Inspector is supplied by `ContentView`.
private struct PhotoViewerToolbar: ToolbarContent {
    let container: AppContainer
    @State private var analysisShown = false
    @Binding var isSlideshowPopoverPresented: Bool
    @Binding var isExportSheetPresented: Bool
    let stepFrame: (Int) -> Void

    /// The library entry behind the photo on screen, if there is one.
    private var activeItem: MediaLibraryItem? {
        guard let url = container.activePhotoURL?.standardizedFileURL else { return nil }
        return container.visibleMediaItems.first { $0.url == url }
            ?? container.allMediaItems.first { $0.url == url }
            ?? container.openedMediaItems.first { $0.url == url }
    }

    var body: some ToolbarContent {
        let item = activeItem
        let destination = container.selectedDestination
        let isFavorite = item?.isFavorite ?? false
        let favoriteTitle = isFavorite ? "Remove from Favorites" : "Add to Favorites"
        let hasNoImage = container.currentImage == nil

        ToolbarItem(placement: .navigation) {
            Button {
                container.returnToGrid()
            } label: {
                Label("Back to Grid", systemImage: "chevron.backward")
            }
            .help("Back to Grid (Esc)")
        }

        ToolbarItem(placement: .automatic) { FilmstripButton() }
        if let meta = container.currentMetadata, meta.frameCount > 1 {
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    stepFrame(-1)
                } label: {
                    Label("Previous Frame", systemImage: "chevron.up")
                }
                .disabled(container.currentFrameIndex <= 0)
                .help(Text("photo.frame_stepper", bundle: .main))

                Button {
                    stepFrame(1)
                } label: {
                    Label("Next Frame", systemImage: "chevron.down")
                }
                .disabled(container.currentFrameIndex + 1 >= meta.frameCount)
                .help(Text("photo.frame_stepper", bundle: .main))
            }
            ToolbarClusterBreak()
        }

        ToolbarItemGroup(placement: .automatic) {
            Button {
                if let item { container.toggleFavorite(for: item.url) }
            } label: {
                Label(favoriteTitle, systemImage: isFavorite ? "heart.fill" : "heart")
                    .foregroundStyle(isFavorite ? Color.red : Color.primary)
            }
            .disabled(item?.mediaID == nil || destination.isProtectedVault)
            .help(favoriteTitle)

            if let item, item.mediaID != nil, !destination.isProtectedVault {
                PhotoReviewMenu(container: container, item: item)
            }

            // Matches the grid context menu, which offers no trash in these two sections.
            if destination != .recentlyDeleted && destination != .openedFiles {
                Button {
                    guard let item else { return }
                    container.stopSlideshow()
                    container.itemToTrash = item
                    container.isTrashConfirmPresented = true
                } label: {
                    Label("Move to Recently Deleted", systemImage: "trash")
                }
                .disabled(item?.mediaID == nil)
                .help("Move to Recently Deleted")
            }
        }

        ToolbarClusterBreak()

        ToolbarItemGroup(placement: .automatic) {
            Button {
                isSlideshowPopoverPresented.toggle()
            } label: {
                Label("Slideshow", systemImage: container.isSlideshowActive ? "pause.circle.fill" : "play.circle")
            }
            .disabled(hasNoImage)
            .popover(isPresented: $isSlideshowPopoverPresented, arrowEdge: .bottom) {
                SlideshowPopoverView(container: container)
            }
            .help("Slideshow (⇧⌘S)")

            Button { analysisShown.toggle() } label: {
                Label("Image Analysis", systemImage: "text.viewfinder")
            }
            .help("RGB histogram and on-device text recognition")
            .disabled(hasNoImage || destination.isProtectedVault)
            .popover(isPresented: $analysisShown) {
                if let image = container.currentImage, !container.selectedDestination.isProtectedVault {
                    PhotoAnalysis(image: image).id(ObjectIdentifier(image))
                }
            }

            Toggle(isOn: Binding(
                get: { container.isAdjustmentsPanelPresented },
                set: { isOn in
                    withAnimation(.easeInOut(duration: 0.2)) {
                        container.isAdjustmentsPanelPresented = isOn
                    }
                }
            )) {
                Label("Adjustments", systemImage: "slider.horizontal.3")
            }
            .disabled(hasNoImage)
            .help("Adjustments (Non-Destructive)")

            Button {
                isExportSheetPresented = true
            } label: {
                Label {
                    Text("photo.export", bundle: .main)
                } icon: {
                    Image(systemName: "square.and.arrow.up")
                }
            }
            .disabled(hasNoImage)
            .help(Text("photo.export", bundle: .main))

            Button {
                container.toggleViewerExpanded()
            } label: {
                Label {
                    Text("photo.fullscreen", bundle: .main)
                } icon: {
                    Image(systemName: container.isViewerExpanded
                        ? "arrow.down.right.and.arrow.up.left"
                        : "arrow.up.left.and.arrow.down.right")
                }
            }
            .help(Text("photo.fullscreen", bundle: .main))
        }

        ToolbarClusterBreak()
    }
}


struct FilmstripButton: View {
    @AppStorage("aurora.filmstrip") private var shown = false
    var body: some View {
        Button { shown.toggle() } label: {
            Label(shown ? "Hide Filmstrip" : "Show Filmstrip", systemImage: shown ? "film.fill" : "film")
        }
        .help(shown ? "Hide Filmstrip" : "Show Filmstrip")
    }
}

struct FilmstripInset: ViewModifier {
    let container: AppContainer
    @AppStorage("aurora.filmstrip") private var shown = false
    @AppStorage("aurora.stripHeight") private var height = 64.0

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if shown && !container.isViewerExpanded && !container.isMiniPlayerPresented,
               let index = container.currentQueueIndex {
                let queue = container.activeQueueItems
                // Only build a window around the selection even in a very large library.
                let nearby = queue[max(0, index - 30)..<min(queue.count, index + 31)]
                HStack(spacing: 12) {
                    ScrollViewReader { reader in
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 6) {
                                ForEach(nearby) { item in
                                    Button {
                                        if item.url != container.selectedGridItemURL { container.openMediaItem(item) }
                                    } label: {
                                        MediaThumbnailView(item: item, thumbnailService: container.thumbnailService,
                                                           maxPixelSize: 240, contentMode: .fit)
                                            .frame(width: height * 1.35, height: height)
                                            .clipShape(RoundedRectangle(cornerRadius: 5))
                                            .overlay(alignment: .bottomLeading) {
                                                if item.kind == .video {
                                                    Image(systemName: "play.fill").font(.caption2).padding(4)
                                                        .background(.black.opacity(0.65), in: Circle()).padding(4)
                                                }
                                            }
                                            .overlay(alignment: .topTrailing) {
                                                if item.rating > 0 {
                                                    Text("\(item.rating) ★").font(.caption2).padding(3)
                                                        .background(.black.opacity(0.7), in: Capsule()).padding(3)
                                                }
                                            }
                                            .overlay {
                                                if item.url == container.selectedGridItemURL {
                                                    RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 2)
                                                }
                                            }
                                    }
                                    .id(item.url).buttonStyle(.plain).help(item.fileName).accessibilityLabel(item.fileName)
                                    .accessibilityAddTraits(item.url == container.selectedGridItemURL ? .isSelected : [])
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                        .onChange(of: container.selectedGridItemURL, initial: true) { _, url in
                            if let url { reader.scrollTo(url, anchor: .center) }
                        }
                    }
                    Divider()
                    VStack(spacing: 4) {
                        Text("\(index + 1) / \(queue.count)")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            .accessibilityLabel("Item \(index + 1) of \(queue.count)")
                        Slider(value: $height, in: 44...104, step: 1).labelsHidden().frame(width: 82)
                            .accessibilityLabel("Filmstrip size")
                    }
                }
                .frame(height: height).padding(10).background(Color.black).environment(\.colorScheme, .dark)
            }
        }
    }
}


private struct PhotoAnalysis: View {
    let image: CGImage
    @State private var channels: [[Int]] = []
    @State private var recognize = false
    @State private var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("RGB histogram").font(.headline)
            Canvas { context, size in
                let peak = max(1, channels.flatMap { $0 }.max() ?? 1)
                let colors: [Color] = [.red, .green, .blue]
                for (channel, counts) in channels.enumerated() {
                    var path = Path()
                    for (index, count) in counts.enumerated() {
                        let point = CGPoint(x: CGFloat(index) / 255 * size.width,
                                            y: size.height * (1 - CGFloat(count) / CGFloat(peak)))
                        if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    context.stroke(path, with: .color(colors[channel]), lineWidth: 1.25)
                }
            }.frame(height: 110).background(.black).clipShape(RoundedRectangle(cornerRadius: 6))
            Text("Sampled from the current preview in sRGB.").font(.caption).foregroundStyle(.secondary)
            Divider()
            Button("Recognize Text on This Mac") { recognize = true }.disabled(recognize)
            if let result {
                ScrollView { Text(verbatim: result).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: 150)
            } else if recognize { ProgressView().controlSize(.small) }
        }
        .padding(18).frame(width: 340)
        .task {
            let input = image
            let values = await Task.detached(priority: .utility) { Self.histogram(input) }.value
            if !Task.isCancelled { channels = values }
        }
        .task(id: recognize) {
            guard recognize else { return }
            let input = image
            let text = await Task.detached(priority: .userInitiated) {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                do {
                    try VNImageRequestHandler(cgImage: input, options: [:]).perform([request])
                    let lines = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
                    return lines.isEmpty ? "No text recognized." : lines.joined(separator: "\n")
                } catch { return "Could not recognize text in this preview." }
            }.value
            if !Task.isCancelled { result = text }
        }
    }

    private nonisolated static func histogram(_ image: CGImage) -> [[Int]] {
        let side = 256
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: side * 4, space: space,
                                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return [] }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side)))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var bins = Array(repeating: Array(repeating: 0, count: 256), count: 3)
        for i in stride(from: 0, to: side * side * 4, by: 4) where pixels[i+3] > 0 {
            for c in 0..<3 { bins[c][Int(pixels[i+c])] += 1 }
        }
        return bins
    }
}
