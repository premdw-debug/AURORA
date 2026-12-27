//
//  InspectorViews.swift
//  AURORA
//

import AuroraCore
import AuroraDesignSystem
import MediaImageEngine
import MediaVideoEngine
import SwiftUI
import UniformTypeIdentifiers

/// The one curve for everything that moves with the Inspector.
enum InspectorMotion {
    static let animation = Animation.smooth(duration: 0.25)
}

/// Detail content plus a trailing Inspector column that SwiftUI lays out itself, so both move
/// in one transaction. The window toolbar spans the two, so its width never changes.
struct InspectorHost: View {
    @Bindable var container: AppContainer
    let homeSearch: HomeSearchModel

    @AppStorage("aurora.inspectorWidth") private var storedWidth = Double(AuroraDesignTokens.Layout.defaultInspectorWidth)
    @State private var draggedWidth: Double?
    @State private var dragStartWidth: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let widthRange: ClosedRange<Double> = 240...360

    private var width: Double {
        clamped(draggedWidth ?? storedWidth)
    }

    private func clamped(_ value: Double) -> Double {
        min(max(value, Self.widthRange.lowerBound), Self.widthRange.upperBound)
    }

    var body: some View {
        HStack(spacing: 0) {
            DetailView(container: container, homeSearch: homeSearch)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if container.isInspectorPresented {
                HStack(spacing: 0) {
                    resizeHandle
                    InspectorPanel(container: container)
                        .frame(width: width)
                }
                .transition(.move(edge: .trailing))
            }

            // Always mounted, and last, so the toggle follows the detail view's own toolbar items.
            Color.clear
                .frame(width: 0)
                .toolbar {
                    if container.canToggleInspector {
                        ToolbarItem(placement: .automatic) {
                            toggleButton
                        }
                    }
                }
        }
        // Keyed to the flag, so the button, shortcut, menu and context menu all animate alike.
        .animation(reduceMotion ? nil : InspectorMotion.animation, value: container.isInspectorPresented)
    }

    private var toggleButton: some View {
        Button {
            guard container.canToggleInspector else { return }
            container.isInspectorPresented.toggle()
        } label: {
            Label {
                Text("toolbar.inspector", bundle: .main)
            } icon: {
                Image(systemName: "sidebar.right")
            }
        }
        .help(container.toolbarHelp(
            container.isInspectorPresented ? "menu.hide_inspector" : "menu.show_inspector",
            shortcut: container.shortcutLabel(for: .toggleInspector)
        ))
        .accessibilityLabel(Text("toolbar.inspector.accessibility", bundle: .main))
    }

    private var resizeHandle: some View {
        Divider()
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .pointerStyle(.columnResize)
                    .gesture(
                        // Global space, because the handle moves as it is dragged.
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = dragStartWidth ?? width
                                dragStartWidth = start
                                draggedWidth = clamped(start - value.translation.width)
                            }
                            .onEnded { _ in
                                storedWidth = width
                                draggedWidth = nil
                                dragStartWidth = nil
                            }
                    )
                    .accessibilityElement()
                    .accessibilityLabel("Resize Inspector")
                    .accessibilityValue("\(Int(width)) points")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: storedWidth = clamped(width + 20)
                        case .decrement: storedWidth = clamped(width - 20)
                        @unknown default: break
                        }
                    }
            }
            .zIndex(1)
    }
}

