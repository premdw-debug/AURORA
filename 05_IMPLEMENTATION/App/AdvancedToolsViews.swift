//
//  AdvancedToolsViews.swift
//  AURORA
//
//  Phase 6 — Advanced Capabilities UI:
//  Duplicate Finder, Batch Rename, Batch Convert & Resize, Contact Sheet Generator,
//  Slideshow Settings, Customizable Keyboard Shortcuts & Display HDR Diagnostics.
//

import AppKit
import AuroraCore
import AuroraDesignSystem
import AuroraIndexing
import MediaImageEngine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Duplicate Finder Sheet

struct DuplicateFinderSheetView: View {
    @Bindable var container: AppContainer
    @Environment(\.dismiss) private var dismiss

    @State private var isScanning = false
    @State private var progress: DuplicateScanProgress?
    @State private var groups: [DuplicateGroup] = []
    @State private var hasScanned = false
    @State private var scanTask: Task<Void, Never>?
    @State private var pendingTrashURL: URL?

    private var totalReclaimable: Int64 {
        groups.reduce(0) { $0 + $1.reclaimableBytes }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Find Exact Duplicates")
                        .font(.system(size: 17, weight: .semibold))
                    Text("3-stage check: File Size → Partial Hash (128 KB) → Full SHA-256")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") {
                    scanTask?.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            Divider()

            if isScanning {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                    if let progress {
                        Text("\(progress.stage) (\(progress.processedCount)/\(progress.totalCount))")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Preparing scan…")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Button("Cancel Scan") {
                        scanTask?.cancel()
                        isScanning = false
                    }
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            } else if !hasScanned {
                VStack(spacing: 12) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("Scan \(container.visibleMediaItems.count) visible media items for exact duplicates.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Button("Start Scan") {
                        startScan()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(container.visibleMediaItems.count < 2)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            } else if groups.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(.green)
                    Text("No exact duplicates found.")
                        .font(.system(size: 14, weight: .medium))
                    Text("Scanned \(container.visibleMediaItems.count) items using full SHA-256 verification.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                HStack {
                    Text("\(groups.count) duplicate group(s) found")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Text("Potential savings: \(ByteCountFormatter.string(fromByteCount: totalReclaimable, countStyle: .file))")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.orange)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(groups) { group in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("\(group.urls.count) copies · \(ByteCountFormatter.string(fromByteCount: group.fileSizeBytes, countStyle: .file)) each")
                                        .font(.system(size: 12, weight: .semibold))
                                    Spacer()
                                    Text(String(group.sha256Hex.prefix(12)))
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }

                                ForEach(group.urls, id: \.path) { url in
                                    HStack(spacing: 8) {
                                        Image(systemName: "doc")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(url.lastPathComponent)
                                                .font(.system(size: 12, weight: .medium))
                                                .lineLimit(1)
                                            Text(url.deletingLastPathComponent().path)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.head)
                                        }
                                        Spacer()
                                        Button("Reveal") {
                                            NSWorkspace.shared.activateFileViewerSelecting([url])
                                        }
                                        .controlSize(.small)
                                        Button("Remove", role: .destructive) {
                                            pendingTrashURL = url
                                        }
                                        .controlSize(.small)
                                    }
                                    .padding(.vertical, 3)
                                }
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                        }
                    }
                }
                .frame(minHeight: 240, maxHeight: 380)

                HStack {
                    Button("Rescan") {
                        startScan()
                    }
                    Spacer()
                }
            }
        }
        .padding(20)
        .frame(width: 640)
        .onDisappear {
            scanTask?.cancel()
        }
        .alert(
            "Move Duplicate to Recently Deleted?",
            isPresented: Binding(
                get: { pendingTrashURL != nil },
                set: { if !$0 { pendingTrashURL = nil } }
            ),
            presenting: pendingTrashURL
        ) { url in
            Button("Move to Recently Deleted", role: .destructive) {
                if let item = container.allMediaItems.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
                    container.moveToRecentlyDeleted(item)
                }
                pendingTrashURL = nil
                startScan()
            }
            Button("Cancel", role: .cancel) {
                pendingTrashURL = nil
            }
        } message: { url in
            Text("\(url.lastPathComponent) will be moved to AURORA's Recently Deleted section. Your original file on disk will not be moved to macOS Bin.")
        }
    }

    private func startScan() {
        scanTask?.cancel()
        let urls = container.visibleMediaItems.map(\.url)
        isScanning = true
        hasScanned = false
        progress = nil

        scanTask = Task {
            let found = await Task.detached(priority: .userInitiated) {
                DuplicateDetector.findDuplicates(in: urls) { snapshot in
                    Task { @MainActor in
                        self.progress = snapshot
                    }
                }
            }.value
            guard !Task.isCancelled else { return }
            self.groups = found
            self.hasScanned = true
            self.isScanning = false
        }
    }
}

// MARK: - Batch Rename Sheet (Dry-Run Preview)

struct BatchRenameSheetView: View {
    @Bindable var container: AppContainer
    @Environment(\.dismiss) private var dismiss

    @State private var options = BatchRenameOptions(pattern: "{name}_{index}")
    @State private var statusMessage: String?

    private var targetItems: [MediaLibraryItem] {
        container.targetItemsForBatchTools
    }

    private var previews: [BatchRenamePreview] {
        BatchRenameEngine.preview(urls: targetItems.map(\.url), options: options)
    }

    private var collisionCount: Int {
        previews.filter(\.hasCollision).count
    }

