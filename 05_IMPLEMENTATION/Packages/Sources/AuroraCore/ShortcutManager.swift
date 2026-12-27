import Foundation

/// Actions whose keyboard shortcuts can be customized in AURORA Settings.
public enum AppShortcutAction: String, CaseIterable, Identifiable, Sendable, Codable {
    case openMedia
    case openURL
    case toggleInspector
    case toggleMiniPlayer
    case toggleSlideshow
    case toggleAdjustments
    case rotateLeft
    case rotateRight
    case findDuplicates
    case batchRename
    case batchConvert
    case contactSheet
    case find
    case goHome
    case goAllMedia
    case goPhotos
    case goVideos
    case goFavorites
    case copySelectedMedia
    case moveToRecentlyDeleted

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openMedia: return "Open Media / Folder"
        case .openURL: return "Open Stream URL"
        case .toggleInspector: return "Toggle Inspector"
        case .toggleMiniPlayer: return "Toggle Mini-Player"
        case .toggleSlideshow: return "Toggle Slideshow"
        case .toggleAdjustments: return "Toggle Adjustments"
        case .rotateLeft: return "Rotate Left"
        case .rotateRight: return "Rotate Right"
        case .findDuplicates: return "Find Duplicates"
        case .batchRename: return "Batch Rename"
        case .batchConvert: return "Batch Convert"
        case .contactSheet: return "Generate Contact Sheet"
        case .find: return "Find / Focus Search Bar"
        case .goHome: return "Go to Home"
        case .goAllMedia: return "Go to All Media"
        case .goPhotos: return "Go to Photos"
        case .goVideos: return "Go to Videos"
        case .goFavorites: return "Go to Favorites"
        case .copySelectedMedia: return "Copy Selected Media"
        case .moveToRecentlyDeleted: return "Move to Recently Deleted"
        }
    }

    public var defaultBinding: KeyboardShortcutBinding {
        switch self {
        case .openMedia: return KeyboardShortcutBinding(key: "o", command: true)
        case .openURL: return KeyboardShortcutBinding(key: "o", command: true, shift: true)
        case .toggleInspector: return KeyboardShortcutBinding(key: "i", command: true, option: true)
        case .toggleMiniPlayer: return KeyboardShortcutBinding(key: "m", command: true, option: true)
        case .toggleSlideshow: return KeyboardShortcutBinding(key: "s", command: true, shift: true)
        case .toggleAdjustments: return KeyboardShortcutBinding(key: "a", command: true, option: true)
        case .rotateLeft: return KeyboardShortcutBinding(key: "[", command: true)
        case .rotateRight: return KeyboardShortcutBinding(key: "]", command: true)
        case .findDuplicates: return KeyboardShortcutBinding(key: "d", command: true, option: true)
        case .batchRename: return KeyboardShortcutBinding(key: "r", command: true, option: true)
        case .batchConvert: return KeyboardShortcutBinding(key: "e", command: true, option: true)
        case .contactSheet: return KeyboardShortcutBinding(key: "p", command: true, shift: true)
        case .find: return KeyboardShortcutBinding(key: "f", command: true)
        case .goHome: return KeyboardShortcutBinding(key: "1", command: true)
        case .goAllMedia: return KeyboardShortcutBinding(key: "2", command: true)
        case .goPhotos: return KeyboardShortcutBinding(key: "3", command: true)
        case .goVideos: return KeyboardShortcutBinding(key: "4", command: true)
        case .goFavorites: return KeyboardShortcutBinding(key: "5", command: true)
        case .copySelectedMedia: return KeyboardShortcutBinding(key: "c", command: true)
        case .moveToRecentlyDeleted: return KeyboardShortcutBinding(key: "d", command: true)
        }
    }
}

/// Serializable keyboard shortcut representation with conflict comparison helpers.
public struct KeyboardShortcutBinding: Sendable, Equatable, Hashable, Codable {
    public var key: String
    public var command: Bool
    public var shift: Bool
    public var option: Bool
    public var control: Bool

    public init(
        key: String,
        command: Bool = false,
        shift: Bool = false,
        option: Bool = false,
        control: Bool = false
    ) {
        self.key = key.lowercased()
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    public var displayString: String {
        var result = ""
        if control { result += "⌃" }
        if option { result += "⌥" }
        if shift { result += "⇧" }
        if command { result += "⌘" }
        result += key.uppercased()
        return result
    }

    public var normalizedKey: String {
        key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Persistence and conflict-checking store for customizable keyboard shortcuts.
public final class ShortcutStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let storageKey: String
    private var overrides: [AppShortcutAction: KeyboardShortcutBinding] = [:]

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = "aurora.customShortcuts.v1"
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        load()
    }

    public func binding(for action: AppShortcutAction) -> KeyboardShortcutBinding {
        overrides[action] ?? action.defaultBinding
    }

    public func setBinding(_ binding: KeyboardShortcutBinding, for action: AppShortcutAction) {
        let cleaned = KeyboardShortcutBinding(
            key: binding.normalizedKey,
            command: binding.command,
            shift: binding.shift,
            option: binding.option,
            control: binding.control
        )
        guard !cleaned.normalizedKey.isEmpty else { return }
        if cleaned == action.defaultBinding {
            overrides.removeValue(forKey: action)
        } else {
            overrides[action] = cleaned
        }
        save()
    }

    public func reset(action: AppShortcutAction) {
        overrides.removeValue(forKey: action)
        save()
    }

    public func resetAll() {
        overrides.removeAll()
        defaults.removeObject(forKey: storageKey)
    }

    /// Returns any other actions currently bound to the same key combination.
    public func conflicts(for binding: KeyboardShortcutBinding, excluding action: AppShortcutAction) -> [AppShortcutAction] {
        AppShortcutAction.allCases.filter { other in
            other != action && self.binding(for: other) == binding
        }
    }

    /// Returns all currently conflicting action pairs.
    public func allConflicts() -> [KeyboardShortcutBinding: [AppShortcutAction]] {
        var map: [KeyboardShortcutBinding: [AppShortcutAction]] = [:]
        for action in AppShortcutAction.allCases {
            map[binding(for: action), default: []].append(action)
        }
        return map.filter { $0.value.count > 1 }
    }

    private func load() {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: KeyboardShortcutBinding].self, from: data)
        else { return }

        var restored: [AppShortcutAction: KeyboardShortcutBinding] = [:]
        for (rawKey, binding) in decoded {
            if let action = AppShortcutAction(rawValue: rawKey) {
                restored[action] = binding
            }
        }
        overrides = restored
    }

    private func save() {
        var raw: [String: KeyboardShortcutBinding] = [:]
        for (action, binding) in overrides {
            raw[action.rawValue] = binding
        }
        if let data = try? JSONEncoder().encode(raw) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