private struct InspectorPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var container: AppContainer
    /// Stored, because the panel is rebuilt each time the Inspector reopens.
    @AppStorage("aurora.inspectorStatusExpanded") private var isStatusExpanded = false

    // MARK: - Inspector

    private var isInLockedVault: Bool {
        let destination = container.selectedDestination
        return destination.isProtectedVault && !container.isVaultSectionUnlocked(destination)
    }

    /// Vault items are absent from the library lists behind `selectedGridItem`, so resolve them from the visible selection.
    private var inspectedGridItem: MediaLibraryItem? {
        guard container.selectedDestination.isProtectedVault else { return container.selectedGridItem }
        let items = container.selection.items
        return items.count == 1 ? items.first : nil
    }

    private var inspectorHasContent: Bool {
        if container.activeMediaKind == .photo { return container.currentMetadata != nil }
        if container.activeMediaKind == .video { return container.videoSnapshot.metadata != nil }
        guard container.activeMediaKind == nil,
              container.selectedDestination != .home,
              !isInLockedVault
        else { return false }
        return container.selectedGridItemURLs.count > 1 || inspectedGridItem != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if inspectorHasContent {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        inspectorDetails
                    }
                    .padding(AuroraDesignTokens.Spacing.large)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    Text("inspector.empty_selection", bundle: .main)
                        .font(AuroraDesignTokens.Typography.caption)
                        .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .padding(AuroraDesignTokens.Spacing.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()
            inspectorFooter
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("inspector.accessibility.label", bundle: .main))
    }

    @ViewBuilder
    private var inspectorDetails: some View {
        if container.activeMediaKind == .photo, let meta = container.currentMetadata {
            photoInspector(meta)
        } else if container.activeMediaKind == .video, let meta = container.videoSnapshot.metadata {
            videoInspector(meta)
        } else if container.selectedGridItemURLs.count > 1 {
            multiSelectionInspector
        } else if let item = inspectedGridItem {
            gridItemInspector(item)
        }
    }

    @ViewBuilder
    private func gridItemInspector(_ item: MediaLibraryItem) -> some View {
        MediaThumbnailView(
            item: item,
            thumbnailService: container.thumbnailService,
            maxPixelSize: 520,
            contentMode: .fit
        )
        .frame(maxWidth: .infinity)
        .frame(height: 170)
        .background(AuroraDesignTokens.Palette.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(AuroraDesignTokens.Palette.cardBorder, lineWidth: 1)
        )

        inspectorHeader(
            name: item.fileName,
            url: item.url,
            kind: item.kind == .video ? "Video" : "Photo",
            details: [item.fileSizeLabel, item.dimensionsLabel]
        )

        inspectorGroup("inspector.section.file", [
            field("inspector.field.format", item.kind == .video ? "Video" : "Photo"),
            field("inspector.field.captured", item.modifiedAt?.formatted(date: .abbreviated, time: .shortened)),
            field("inspector.section.status", item.isMissing ? "Missing on disk" : nil),
        ])

        if item.mediaID != nil {
            if !container.selectedDestination.isProtectedVault {
                InspectorRatingStars(rating: item.rating) { rating in
                    container.setRating(rating, for: item.url)
                }
                .id(item.url)
            }

            HStack(spacing: 8) {
                if container.selectedDestination == .hidden {
                    inspectorAction("Unhide", "eye") { container.unhideMediaItem(item) }
                    trashAction(item)
                } else if container.selectedDestination == .recentlyDeleted {
                    inspectorAction("Restore", "arrow.uturn.backward") { container.restoreFromRecentlyDeleted(item) }
                } else {
                    inspectorAction(item.isFavorite ? "Favorited" : "Favorite",
                                    item.isFavorite ? "heart.fill" : "heart",
                                    tint: item.isFavorite ? .red : nil) {
                        container.toggleFavorite(for: item.url)
                    }
                    inspectorAction("Hide", "eye.slash") { container.hideMediaItem(item) }
                    trashAction(item)
                }
            }

            if !container.selectedDestination.isProtectedVault {
                tagsEditor(for: item)
                collectionToggles(for: item)
            }
        }

        filePathRow(item.url)
    }

    private func trashAction(_ item: MediaLibraryItem) -> some View {
        inspectorAction("Delete", "trash") {
            container.itemToTrash = item
            container.isTrashConfirmPresented = true
        }
        .help("Move to Recently Deleted")
    }

    private func inspectorAction(
        _ title: String, _ symbol: String, tint: Color? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tint ?? Color.primary)
                    .frame(height: 16)
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(title)
    }

    private func tagsEditor(for item: MediaLibraryItem) -> some View {
        let tags = container.tags(for: item.url)
        return VStack(alignment: .leading, spacing: 8) {
            inspectorSectionTitle("Tags")
            if !tags.isEmpty {
                InspectorFlowLayout(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        HStack(spacing: 5) {
                            Text(tag)
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button {
                                container.removeTag(tag, fromMedia: item.url)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 14, height: 14)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help("Remove tag")
                            .accessibilityLabel("Remove tag \(tag)")
                        }
                        .padding(.leading, 9)
                        .padding(.trailing, 5)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(AuroraDesignTokens.Palette.chipFill))
                        .overlay(Capsule().strokeBorder(AuroraDesignTokens.Palette.cardBorder))
                    }
                }
            }
            tagField("Add tag…") {
                container.addTag(container.tagInputText, toMedia: item.url)
            }
        }
    }

    private func tagField(_ prompt: String, add: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            TextField(prompt, text: $container.tagInputText)
                .textFieldStyle(.roundedBorder)
                .onSubmit(add)
            Button("Add", action: add)
                .disabled(container.tagInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .controlSize(.small)
    }

    private func collectionToggles(for item: MediaLibraryItem) -> some View {
        let memberIDs = container.collectionIDs(for: item.url)
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                inspectorSectionTitle("Collections")
                Spacer()
                Button {
                    container.isCreateCollectionSheetPresented = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 20, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("New Collection…")
                .accessibilityLabel("New Collection")
            }
            if container.collections.isEmpty {
                Text("No collections yet")
                    .font(AuroraDesignTokens.Typography.caption)
                    .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
            }
            ForEach(container.collections) { collection in
                let isMember = memberIDs.contains(collection.id)
                Button {
                    if isMember {
                        container.removeMedia(url: item.url, fromCollection: collection.id)
                    } else {
                        container.addMedia(url: item.url, toCollection: collection.id)
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: isMember ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isMember ? Color.accentColor : Color.secondary)
                        Text(collection.name)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 11.5))
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isMember ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private var multiSelectionInspector: some View {
        let selection = container.selection
        let videos = selection.items.filter { $0.kind == .video }.count
        let photos = selection.items.count - videos

        VStack(spacing: 6) {
            Image(systemName: "square.stack")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("\(selection.items.count) items selected")
                .font(AuroraDesignTokens.Typography.headline)
                .monospacedDigit()
            Text(ByteCountFormatter.string(fromByteCount: selection.totalBytes, countStyle: .file))
                .font(AuroraDesignTokens.Typography.numericCaption)
                .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)

        inspectorGroup("inspector.section.file", [
            photos > 0 ? InspectorField(label: "Photos", value: "\(photos)") : nil,
            videos > 0 ? InspectorField(label: "Videos", value: "\(videos)") : nil,
        ])

        if selection.hasIndexed && !container.selectedDestination.isProtectedVault {
            HStack {
                inspectorAction(selection.allFavorite ? "Unfavorite All" : "Favorite All",
                                selection.allFavorite ? "heart.slash" : "heart") {
                    container.setFavorite(!selection.allFavorite, for: selection.items)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                inspectorSectionTitle("Tags")
                tagField("Add a tag to all…") {
                    container.addTag(container.tagInputText, toMediaItems: selection.items)
                }
            }
        }
    }

    @ViewBuilder
    private func photoInspector(_ meta: ImageMetadata) -> some View {
        inspectorHeader(
            name: meta.fileName,
            url: container.activePhotoURL,
            kind: "Photo",
            details: [meta.fileSizeLabel, meta.dimensionsLabel]
        )
        inspectorGroup("inspector.section.file", [
            field("inspector.field.format", meta.formatName),
            field("inspector.field.color_space", meta.colorSpaceName),
            field("inspector.field.bit_depth", meta.bitDepth.map { "\($0)-bit" }),
            field("inspector.field.alpha", meta.hasAlpha ? "Yes" : nil),
            field("inspector.field.frames", meta.frameCount > 1 ? "\(meta.frameCount)" : nil),
            field("inspector.field.transform",
                  container.currentTransform.isIdentity ? nil : container.currentTransform.summaryLabel),
        ])
        inspectorGroup("inspector.section.exif", [
            field("inspector.field.camera", meta.cameraSummaryLabel),
            field("inspector.field.lens", meta.lensModel),
            field("inspector.field.focal_length", meta.focalLengthLabel),
            field("inspector.field.aperture", meta.apertureLabel),
            field("inspector.field.shutter", meta.shutterSpeedLabel),
            field("inspector.field.iso", meta.isoLabel),
            field("inspector.field.captured", meta.capturedAt?.formatted(date: .abbreviated, time: .shortened)),
        ])
        if let url = container.activePhotoURL {
            filePathRow(url)
        }
    }

    @ViewBuilder
    private func videoInspector(_ meta: VideoMetadata) -> some View {
        inspectorHeader(
            name: meta.fileName,
            url: container.activeVideoURL,
            kind: "Video",
            details: [meta.fileSizeLabel, meta.dimensionsLabel]
        )
        inspectorGroup("inspector.section.video", [
            field("inspector.field.duration", meta.duration > 0 ? VideoMetadata.formatTime(meta.duration) : nil),
            field("inspector.field.fps", meta.fps > 0 ? meta.fpsLabel : nil),
            field("inspector.field.video_codec", meta.videoCodec),
            field("inspector.field.audio_codec", meta.audioCodec),
            field("inspector.field.hwdec", meta.hwdecCurrent),
            field("inspector.field.dropped", "\(container.videoSnapshot.dropFrameCount)"),
        ])
        if let url = container.activeVideoURL {
            filePathRow(url)
        }
    }

    private func inspectorHeader(name: String, url: URL?, kind: String, details: [String?]) -> some View {
        let format = url?.pathExtension.uppercased() ?? ""
        return VStack(alignment: .leading, spacing: 5) {
            Text(name)
                .font(AuroraDesignTokens.Typography.headline)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(name)
            HStack(spacing: 6) {
                Text(format.isEmpty ? kind : format)
                    .font(.system(size: 9.5, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(AuroraDesignTokens.Palette.metadataChipFill))
                    .accessibilityLabel("\(kind) \(format)")
                Text(details.compactMap { $0 }.joined(separator: " · "))
                    .font(AuroraDesignTokens.Typography.numericCaption)
                    .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inspectorSectionTitle(_ title: String) -> some View {
        Text(title)
            .font(AuroraDesignTokens.Typography.caption.weight(.semibold))
            .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
            .accessibilityAddTraits(.isHeader)
    }

    private func field(_ labelKey: String.LocalizationValue, _ value: String?) -> InspectorField? {
        value.map { InspectorField(label: String(localized: labelKey, bundle: .main), value: $0) }
    }

    @ViewBuilder
    private func inspectorGroup(_ titleKey: String.LocalizationValue, _ fields: [InspectorField?]) -> some View {
        let rows = fields.compactMap { $0 }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                inspectorSectionTitle(String(localized: titleKey, bundle: .main))
                    .padding(.bottom, 4)
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Divider().opacity(colorScheme == .dark ? 0.6 : 1) }
                    HStack(alignment: .firstTextBaseline, spacing: AuroraDesignTokens.Spacing.small) {
                        Text(row.label)
                            .font(AuroraDesignTokens.Typography.caption)
                            .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
                            .frame(width: 86, alignment: .leading)
                        Text(row.value)
                            .font(AuroraDesignTokens.Typography.numericCaption)
                            .monospacedDigit()
                            .foregroundStyle(AuroraDesignTokens.Colors.primaryText)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .help(row.value)
                    }
                    .padding(.vertical, 5)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func filePathRow(_ url: URL) -> some View {
        HStack(spacing: 8) {
            Text(url.path(percentEncoded: false))
                .font(.system(size: 10.5))
                .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help("Reveal in Finder")
            .accessibilityLabel("Reveal in Finder")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AuroraDesignTokens.Palette.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(AuroraDesignTokens.Palette.cardBorder))
        .help(url.path(percentEncoded: false))
    }

    /// Progress and errors stay visible; diagnostics fold away.
    private var inspectorFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let progress = container.indexingProgress {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Indexing \(progress.folderName): \(progress.scannedCount)")
                        .font(AuroraDesignTokens.Typography.numericCaption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            if let errorMessage = container.lastErrorMessage {
                Text(errorMessage)
                    .font(AuroraDesignTokens.Typography.caption)
                    .foregroundStyle(.red)
                    .lineLimit(3)
                    .help(errorMessage)
            }
            DisclosureGroup(isExpanded: $isStatusExpanded) {
                VStack(alignment: .leading, spacing: 3) {
                    if !container.sqliteVersion.isEmpty {
                        Text(String(format: String(localized: "inspector.sqlite_version", bundle: .main), container.sqliteVersion))
                    } else {
                        Text("inspector.sqlite_unavailable", bundle: .main)
                    }
                    if let mpvVersion = container.videoEngine?.clientAPIVersion {
                        Text("libmpv \(mpvVersion)")
                    }
                    Text(String(format: String(localized: "inspector.folder_count", bundle: .main), container.indexedFolders.count))
                    if container.openedPhotoCount > 0 {
                        Text(String(format: String(localized: "inspector.opened_photos", bundle: .main), container.openedPhotoCount))
                    }
                }
                .font(AuroraDesignTokens.Typography.numericCaption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            } label: {
                Text("inspector.section.status", bundle: .main)
                    .font(AuroraDesignTokens.Typography.caption)
            }
            .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
        }
        .padding(.horizontal, AuroraDesignTokens.Spacing.large)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Inspector Components

private struct InspectorField {
    let label: String
    let value: String
}

private struct InspectorRatingStars: View {
    let rating: Int
    let onRate: (Int) -> Void
    @State private var hovered = 0

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { star in
                let filled = star <= (hovered > 0 ? hovered : rating)
                Button {
                    onRate(rating == star ? 0 : star)
                } label: {
                    Image(systemName: filled ? "star.fill" : "star")
                        .font(.system(size: 15))
                        .foregroundStyle(filled ? AnyShapeStyle(AuroraDesignTokens.Palette.ratingStar.opacity(hovered > 0 ? 0.75 : 1)) : AnyShapeStyle(.secondary))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovered = star } else if hovered == star { hovered = 0 }
                }
                .accessibilityLabel("Rate \(star) of 5")
                .accessibilityAddTraits(star == rating ? .isSelected : [])
            }
            Spacer()
            if rating > 0 {
                Button("Reset") { onRate(0) }
                    .buttonStyle(.plain)
                    .font(AuroraDesignTokens.Typography.caption)
                    .foregroundStyle(.secondary)
                    .help("Clear rating")
            }
        }
    }
}

/// Wraps tag capsules onto as many lines as the inspector width needs.
private struct InspectorFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(width: bounds.width, subviews: subviews).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0 && x + size.width > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            widest = max(widest, x + size.width)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return (CGSize(width: widest, height: y + lineHeight), frames)
    }
}
