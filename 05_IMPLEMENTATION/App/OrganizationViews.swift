//
//  OrganizationViews.swift
//  AURORA
//
//  Phase 5 — Organization sheets (Collections, Safe Rename), Non-Destructive Core Image
//  Adjustment Panel, and 2-Up Photo Comparison View.
//

import AuroraCore
import AuroraDesignSystem
import MediaImageEngine
import SwiftUI

// MARK: - Create / Rename Collection Sheet

struct CollectionNameSheetView: View {
    let title: String
    let confirmLabel: String
    @State var name: String
    let onConfirm: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFocused: Bool

    private var trimmed: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))

            TextField("Collection name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit {
                    guard !trimmed.isEmpty else { return }
                    onConfirm(trimmed)
                    dismiss()
                }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(confirmLabel) {
                    onConfirm(trimmed)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear {
            isFocused = true
        }
    }
}

// MARK: - Safe Rename Media Sheet (Explicit Confirmation)

struct RenameMediaSheetView: View {
    let item: MediaLibraryItem
    @State private var baseName: String
    let onConfirm: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFocused: Bool

    init(item: MediaLibraryItem, onConfirm: @escaping (String) -> Void) {
        self.item = item
        self._baseName = State(initialValue: item.url.deletingPathExtension().lastPathComponent)
        self.onConfirm = onConfirm
    }

    private var trimmed: String {
        baseName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var ext: String {
        item.url.pathExtension
    }

    private var isValid: Bool {
        !trimmed.isEmpty && !trimmed.contains("/") && !trimmed.contains(":")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Rename File")
                    .font(.system(size: 16, weight: .semibold))
                Text("This renames the file on disk and updates AURORA's catalog and search index.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                TextField("New file name", text: $baseName)
                    .textFieldStyle(.roundedBorder)
                    .focused($isFocused)
                    .onSubmit {
                        guard isValid else { return }
                        onConfirm(trimmed)
                        dismiss()
                    }
                if !ext.isEmpty {
                    Text(".\(ext)")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Rename") {
                    onConfirm(trimmed)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            isFocused = true
        }
    }
}

// MARK: - Non-Destructive Core Image Adjustment Panel

struct PhotoAdjustmentsPanelView: View {
    @State private var showingVersions = false
    @Bindable var container: AppContainer

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Adjustments", systemImage: "slider.horizontal.3")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if !container.currentEditRecipe.isIdentity {
                    Button("Reset") {
                        container.resetCurrentEditRecipe()
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }
            }

            HStack {
                Button("Undo") { container.restoreEdit(redo: false) }.disabled(container.undoRecipes.isEmpty)
                Button("Redo") { container.restoreEdit(redo: true) }.disabled(container.redoRecipes.isEmpty)
                Menu("Recipe") {
                    Button("Named Versions…") { showingVersions = true }
                        .disabled(container.activePhotoURL.flatMap { container.visibleItem(for: $0)?.mediaID } == nil
                                  || container.selectedDestination.isProtectedVault)
                    Divider()
                    Button("Copy adjustments") { container.copyRecipe() }
                    Button("Paste adjustments") {
                        if let copied = container.copiedRecipe { container.updateEditRecipe { $0 = copied } }
                    }.disabled(container.copiedRecipe == nil)
                }
            }.controlSize(.small)
            .popover(isPresented: $showingVersions) {
                if let url = container.activePhotoURL, let item = container.visibleItem(for: url),
                   let id = item.mediaID, !container.selectedDestination.isProtectedVault {
                    VersionBrowser(container: container, mediaID: id).id(id)
                }
            }

            Divider()

            VStack(spacing: 12) {
                AdjustmentSliderRow(
                    title: "Exposure",
                    value: Binding(
                        get: { container.currentEditRecipe.exposure },
                        set: { newValue in container.updateEditRecipe { $0.exposure = newValue } }
                    ),
                    range: -2.0...2.0,
                    format: "%+.2f EV"
                )
                AdjustmentSliderRow(
                    title: "Contrast",
                    value: Binding(
                        get: { container.currentEditRecipe.contrast },
                        set: { newValue in container.updateEditRecipe { $0.contrast = newValue } }
                    ),
                    range: 0.5...1.5,
                    format: "%.2f"
                )
                AdjustmentSliderRow(
                    title: "Saturation",
                    value: Binding(
                        get: { container.currentEditRecipe.saturation },
                        set: { newValue in container.updateEditRecipe { $0.saturation = newValue } }
                    ),
                    range: 0.0...2.0,
                    format: "%.2f"
                )
                AdjustmentSliderRow(
                    title: "Warmth",
                    value: Binding(
                        get: { container.currentEditRecipe.temperature },
                        set: { newValue in container.updateEditRecipe { $0.temperature = newValue } }
                    ),
                    range: -1.0...1.0,
                    format: "%+.2f"
                )
                AdjustmentSliderRow(
                    title: "Vignette",
                    value: Binding(
                        get: { container.currentEditRecipe.vignette },
                        set: { newValue in container.updateEditRecipe { $0.vignette = newValue } }
                    ),
                    range: 0.0...1.5,
                    format: "%.2f"
                )
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Crop Aspect")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    CropPresetButton(label: "Full") { container.applyCropAspectPreset(nil) }
                    CropPresetButton(label: "1:1") { container.applyCropAspectPreset(1.0) }
                    CropPresetButton(label: "4:3") { container.applyCropAspectPreset(4.0 / 3.0) }
                    CropPresetButton(label: "16:9") { container.applyCropAspectPreset(16.0 / 9.0) }
                }
            }