    private var errorCount: Int {
        previews.filter { $0.validationError != nil }.count
    }

    private var readyCount: Int {
        previews.filter(\.isReadyToApply).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Batch Rename (\(targetItems.count) items)")
                    .font(.system(size: 17, weight: .semibold))
                BatchScopeBadge(container: container)
                Text("Dry-run preview updates live. Tokens: {name}, {index}, {ext}. Renames sync with AURORA's catalog and FTS5 search index.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Pattern").font(.system(size: 12, weight: .medium))
                    TextField("{name}_{index}", text: $options.pattern)
                        .textFieldStyle(.roundedBorder)
                    Text("Case").font(.system(size: 12, weight: .medium))
                    Picker("", selection: $options.caseTransform) {
                        ForEach(BatchRenameCaseTransform.allCases) { c in
                            Text(c.displayName).tag(c)
                        }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("Prefix").font(.system(size: 12, weight: .medium))
                    TextField("Optional prefix", text: $options.prefix)
                        .textFieldStyle(.roundedBorder)
                    Text("Suffix").font(.system(size: 12, weight: .medium))
                    TextField("Optional suffix", text: $options.suffix)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Find").font(.system(size: 12, weight: .medium))
                    TextField("Find text", text: $options.findText)
                        .textFieldStyle(.roundedBorder)
                    Text("Replace").font(.system(size: 12, weight: .medium))
                    TextField("Replace with", text: $options.replaceText)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Start #").font(.system(size: 12, weight: .medium))
                    Stepper("\(options.startIndex)", value: $options.startIndex, in: 0...9999)
                    Text("Digits").font(.system(size: 12, weight: .medium))
                    Stepper("\(options.indexPadding)", value: $options.indexPadding, in: 1...6)
                }
            }

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(previews) { item in
                        HStack(spacing: 8) {
                            Text(item.originalFileName)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            Text(item.proposedFileName)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(item.hasCollision || item.validationError != nil ? .red : (item.isUnchanged ? .secondary : .primary))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let error = item.validationError {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.red)
                                    .help(error)
                            } else if item.hasCollision {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .foregroundStyle(.red)
                                    .help("Filename collision")
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                    }
                }
            }
            .frame(minHeight: 190, maxHeight: 280)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))

            if let statusMessage {
                Text(statusMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            HStack {
                if collisionCount > 0 || errorCount > 0 {
                    Label("\(collisionCount) collision(s), \(errorCount) error(s)", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red)
                } else {
                    Text("\(readyCount) file(s) ready to rename")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Apply Rename") {
                    let applied = container.applyBatchRename(items: targetItems, previews: previews)
                    statusMessage = "Renamed \(applied) file(s)."
                    if applied > 0 {
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(readyCount == 0 || collisionCount > 0 || errorCount > 0)
            }
        }
        .padding(20)
        .frame(width: 680)
    }
}

private struct BatchScopeBadge: View {
    let container: AppContainer

    var body: some View {
        let count = container.selectedGridItems.count
        Text(count > 1 ? "Operating on \(count) selected items" : "Operating on all visible items")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(count > 1 ? Color.accentColor : Color.secondary)
    }
}

// MARK: - Batch Convert & Resize Sheet

struct BatchConvertSheetView: View {
    @Bindable var container: AppContainer
    @Environment(\.dismiss) private var dismiss

    @State private var format: ImageExportFormat = .jpeg
    @State private var quality: Double = 0.90
    @State private var resizePreset: BatchResizePreset = .original
    @State private var suffix: String = "_converted"
    @State private var isRunning = false
    @State private var progressText = ""
    @State private var resultSummary: String?

    private var photoItems: [MediaLibraryItem] {
        container.targetItemsForBatchTools.filter { $0.kind == .photo }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Batch Convert & Resize (\(photoItems.count) photos)")
                    .font(.system(size: 17, weight: .semibold))
                BatchScopeBadge(container: container)
                Text("Saves new files to a folder you choose. Originals are never overwritten.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Form {
                Picker("Output Format", selection: $format) {
                    ForEach(ImageExportFormat.allCases) { f in
                        Text(f.displayName).tag(f)
                    }
                }
                if format.supportsLossyQuality {
                    HStack {
                        Text("Quality")
                        Slider(value: $quality, in: 0.2...1.0, step: 0.05)
                        Text("\(Int((quality * 100).rounded()))%")
                            .font(.system(size: 11, design: .monospaced))
                            .frame(width: 40, alignment: .trailing)
                    }
                }
                Picker("Resize Max Edge", selection: $resizePreset) {
                    ForEach(BatchResizePreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                TextField("Filename Suffix", text: $suffix)
            }
            .formStyle(.grouped)
            .frame(height: 190)

            if isRunning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(progressText)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            } else if let resultSummary {
                Text(resultSummary)
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
            }

            HStack {
                Spacer()
                Button("Close", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Choose Folder & Convert…") {
                    chooseAndConvert()
                }
                .buttonStyle(.borderedProminent)
                .disabled(photoItems.isEmpty || isRunning)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func chooseAndConvert() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Convert Here"
        guard panel.runModal() == .OK, let destFolder = panel.url else { return }

        let urls = photoItems.map(\.url)
        let opts = BatchConvertOptions(
            format: format,
            quality: quality,
            maxPixelSize: resizePreset == .original ? nil : resizePreset.rawValue,
            suffix: suffix
        )
        isRunning = true
        resultSummary = nil
        progressText = "Starting…"

        Task {
            let result = await Task.detached(priority: .userInitiated) {
                BatchConvertEngine.convert(urls: urls, destinationFolder: destFolder, options: opts) { done, total, name in
                    Task { @MainActor in
                        self.progressText = "Converting \(done)/\(total): \(name)"
                    }
                }
            }.value
            self.isRunning = false
            self.resultSummary = "Converted \(result.convertedURLs.count) image(s)" + (result.failures.isEmpty ? "." : " (\(result.failures.count) failed).")
        }
    }
}

// MARK: - Contact Sheet Generator Sheet

struct ContactSheetSheetView: View {
    @Bindable var container: AppContainer
    @Environment(\.dismiss) private var dismiss

    enum OutputKind: String, CaseIterable, Identifiable {
        case pdf = "PDF (Multi-page)"
        case png = "PNG (Single Page)"
        var id: String { rawValue }
    }

    @State private var outputKind: OutputKind = .pdf
    @State private var title: String = "AURORA Contact Sheet"
    @State private var columns: Int = 4
    @State private var rows: Int = 3
    @State private var paper: ContactSheetPaper = .a4Landscape
    @State private var background: ContactSheetBackground = .dark
    @State private var showFileNames: Bool = true
    @State private var isGenerating = false
    @State private var statusMessage: String?

    private var photoURLs: [URL] {
        container.targetItemsForBatchTools.filter { $0.kind == .photo }.map(\.url)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Generate Contact Sheet (\(photoURLs.count) photos)")
                    .font(.system(size: 17, weight: .semibold))
                BatchScopeBadge(container: container)
                Text("Exports a printable PDF overview or high-resolution PNG contact sheet.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Form {
                TextField("Title", text: $title)
                Picker("Format", selection: $outputKind) {
                    ForEach(OutputKind.allCases) { k in
                        Text(k.rawValue).tag(k)
                    }
                }
                Picker("Paper Size", selection: $paper) {
                    ForEach(ContactSheetPaper.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                Picker("Background", selection: $background) {
                    ForEach(ContactSheetBackground.allCases) { bg in
                        Text(bg.displayName).tag(bg)
                    }
                }
                Stepper("Columns: \(columns)", value: $columns, in: 2...6)
                Stepper("Rows per page: \(rows)", value: $rows, in: 2...8)
                Toggle("Show filenames", isOn: $showFileNames)
            }
            .formStyle(.grouped)
            .frame(height: 250)

            if let statusMessage {
                Text(statusMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Close", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(isGenerating ? "Generating…" : "Export…") {
                    exportContactSheet()
                }
                .buttonStyle(.borderedProminent)
                .disabled(photoURLs.isEmpty || isGenerating)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func exportContactSheet() {
        let panel = NSSavePanel()
        if outputKind == .pdf {
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = "ContactSheet.pdf"
        } else {
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "ContactSheet.png"
        }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        let urls = photoURLs
        let kind = outputKind
        let opts = ContactSheetOptions(
            title: title,
            columns: columns,
            rows: rows,
            paper: paper,
            background: background,
            showFileNames: showFileNames
        )
        isGenerating = true
        statusMessage = nil

        Task {
            do {
                let message = try await Task.detached(priority: .userInitiated) {
                    if kind == .pdf {
                        let pages = try ContactSheetGenerator.generatePDF(urls: urls, destinationURL: destinationURL, options: opts)
                        return "Saved \(pages)-page PDF to \(destinationURL.lastPathComponent)."
                    } else {
                        try ContactSheetGenerator.generatePNG(urls: urls, destinationURL: destinationURL, options: opts)
                        return "Saved PNG contact sheet to \(destinationURL.lastPathComponent)."
                    }
                }.value
                self.statusMessage = message
                self.isGenerating = false
            } catch {
                self.statusMessage = "Error: \(error.localizedDescription)"
                self.isGenerating = false
            }
        }
    }
}

// MARK: - Slideshow Popover

struct SlideshowPopoverView: View {
    @Bindable var container: AppContainer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Slideshow Settings")
                .font(.system(size: 13.5, weight: .semibold))

            Picker("Interval", selection: $container.slideshowIntervalSeconds) {
                Text("2 seconds").tag(2.0)
                Text("3 seconds").tag(3.0)
                Text("5 seconds").tag(5.0)
                Text("8 seconds").tag(8.0)
                Text("10 seconds").tag(10.0)
            }

            Picker("Transition", selection: $container.slideshowTransition) {
                ForEach(SlideshowTransition.allCases) { t in
                    Text(t.displayName).tag(t)
                }
            }

            Toggle("Loop slideshow", isOn: $container.slideshowLoop)

            Divider()

            Button {
                container.toggleSlideshow()
            } label: {
                Label(container.isSlideshowActive ? "Stop Slideshow" : "Start Slideshow", systemImage: container.isSlideshowActive ? "pause.fill" : "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(14)
        .frame(width: 240)
    }
}

// MARK: - Settings Root (Shortcuts Customization & HDR/Display Diagnostics)

struct SettingsRootView: View {
    @Bindable var container: AppContainer

    var body: some View {
        TabView {
            GeneralSettingsTabView(container: container)
                .tabItem { Label("General", systemImage: "gearshape") }
            ViewerSettingsTab()
                .tabItem { Label("Viewing", systemImage: "rectangle.on.rectangle") }
            VaultSettingsTabView(container: container)
                .tabItem { Label("Privacy & Vault", systemImage: "lock.shield") }
            ShortcutSettingsTabView(container: container)
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
            LibraryMaintenance(container: container)
                .tabItem { Label("Library", systemImage: "externaldrive") }
            DisplaySettingsTabView(container: container)
                .tabItem { Label("Display & HDR", systemImage: "sun.max") }
        }
        .frame(width: 600, height: 520)
    }
}

private struct ViewerSettingsTab: View {
    @AppStorage("aurora.filmstrip") private var filmstrip = false
    @AppStorage("aurora.stripHeight") private var height = 64.0
    @AppStorage("aurora.timeline.remaining") private var remaining = false
    @AppStorage("aurora.controls.delay") private var delay = 3

    var body: some View {
        Form {
            Section("Photos & Videos") {
                Picker("Hide controls after", selection: $delay) {
                    ForEach([2, 3, 5, 8], id: \.self) { Text("\($0) seconds").tag($0) }
                    Text("Never").tag(0)
                }
                Toggle("Show filmstrip", isOn: $filmstrip)
                LabeledContent("Thumbnail height") {
                    Slider(value: $height, in: 44...104, step: 1)
                        .frame(width: 156).accessibilityLabel("Filmstrip height")
                    Text("\(Int(height)) pt").monospacedDigit().frame(width: 54, alignment: .trailing)
                }.disabled(!filmstrip)
            }
            Section("Photo Viewer") {
                LabeledContent("Fit or view actual pixels", value: "Space or double-click")
                LabeledContent("Compare with original", value: "O")
                LabeledContent("Zoom presets", value: "Right-click the zoom level")
            }
            Section("Video Player") {
                Toggle("Show time remaining instead of duration", isOn: $remaining)
                LabeledContent("Fine seeking", value: "Option-drag the timeline")
                LabeledContent("Jump to a chapter", value: "Right-click the timeline")
            }
            Button("Restore Viewing Defaults") {
                delay = 3
                filmstrip = false
                height = 64
                remaining = false
            }
        }.formStyle(.grouped)
    }
}

// MARK: Shared Settings Pieces

private struct SettingsFooter: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SettingsStatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
        .fixedSize()
    }
}

// MARK: General

private struct GeneralSettingsTabView: View {
    @AppStorage(HomeBannerSize.preference) private var bannerSize = HomeBannerSize.compact
    @AppStorage(HomeStyle.preference) private var homeStyle = HomeStyle.overview
    @Bindable var container: AppContainer
    @State private var banner: CGImage?
    @State private var bannerError = false

    var body: some View {
        Form {
            Section {
                Picker("Home style", selection: $homeStyle) {
                    Text("Overview").tag(HomeStyle.overview)
                    Text("Launcher").tag(HomeStyle.launcher)
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Home Layout")
            } footer: {
                SettingsFooter(text: homeStyle == .launcher
                    ? "Always keeps Home in the empty-library launcher layout with Open, Open URL, and WebConnect. Your library stays available in the sidebar and search."
                    : "Shows your banner, recent media, and folders once your library has content. Choose Launcher to keep the empty-library look.")
            }

            Section {
                Picker("Banner size", selection: $bannerSize) {
                    Text("Compact").tag(HomeBannerSize.compact)
                    Text("Standard").tag(HomeBannerSize.standard)
                    Text("Off").tag(HomeBannerSize.off)
                }
                .pickerStyle(.segmented)

                HStack(spacing: 14) {
                    bannerPreview

                    Spacer(minLength: 0)

                    Button("Choose Image…", action: chooseBanner)
                    Button("Remove", role: .destructive) {
                        HomeWallpaperStore.remove()
                        banner = nil
                        bannerError = false
                    }
                    .disabled(banner == nil)
                }

                if bannerError {
                    Label("Could not load that image. Please choose another file.", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Home Banner")
            } footer: {
                SettingsFooter(text: homeStyle == .launcher
                    ? "Hidden while Home Layout is set to Launcher. Your image is kept until you remove it."
                    : (bannerSize == .off
                        ? "The banner is hidden. Your image is kept until you remove it."
                        : "Choose a custom image or use the latest media. Turn the banner off to show the shelves first."))
            }
        }
        .formStyle(.grouped)
        .task { banner = await HomeWallpaperStore.load() }
        .onReceive(NotificationCenter.default.publisher(for: HomeWallpaperStore.didChangeNotification)) { _ in
            Task { banner = await HomeWallpaperStore.load() }
        }
    }

    /// Preview the chosen artwork without loading personal recent items in Settings.
    private var bannerPreview: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        return Color.primary.opacity(0.06)
            .frame(width: 150, height: bannerSize == .compact ? 42 : 56)
            .overlay {
                if let banner {
                    Image(decorative: banner, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    Text("Latest media")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 10)
                }
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5) }
            .accessibilityElement()
            .accessibilityLabel(banner == nil ? "Latest media" : "Custom banner preview")
    }

    private func chooseBanner() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let saved = await HomeWallpaperStore.save(from: url)
            bannerError = saved == nil
            if let saved {
                banner = saved
                HomeWallpaperStore.notifyChanged()
            }
        }
    }
}

// MARK: Privacy & Vault

private struct VaultSettingsTabView: View {
    @AppStorage("aurora.lockWhenInactive") private var lockWhenInactive = false
    @AppStorage("aurora.disableResume") private var disableResume = false
    @Bindable var container: AppContainer
    @State private var isPasswordSheetPresented = false

    var body: some View {
        let vault = container.vaultAuth
        let isUnlocked = container.isAnyVaultSectionUnlocked

        return Form {
            Section {
                Toggle("Lock protected sections when AURORA becomes inactive", isOn: $lockWhenInactive)
                Toggle("Disable video resume history", isOn: $disableResume)
                Text("Protected sections lock on sleep. Hiding an item does not encrypt its original file in Finder.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Vault Password") {
                    HStack(spacing: 10) {
                        SettingsStatusPill(
                            text: vault.hasPassword ? "Set" : "Not Set",
                            color: vault.hasPassword ? .green : .secondary
                        )
                        Button(vault.hasPassword ? "Change Password…" : "Set Password…") {
                            isPasswordSheetPresented = true
                        }
                    }
                }

                LabeledContent("Current Status") {
                    HStack(spacing: 10) {
                        SettingsStatusPill(
                            text: isUnlocked ? "Unlocked" : "Locked",
                            color: isUnlocked ? .orange : .secondary
                        )
                        if isUnlocked {
                            Button("Lock All Now") {
                                container.lockAllVaultSections()
                            }
                        }
                    }
                }

                LabeledContent(vault.biometricDisplayName) {
                    HStack(spacing: 10) {
                        SettingsStatusPill(
                            text: vault.biometricsAvailable ? "Ready" : "Not Enrolled",
                            color: vault.biometricsAvailable ? .green : .secondary
                        )
                        Button("Open System Settings…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Touch-ID-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            } header: {
                Text("Hidden & Recently Deleted")
            } footer: {
                SettingsFooter(text: "One AURORA password protects both sections. It is stored in Keychain and is separate from your Mac login password. Touch ID is biometric-only, so it never falls back to the login password.")
            }
        }
        .formStyle(.grouped)
        .onAppear { vault.refreshState() }
        .sheet(isPresented: $isPasswordSheetPresented) {
            ChangeVaultPasswordSheetView(container: container)
        }
    }
}

// MARK: Shortcuts

private struct ShortcutSettingsTabView: View {
    @Bindable var container: AppContainer
    @State private var query = ""

    var body: some View {
        // `shortcutStore` is not observable; reading the revision refreshes this view.
        _ = container.shortcutRevision
        let conflictCount = container.shortcutStore.allConflicts().count
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let actions = AppShortcutAction.allCases.filter { action in
            trimmed.isEmpty
                || action.displayName.localizedCaseInsensitiveContains(trimmed)
                || container.shortcutStore.binding(for: action).displayString.localizedCaseInsensitiveContains(trimmed)
        }

        return Form {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Search shortcuts", text: $query, prompt: Text("Search shortcuts"))
                        .labelsHidden()
                        .textFieldStyle(.plain)
                    if conflictCount > 0 {
                        SettingsStatusPill(
                            text: conflictCount == 1 ? "1 conflict" : "\(conflictCount) conflicts",
                            color: .orange
                        )
                    }
                    Button("Reset All") {
                        container.shortcutStore.resetAll()
                        container.shortcutRevision += 1
                    }
                }
            }

            Section {
                if actions.isEmpty {
                    Text("No matching shortcuts")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
                ForEach(actions) { action in
                    let binding = container.shortcutStore.binding(for: action)
                    ShortcutRow(
                        container: container,
                        action: action,
                        binding: binding,
                        hasConflict: !container.shortcutStore.conflicts(for: binding, excluding: action).isEmpty
                    )
                }
            } header: {
                Text("Keyboard Shortcuts")
            } footer: {
                SettingsFooter(text: "Click a shortcut to change it. Shortcuts need ⌘ or ⌃. ⌘K, ⇧⌘L, ⌃⌘S and ⌃⌘F are reserved.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct ShortcutRow: View {
    let container: AppContainer
    let action: AppShortcutAction
    let binding: KeyboardShortcutBinding
    let hasConflict: Bool

    @State private var isEditing = false

    var body: some View {
        let isCustomized = binding != action.defaultBinding

        HStack(spacing: 8) {
            Text(action.displayName)
            Spacer(minLength: 8)
            if binding.swiftUIShortcut == nil {
                SettingsStatusPill(text: "Invalid", color: .red)
                    .help("Ignored: include ⌘ or ⌃, and avoid ⌘K, ⇧⌘L, ⌃⌘S and ⌃⌘F.")
            }
            if hasConflict {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help("This shortcut conflicts with another action.")
                    .accessibilityLabel("Conflicts with another action")
            }
            Button {
                isEditing = true
            } label: {
                ShortcutKeyCaps(binding: binding)
                    .frame(minWidth: 96, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Change shortcut")
            .accessibilityLabel("Change shortcut for \(action.displayName)")
            .accessibilityValue(binding.displayString)
            .popover(isPresented: $isEditing, arrowEdge: .bottom) {
                ShortcutEditorPopover(
                    container: container,
                    action: action,
                    binding: binding,
                    isPresented: $isEditing
                )
            }

            // The slot is always reserved so key caps stay in one column.
            Button("Reset") {
                container.shortcutStore.reset(action: action)
                container.shortcutRevision += 1
            }
            .controlSize(.small)
            .opacity(isCustomized ? 1 : 0)
            .disabled(!isCustomized)
            .accessibilityHidden(!isCustomized)
        }
    }
}

private struct ShortcutKeyCaps: View {
    let binding: KeyboardShortcutBinding

    private var caps: [String] {
        let label = binding.displayString
        let modifiers = label.prefix { "⌃⌥⇧⌘".contains($0) }
        let key = String(label.dropFirst(modifiers.count))
        return modifiers.map { String($0) } + (key.isEmpty ? [] : [key])
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(caps.enumerated()), id: \.offset) { _, cap in
                Text(cap)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .frame(minWidth: 12)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                    }
            }
        }
    }
}

/// Edits a draft, so nothing changes until Save.
private struct ShortcutEditorPopover: View {
    let container: AppContainer
    let action: AppShortcutAction
    let binding: KeyboardShortcutBinding
    @Binding var isPresented: Bool

    @State private var key = ""
    @State private var command = false
    @State private var shift = false
    @State private var option = false
    @State private var control = false
    @FocusState private var isKeyFocused: Bool

    private var draft: KeyboardShortcutBinding {
        KeyboardShortcutBinding(key: key.lowercased(), command: command, shift: shift, option: option, control: control)
    }

    var body: some View {
        let candidate = draft
        let isValid = !key.isEmpty && candidate.swiftUIShortcut != nil
        let conflicts = isValid && !container.shortcutStore.conflicts(for: candidate, excluding: action).isEmpty

        VStack(alignment: .leading, spacing: 12) {
            Text(action.displayName)
                .font(.headline)

            HStack(spacing: 6) {
                modifierToggle("⌃", name: "Control", isOn: $control)
                modifierToggle("⌥", name: "Option", isOn: $option)
                modifierToggle("⇧", name: "Shift", isOn: $shift)
                modifierToggle("⌘", name: "Command", isOn: $command)
                TextField("Key", text: $key)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.center)
                    .frame(width: 48)
                    .focused($isKeyFocused)
                    .onChange(of: key) { _, value in
                        // Keep only the most recently typed character.
                        if value.count > 1 { key = String(value.suffix(1)) }
                    }
            }

            Group {
                if !isValid {
                    Label("Add ⌘ or ⌃ and a key. ⌘K, ⇧⌘L, ⌃⌘S, ⌃⌘F are reserved.", systemImage: "nosign")
                        .foregroundStyle(.red)
                } else if conflicts {
                    Label("Already used by another action.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .help("You can still save; both actions will show a conflict warning.")
                } else {
                    Label("Available", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 11))
            .frame(height: 28, alignment: .leading)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    container.shortcutStore.setBinding(candidate, for: action)
                    container.shortcutRevision += 1
                    isPresented = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
            }
        }
        .padding(14)
        .frame(width: 290)
        .onAppear {
            key = binding.key
            command = binding.command
            shift = binding.shift
            option = binding.option
            control = binding.control
            isKeyFocused = true
        }
    }

    private func modifierToggle(_ symbol: String, name: String, isOn: Binding<Bool>) -> some View {
        Toggle(symbol, isOn: isOn)
            .toggleStyle(.button)
            .help(name)
            .accessibilityLabel(name)
    }
}

// MARK: Display & HDR

private struct DisplaySettingsTabView: View {
    let container: AppContainer

    var body: some View {
        let info = container.hdrCapability
        let current = Double(info.currentEDRHeadroom)
        let potential = Double(info.potentialEDRHeadroom)
        let reference = Double(info.referenceEDRHeadroom)
        let scale = max(current, potential, reference, 1)

        return Form {
            Section("Active Display") {
                LabeledContent("Name", value: info.displayName)
                LabeledContent("Backing Scale", value: String(format: "%.1f×", Double(info.backingScaleFactor)))
                LabeledContent("EDR Capable") {
                    SettingsStatusPill(
                        text: info.supportsEDR ? "EDR" : "SDR Only",
                        color: info.supportsEDR ? .green : .secondary
                    )
                }
            }

            Section {
                headroomRow("Current", value: current, scale: scale)
                headroomRow("Potential", value: potential, scale: scale)
                headroomRow("Reference", value: reference, scale: scale)
                HStack {
                    Spacer()
                    Button("Refresh") {
                        container.refreshHDRCapability()
                    }
                }
            } header: {
                Text("Headroom Readout")
            } footer: {
                SettingsFooter(text: "Read from NSScreen when this tab opens or you click Refresh. HDR video output through CAMetalLayer is still under research and is not enabled.")
            }
        }
        .formStyle(.grouped)
        .onAppear { container.refreshHDRCapability() }
    }

    private func headroomRow(_ title: String, value: Double, scale: Double) -> some View {
        LabeledContent(title) {
            HStack(spacing: 10) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))
                    .frame(width: 140, height: 4)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: 140 * min(max(value / scale, 0), 1))
                    }
                    .accessibilityHidden(true)
                Text(String(format: "%.2f×", value))
                    .monospacedDigit()
                    .frame(width: 56, alignment: .trailing)
            }
        }
    }
}

// MARK: - Command Palette (⌘K)

private struct CommandPaletteItem: Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let systemImage: String
    let shortcut: String?
    let section: String
    let isDisabled: Bool
    let action: () -> Void
}

struct CommandPaletteView: View {
    @Bindable var container: AppContainer
    @Environment(\.dismiss) private var dismiss

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @FocusState private var isSearchFocused: Bool

    private var allItems: [CommandPaletteItem] {
        var items: [CommandPaletteItem] = []

        // Actions
        items.append(CommandPaletteItem(
            id: "action.open",
            title: "Open Files or Folders…",
            subtitle: "Import local photos, videos, or folders",
            systemImage: "plus.rectangle.on.folder",
            shortcut: container.shortcutLabel(for: .openMedia),
            section: "Actions",
            isDisabled: false
        ) {
            container.openUnifiedFromPanel()
        })
        items.append(CommandPaletteItem(
            id: "action.open_url",
            title: "Open Direct Media URL…",
            subtitle: "Play HTTP/HTTPS/RTSP/RTMP via libmpv",
            systemImage: "link",
            shortcut: container.shortcutLabel(for: .openURL),
            section: "Actions",
            isDisabled: false
        ) {
            container.openURLFromPanel()
        })
        items.append(CommandPaletteItem(
            id: "action.webconnect",
            title: "WebConnect…",
            subtitle: "Private live-stream browser with ad blocking",
            systemImage: "globe",
            shortcut: "⇧⌘L",
            section: "Actions",
            isDisabled: false
        ) {
            container.openWebConnectFromPanel()
        })
        items.append(CommandPaletteItem(
            id: "action.inspector",
            title: container.isInspectorPresented ? "Hide Inspector" : "Show Inspector",
            subtitle: "Toggle metadata and tags sidebar",
            systemImage: "sidebar.right",
            shortcut: container.shortcutLabel(for: .toggleInspector),
            section: "Actions",
            isDisabled: false
        ) {
            container.isInspectorPresented.toggle()
        })
        items.append(CommandPaletteItem(
            id: "action.mini_player",
            title: container.isMiniPlayerPresented ? "Close Mini Player" : "Open Mini Player",
            subtitle: "Pop video out into a floating window",
            systemImage: container.isMiniPlayerPresented ? "pip.exit" : "pip.enter",
            shortcut: container.shortcutLabel(for: .toggleMiniPlayer),
            section: "Actions",
            isDisabled: container.videoEngine == nil
        ) {
            container.toggleMiniPlayer()
        })
        items.append(CommandPaletteItem(
            id: "action.slideshow",
            title: container.isSlideshowActive ? "Stop Slideshow" : "Start Slideshow",
            subtitle: "Cycle through visible photos",
            systemImage: container.isSlideshowActive ? "pause.circle" : "play.rectangle",
            shortcut: container.shortcutLabel(for: .toggleSlideshow),
            section: "Actions",
            isDisabled: container.photoMediaItems.isEmpty
        ) {
            container.toggleSlideshow()
        })
        items.append(CommandPaletteItem(
            id: "action.duplicates",
            title: "Find Exact Duplicates…",
            subtitle: "SHA-256 duplicate scanner",
            systemImage: "doc.on.doc",
            shortcut: container.shortcutLabel(for: .findDuplicates),
            section: "Tools",
            isDisabled: container.visibleMediaItems.count < 2
        ) {
            container.isDuplicateFinderPresented = true
        })
        items.append(CommandPaletteItem(
            id: "action.batch_rename",
            title: "Batch Rename…",
            subtitle: "Dry-run preview with tokens",
            systemImage: "pencil.line",
            shortcut: container.shortcutLabel(for: .batchRename),
            section: "Tools",
            isDisabled: container.targetItemsForBatchTools.isEmpty
        ) {
            container.isBatchRenamePresented = true
        })
        items.append(CommandPaletteItem(
            id: "action.batch_convert",
            title: "Batch Convert & Resize…",
            subtitle: "Export resized copies of selected or visible photos",
            systemImage: "photo.on.rectangle.angled",
            shortcut: container.shortcutLabel(for: .batchConvert),
            section: "Tools",
            isDisabled: !container.targetItemsForBatchTools.contains(where: { $0.kind == .photo })
        ) {
            container.isBatchConvertPresented = true
        })
        items.append(CommandPaletteItem(
            id: "action.contact_sheet",
            title: "Generate Contact Sheet…",
            subtitle: "Export PDF or PNG overview",
            systemImage: "square.grid.3x3",
            shortcut: container.shortcutLabel(for: .contactSheet),
            section: "Tools",
            isDisabled: !container.targetItemsForBatchTools.contains(where: { $0.kind == .photo })
        ) {
            container.isContactSheetPresented = true
        })
        if container.isAnyVaultSectionUnlocked {
            items.append(CommandPaletteItem(
                id: "action.lock_vault",
                title: "Lock Vault Sections",
                subtitle: "Lock Hidden and Recently Deleted",
                systemImage: "lock.fill",
                shortcut: nil,
                section: "Privacy",
                isDisabled: false
            ) {
                container.lockAllVaultSections()
            })
        }

        // Destinations
        for dest in SidebarDestination.allCases {
            if dest == .openedFiles && container.openedMediaItems.isEmpty { continue }
            let label = String(localized: dest.titleKey, bundle: .main)
            items.append(CommandPaletteItem(
                id: "dest.\(dest.rawValue)",
                title: "Go to \(label)",
                subtitle: dest.isProtectedVault ? "Vault-protected section" : nil,
                systemImage: dest.systemImage,
                shortcut: nil,
                section: "Go To",
                isDisabled: false
            ) {
                container.clearOrganizationFilters()
                container.selectedDestination = dest
                if container.activeMediaKind != nil {
                    container.returnToGrid()
                }
            })
        }

        // Indexed Folders
        for folder in container.indexedFolders {
            items.append(CommandPaletteItem(
                id: "folder.\(folder.id ?? 0).\(folder.canonicalPath)",
                title: folder.displayName,
                subtitle: folder.canonicalPath,
                systemImage: folder.isOnline ? "folder" : "folder.badge.questionmark",
                shortcut: nil,
                section: "Folders",
                isDisabled: false
            ) {
                container.openMedia(in: folder)
            })
        }

        return items
    }

    private var filteredItems: [CommandPaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return allItems }
        let needle = trimmed.lowercased()
        return allItems
            .compactMap { item -> (CommandPaletteItem, Int)? in
                let title = item.title.lowercased()
                let subtitle = (item.subtitle ?? "").lowercased()
                if title.hasPrefix(needle) { return (item, 0) }
                if title.contains(needle) { return (item, 1) }
                if subtitle.contains(needle) { return (item, 2) }
                if fuzzyMatches(needle: needle, haystack: title) { return (item, 3) }
                return nil
            }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    private func fuzzyMatches(needle: String, haystack: String) -> Bool {
        var idx = haystack.startIndex
        for ch in needle {
            guard let found = haystack[idx...].firstIndex(of: ch) else { return false }
            idx = haystack.index(after: found)
        }
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("Search commands, destinations, folders…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($isSearchFocused)
                    .onSubmit {
                        runSelected()
                    }
                    .onKeyPress(.downArrow) {
                        moveSelection(by: 1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        moveSelection(by: -1)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        dismiss()
                        return .handled
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)

            Divider()

            let results = filteredItems
            if results.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("No matching commands")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                                if index == 0 || results[index - 1].section != item.section {
                                    Text(item.section.uppercased())
                                        .font(.system(size: 10, weight: .semibold))
                                        .tracking(0.6)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 12)
                                        .padding(.top, index == 0 ? 4 : 10)
                                        .padding(.bottom, 2)
                                }
                                let isSelected = index == selectedIndex
                                Button {
                                    execute(item)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: item.systemImage)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                            .frame(width: 20)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(item.title)
                                                .font(.system(size: 13, weight: .medium))
                                                .foregroundStyle(item.isDisabled ? .secondary : .primary)
                                                .lineLimit(1)
                                            if let subtitle = item.subtitle {
                                                Text(subtitle)
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                            }
                                        }
                                        Spacer()
                                        if let shortcut = item.shortcut {
                                            Text(shortcut)
                                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(item.isDisabled)
                                .id(index)
                            }
                        }
                        .padding(8)
                    }
                    .frame(minHeight: 220, maxHeight: 360)
                    .onChange(of: selectedIndex) { _, newValue in
                        proxy.scrollTo(newValue, anchor: .center)
                    }
                }
            }

            Divider()

            HStack(spacing: 12) {
                Text("↑↓ Navigate")
                Text("↩ Run")
                Text("Esc Close")
                Spacer()
                Text("⌘K")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(width: 520)
        .onAppear {
            selectedIndex = 0
            isSearchFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
    }

    private func moveSelection(by delta: Int) {
        let count = filteredItems.count
        guard count > 0 else { return }
        selectedIndex = (selectedIndex + delta + count) % count
    }

    private func runSelected() {
        let results = filteredItems
        guard selectedIndex >= 0, selectedIndex < results.count else { return }
        execute(results[selectedIndex])
    }

    private func execute(_ item: CommandPaletteItem) {
        guard !item.isDisabled else { return }
        dismiss()
        Task { @MainActor in
            item.action()
        }
    }
}


private struct LibraryMaintenance: View {
    let container: AppContainer
    @AppStorage("aurora.powerMode") private var mode = "Automatic"
    @AppStorage("aurora.bookmarks.v1") private var bookmarks = Data()
    @State private var running = false
    @State private var status = ""
    @State private var confirm = false

    var body: some View {
        Form {
            Section("Library") {
                LabeledContent("Visible media", value: String(container.allMediaItems.count))
                LabeledContent("Indexed folders", value: String(container.indexedFolders.count))
                LabeledContent("SQLite", value: container.sqliteVersion)
                LabeledContent("Catalog backups", value: String(container.availableBackupURLs.count))
                Picker("Viewer preloading", selection: $mode) {
                    ForEach(["Automatic", "Efficiency", "Performance"], id: \.self) { Text($0).tag($0) }
                }
                Text("Efficiency skips neighbor preloading. Automatic respects Low Power Mode. All modes reduce work under thermal pressure.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DiscoverySettings(container: container)
            Section("Maintenance") {
                HStack {
                    Button("Verify Catalog") { run(backup: false) }
                    Button("Create Backup") { run(backup: true) }
                    if running { ProgressView().controlSize(.small) }
                }.disabled(running || container.isUsingInMemoryDatabase || container.database == nil)
                if !status.isEmpty { Text(status).textSelection(.enabled) }
                Text("Local backups include catalog metadata, not media files. Older backups may be pruned during migration.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Reconcile Interrupted Renames") {
                    do { status = try container.reconcileRenames() }
                    catch { status = error.localizedDescription }
                }.disabled(running || container.database == nil)
                Button("Clear Resume Positions and Bookmarks…", role: .destructive) { confirm = true }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Delete saved video positions and bookmarks?", isPresented: $confirm) {
            Button("Clear", role: .destructive) {
                VideoResumeStore.shared.clearHistory()
                bookmarks = Data()
            }
        }
    }

    private func run(backup: Bool) {
        guard let db = container.database, !running else { return }
        running = true
        status = ""
        Task {
            defer { running = false }
            do {
                if backup {
                    try await container.createVerifiedBackup()
                    status = "Local backup created and verified."
                } else {
                    let valid = try await Task.detached(priority: .utility) {
                        try db.integrityCheck() == "ok" && db.foreignKeyViolationCount() == 0
                    }.value
                    status = valid ? "Catalog integrity and references passed." : "Catalog verification failed. Preserve existing backups."
                }
            } catch { status = error.localizedDescription }
        }
    }
}
