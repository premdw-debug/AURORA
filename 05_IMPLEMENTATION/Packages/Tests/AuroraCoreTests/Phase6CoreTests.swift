import AuroraCore
import Foundation
import Testing

@Test("Phase 6: EditRecipe backward-compatible JSON decode without RAW keys")
func phase6EditRecipeBackwardCompatibleDecode() throws {
    let legacyJSON = """
    {"exposure":0.5,"contrast":1.2,"saturation":0.9,"temperature":0.1,"vignette":0.3,"cropX":0.0,"cropY":0.0,"cropWidth":1.0,"cropHeight":1.0}
    """
    let decoded = EditRecipe.decoded(from: legacyJSON)
    #expect(decoded != nil)
    #expect(decoded?.exposure == 0.5)
    #expect(decoded?.rawExposureEV == 0.0)
    #expect(decoded?.rawBoostAmount == 1.0)
    #expect(decoded?.rawNoiseReduction == 0.0)
    #expect(decoded?.rawSharpness == 0.0)
    #expect(decoded?.hasRAWAdjustments == false)

    var withRAW = EditRecipe.identity
    withRAW.rawExposureEV = 0.75
    withRAW.rawNoiseReduction = 0.4
    #expect(withRAW.hasRAWAdjustments == true)
    #expect(withRAW.isIdentity == false)

    let encoded = try withRAW.encodedJSON()
    let roundTrip = EditRecipe.decoded(from: encoded)
    #expect(roundTrip == withRAW)
}

@Test("Phase 6: BatchRenameEngine expands tokens, case transforms, and finds collisions")
func phase6BatchRenameEngine() {
    let dir = URL(fileURLWithPath: "/tmp/aurora-batch-rename-nonexistent")
    let urls = [
        dir.appendingPathComponent("alpha.jpg"),
        dir.appendingPathComponent("beta.jpg"),
    ]

    let opts = BatchRenameOptions(
        pattern: "Trip_{name}_{index}",
        prefix: "",
        suffix: "",
        findText: "",
        replaceText: "",
        startIndex: 5,
        indexPadding: 3,
        caseTransform: .uppercase
    )
    let previews = BatchRenameEngine.preview(urls: urls, options: opts)
    #expect(previews.count == 2)
    #expect(previews[0].proposedFileName == "Trip_ALPHA_005.jpg")
    #expect(previews[1].proposedFileName == "Trip_BETA_006.jpg")
    #expect(previews.allSatisfy { $0.isReadyToApply })

    // Collision detection
    let colliding = BatchRenameEngine.preview(
        urls: urls,
        options: BatchRenameOptions(pattern: "same_name")
    )
    #expect(colliding.allSatisfy { $0.hasCollision })
    #expect(colliding.allSatisfy { !$0.isReadyToApply })

    // Invalid character validation
    let invalid = BatchRenameEngine.preview(
        urls: [urls[0]],
        options: BatchRenameOptions(pattern: "bad/name")
    )
    #expect(invalid[0].validationError != nil)
    #expect(!invalid[0].isReadyToApply)
}

@Test("Phase 6: ShortcutStore persists overrides, detects conflicts, and resets")
func phase6ShortcutStore() {
    let suiteName = "aurora.test.shortcuts.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = ShortcutStore(defaults: defaults, storageKey: "testKey")
    let defaultSlideshow = store.binding(for: .toggleSlideshow)
    #expect(defaultSlideshow == AppShortcutAction.toggleSlideshow.defaultBinding)

    // Assign a conflicting binding matching openMedia (Cmd+O)
    let cmdO = KeyboardShortcutBinding(key: "o", command: true)
    store.setBinding(cmdO, for: .toggleSlideshow)
    let conflicts = store.conflicts(for: cmdO, excluding: .toggleSlideshow)
    #expect(conflicts.contains(.openMedia))
    #expect(!store.allConflicts().isEmpty)

    // Persistence across instances
    let reloaded = ShortcutStore(defaults: defaults, storageKey: "testKey")
    #expect(reloaded.binding(for: .toggleSlideshow) == cmdO)

    // Reset all restores defaults and clears conflicts
    reloaded.resetAll()
    #expect(reloaded.binding(for: .toggleSlideshow) == AppShortcutAction.toggleSlideshow.defaultBinding)
    #expect(reloaded.binding(for: .copySelectedMedia) == KeyboardShortcutBinding(key: "c", command: true))
    #expect(reloaded.binding(for: .moveToRecentlyDeleted) == KeyboardShortcutBinding(key: "d", command: true))
    #expect(reloaded.allConflicts().isEmpty)
}