            if container.currentPhotoIsRAW {
                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    Label("Camera RAW Tuning", systemImage: "camera.aperture")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)

                    AdjustmentSliderRow(
                        title: "RAW Exposure",
                        value: Binding(
                            get: { container.currentEditRecipe.rawExposureEV },
                            set: { newValue in container.updateEditRecipe { $0.rawExposureEV = newValue } }
                        ),
                        range: -3.0...3.0,
                        format: "%+.2f EV"
                    )
                    AdjustmentSliderRow(
                        title: "Boost",
                        value: Binding(
                            get: { container.currentEditRecipe.rawBoostAmount },
                            set: { newValue in container.updateEditRecipe { $0.rawBoostAmount = newValue } }
                        ),
                        range: 0.0...1.0,
                        format: "%.2f"
                    )
                    AdjustmentSliderRow(
                        title: "Noise Reduction",
                        value: Binding(
                            get: { container.currentEditRecipe.rawNoiseReduction },
                            set: { newValue in container.updateEditRecipe { $0.rawNoiseReduction = newValue } }
                        ),
                        range: 0.0...1.0,
                        format: "%.2f"
                    )
                    AdjustmentSliderRow(
                        title: "Sharpness",
                        value: Binding(
                            get: { container.currentEditRecipe.rawSharpness },
                            set: { newValue in container.updateEditRecipe { $0.rawSharpness = newValue } }
                        ),
                        range: 0.0...1.0,
                        format: "%.2f"
                    )
                }
            }

            Spacer()

            Button {
                container.saveCurrentEditRecipe()
            } label: {
                Text("Save Recipe")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(16)
        .frame(width: 260)
        .background(.ultraThinMaterial)
    }
}

private struct AdjustmentSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                Spacer()
                Text(String(format: format, value))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range)
                .controlSize(.small)
        }
    }
}

private struct CropPresetButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(label, action: action)
            .buttonStyle(.bordered)
            .controlSize(.small)
    }
}


private struct VersionBrowser: View {
    let container: AppContainer
    let mediaID: Int64
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var versions: [RecipeVersion] = []
    @State private var failure: String?
    @State private var pendingDelete: RecipeVersion?

    private func refresh() {
        do {
            versions = try container.database?.versions(mediaID: mediaID) ?? []
            failure = nil
        } catch { failure = "Could not read saved versions." }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Named Versions").font(.headline)
            Text("Store a snapshot of these adjustments. Loading a version previews it until you save the recipe.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Version name", text: $name)
                Button("Save Version") {
                    guard let db = container.database else { return }
                    do {
                        try db.saveVersion(container.currentEditRecipe, named: name, mediaID: mediaID)
                        name = ""
                        refresh()
                    } catch { failure = "Could not save. Use a unique name of 1–80 characters." }
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 80)
            }
            if let failure { Text(failure).foregroundStyle(.red).font(.caption) }
            if versions.isEmpty {
                Text("No saved versions yet.").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(versions) { version in
                            HStack {
                                Text(verbatim: version.name).lineLimit(1).help(version.name)
                                Spacer()
                                Button("Load") {
                                    container.updateEditRecipe { $0 = version.recipe }
                                    dismiss()
                                }
                                Button { pendingDelete = version } label: { Image(systemName: "trash") }
                                    .accessibilityLabel("Delete version")
                            }
                        }
                    }
                }.frame(height: 170)
            }
        }
        .frame(width: 330).padding(16).onAppear { refresh() }
        .confirmationDialog("Delete this version?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { version in
            Button("Delete Version", role: .destructive) {
                do {
                    try container.database?.deleteVersion(id: version.id, mediaID: mediaID)
                    refresh()
                } catch { failure = "Could not delete this version." }
            }
        }
    }
}
