import AppKit
import AuroraCore
import CryptoKit
import Foundation

/// Canonical volume-scoped file identifier foundation for AURORA.
public struct VolumeRelativePath: Sendable, Hashable {
    public let volumeUUID: String
    public let relativePath: String

    public init(volumeUUID: String, relativePath: String) {
        self.volumeUUID = volumeUUID
        self.relativePath = FilePathNormalizer.normalizeRelativePath(relativePath)
    }
}

/// Pure path-normalization utilities matching AURORA's canonical identity rules.
public enum FilePathNormalizer: Sendable {
    /// Normalizes a POSIX relative path:
    /// - Converts to Unicode NFC
    /// - Trims leading and trailing slashes
    /// - Collapses consecutive slashes into a single `/`
    public static func normalizeRelativePath(_ rawPath: String) -> String {
        let components = rawPath
            .precomposedStringWithCanonicalMapping
            .split(separator: "/", omittingEmptySubsequences: true)
        return components.joined(separator: "/")
    }

    /// Computes a normalized path relative to a volume root URL.
    public static func relativePath(of url: URL, volumeRoot: URL) -> String {
        let targetComponents = url.standardizedFileURL.pathComponents
        let rootComponents = volumeRoot.standardizedFileURL.pathComponents

        let trimmed: [String]
        if targetComponents.starts(with: rootComponents) {
            trimmed = Array(targetComponents.dropFirst(rootComponents.count))
        } else {
            trimmed = targetComponents
        }
        return normalizeRelativePath(trimmed.joined(separator: "/"))
    }
}

/// Resolved volume identity for a local URL.
public struct ResolvedVolumeIdentity: Sendable, Equatable {
    public let volumeUUID: String
    public let isSyntheticVolumeID: Bool
    public let relativePath: String
    public let canonicalPath: String

    public init(
        volumeUUID: String,
        isSyntheticVolumeID: Bool,
        relativePath: String,
        canonicalPath: String
    ) {
        self.volumeUUID = volumeUUID
        self.isSyntheticVolumeID = isSyntheticVolumeID
        self.relativePath = relativePath
        self.canonicalPath = canonicalPath
    }
}

/// Resolves volume UUIDs and normalized relative paths for internal and external volumes.
public enum VolumePathResolver: Sendable {
    public static func resolve(url: URL) -> ResolvedVolumeIdentity {
        let standardized = url.standardizedFileURL
        let keys: Set<URLResourceKey> = [.volumeUUIDStringKey, .volumeURLKey]
        let values = try? standardized.resourceValues(forKeys: keys)

        let rawUUID = values?.volumeUUIDString
        let volumeRoot = values?.volume ?? URL(fileURLWithPath: "/")

        let volumeUUID: String
        let isSynthetic: Bool
        if let rawUUID, !rawUUID.isEmpty {
            volumeUUID = rawUUID
            isSynthetic = false
        } else {
            let rootPath = volumeRoot.path.precomposedStringWithCanonicalMapping
            let digest = SHA256.hash(data: Data(rootPath.utf8))
            volumeUUID = "synthetic-" + digest.map { String(format: "%02x", $0) }.joined().prefix(24)
            isSynthetic = true
        }

        let relative = FilePathNormalizer.relativePath(of: standardized, volumeRoot: volumeRoot)
        return ResolvedVolumeIdentity(
            volumeUUID: volumeUUID,
            isSyntheticVolumeID: isSynthetic,
            relativePath: relative,
            canonicalPath: standardized.path.precomposedStringWithCanonicalMapping
        )
    }
}

/// Opaque macOS `fileResourceIdentifier` archiver/comparator.
/// Stores a SHA-256 hex digest strictly as a candidate lookup optimization;
/// identity equality MUST always be verified via deserialized `isEqual(_:)`.
public enum FileResourceIDCodec: Sendable {
    public struct EncodedIdentifier: Sendable, Equatable {
        public let blob: Data
        public let sha256Hex: String

        public init(blob: Data, sha256Hex: String) {
            self.blob = blob
            self.sha256Hex = sha256Hex
        }
    }

    /// Reads and securely archives `URLResourceValues.fileResourceIdentifier` for `url`.
    public static func encode(for url: URL) throws -> EncodedIdentifier? {
        let values = try url.resourceValues(forKeys: [.fileResourceIdentifierKey])
        guard let identifier = values.fileResourceIdentifier else {
            return nil
        }
        return try archive(identifier)
    }

    /// Archives an opaque `NSCopying & NSSecureCoding & NSObjectProtocol` identifier deterministically.
    public static func archive(_ identifier: any NSCopying & NSSecureCoding & NSObjectProtocol) throws -> EncodedIdentifier {
        let data = try NSKeyedArchiver.archivedData(
            withRootObject: identifier,
            requiringSecureCoding: true
        )
        let hash = sha256Hex(of: data)
        return EncodedIdentifier(blob: data, sha256Hex: hash)
    }

    /// Computes lowercase hex SHA-256 digest of archived bytes.
    public static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Securely unarchives an identifier blob back into an `NSObject` for `isEqual(_:)` comparison.
    public static func unarchive(from blob: Data) throws -> NSObject {
        let unarchiver = try NSKeyedUnarchiver(forReadingFrom: blob)
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }

        guard let object = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? NSObject else {
            throw NSError(
                domain: "local.aurora.fileAccess",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to decode opaque fileResourceIdentifier."]
            )
        }
        return object
    }

    /// Verifies identity equality between two archived identifier blobs by deserializing both.
    public static func areEqual(lhsBlob: Data, rhsBlob: Data) -> Bool {
        guard
            let lhs = try? unarchive(from: lhsBlob),
            let rhs = try? unarchive(from: rhsBlob)
        else {
            return false
        }
        return lhs.isEqual(rhs)
    }
}

/// Errors produced by security-scoped bookmark operations.
public enum FileAccessError: Error, Sendable, Equatable, LocalizedError {
    case bookmarkCreationFailed(reason: String)
    case bookmarkResolutionFailed(reason: String)
    case securityScopeDenied(path: String)

    public var errorDescription: String? {
        switch self {
        case let .bookmarkCreationFailed(reason):
            return reason
        case let .bookmarkResolutionFailed(reason):
            return reason
        case let .securityScopeDenied(path):
            return "Security-scoped access denied for \(path)"
        }
    }
}

/// Result of resolving a persisted security-scoped bookmark.
public struct ResolvedBookmark: Sendable, Equatable {
    public let url: URL
    public let isStale: Bool
    public let refreshedBookmarkData: Data?

    public init(url: URL, isStale: Bool, refreshedBookmarkData: Data?) {
        self.url = url
        self.isStale = isStale
        self.refreshedBookmarkData = refreshedBookmarkData
    }
}

/// Creates, resolves, and refreshes macOS security-scoped bookmarks.
public enum BookmarkManager: Sendable {
    public static func createBookmark(for url: URL, readOnly: Bool = true) throws -> Data {
        var options: URL.BookmarkCreationOptions = [.withSecurityScope]
        if readOnly {
            options.insert(.securityScopeAllowOnlyReadAccess)
        }
        do {
            return try url.bookmarkData(
                options: options,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            throw FileAccessError.bookmarkCreationFailed(reason: error.localizedDescription)
        }
    }

    public static func resolveBookmark(
        _ data: Data,
        refreshIfStale: Bool = true,
        readOnly: Bool = true
    ) throws -> ResolvedBookmark {
        var isStale = false
        let url: URL
        do {
            url = try URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        } catch {
            throw FileAccessError.bookmarkResolutionFailed(reason: error.localizedDescription)
        }

        var refreshed: Data?
        if isStale && refreshIfStale {
            let didStart = url.startAccessingSecurityScopedResource()
            defer {
                if didStart {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            refreshed = try? createBookmark(for: url, readOnly: readOnly)
        }

        return ResolvedBookmark(url: url, isStale: isStale, refreshedBookmarkData: refreshed)
    }
}

/// Actor that guarantees balanced `startAccessingSecurityScopedResource` / `stopAccessingSecurityScopedResource` calls.
public actor SecurityScopeLease {
    public typealias ScopeStarter = @Sendable (URL) -> Bool
    public typealias ScopeStopper = @Sendable (URL) -> Void

    private struct Entry {
        var count: Int
        var didGrant: Bool
    }

    private var entries: [URL: Entry] = [:]
    private let starter: ScopeStarter
    private let stopper: ScopeStopper

    public init(
        starter: @escaping ScopeStarter = { $0.startAccessingSecurityScopedResource() },
        stopper: @escaping ScopeStopper = { $0.stopAccessingSecurityScopedResource() }
    ) {
        self.starter = starter
        self.stopper = stopper
    }

    /// Acquires a balanced lease on `url`. Returns `true` if access is active.
    public func acquire(_ url: URL) -> Bool {
        let key = url.standardizedFileURL
        if var existing = entries[key] {
            existing.count += 1
            entries[key] = existing
            return existing.didGrant
        }
        let granted = starter(key)
        entries[key] = Entry(count: 1, didGrant: granted)
        return granted
    }

    /// Releases one lease count on `url`, stopping system access only when count hits zero.
    public func release(_ url: URL) {
        let key = url.standardizedFileURL
        guard var existing = entries[key] else { return }
        existing.count -= 1
        if existing.count <= 0 {
            entries.removeValue(forKey: key)
            if existing.didGrant {
                stopper(key)
            }
        } else {
            entries[key] = existing
        }
    }

    /// Current active lease reference count for `url` (useful for diagnostics and tests).
    public func activeCount(for url: URL) -> Int {
        entries[url.standardizedFileURL]?.count ?? 0
    }

    /// Runs an async operation while holding a balanced lease on `url`.
    public func withAccess<T: Sendable>(to url: URL, _ body: @Sendable (URL) async throws -> T) async throws -> T {
        let granted = acquire(url)
        defer { release(url) }
        guard granted else {
            throw FileAccessError.securityScopeDenied(path: url.path)
        }
        return try await body(url)
    }
}

/// Main-actor wrapper around `NSOpenPanel` for selecting user-authorized folders.
@MainActor
public enum FolderPicker {
    public static func chooseFolders(allowsMultipleSelection: Bool = true) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = allowsMultipleSelection
        panel.resolvesAliases = true
        let response = panel.runModal()
        guard response == .OK else { return [] }
        return panel.urls.map(\.standardizedFileURL)
    }
}

/// Observes `NSWorkspace` volume mount and unmount notifications.
@MainActor
public final class VolumeMountObserver {
    public enum Event: Sendable, Equatable {
        case mounted(volumeUUID: String, volumeURL: URL)
        case unmounted(volumeUUID: String, volumeURL: URL)
    }

    nonisolated(unsafe) private var tokens: [NSObjectProtocol] = []
    private let center: NotificationCenter
    private let handler: @MainActor (Event) -> Void

    public init(
        center: NotificationCenter = NSWorkspace.shared.notificationCenter,
        handler: @escaping @MainActor (Event) -> Void
    ) {
        self.center = center
        self.handler = handler
        startObserving()
    }

    deinit {
        for token in tokens {
            center.removeObserver(token)
        }
    }

    private func startObserving() {
        let mountToken = center.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let url = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            let identity = VolumePathResolver.resolve(url: url)
            Task { @MainActor [weak self] in
                self?.handler(.mounted(volumeUUID: identity.volumeUUID, volumeURL: url))
            }
        }

        let unmountToken = center.addObserver(
            forName: NSWorkspace.didUnmountNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let url = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            let identity = VolumePathResolver.resolve(url: url)
            Task { @MainActor [weak self] in
                self?.handler(.unmounted(volumeUUID: identity.volumeUUID, volumeURL: url))
            }
        }

        tokens = [mountToken, unmountToken]
    }
}

// MARK: - Option A: Cloud folder hydration state & picker

/// Hydration/materialization state of a cloud-stored file.
/// Opening a FileHandle on a `.notDownloaded` stub would trigger a macOS bulk download.
public enum CloudHydrationState: String, Sendable, Equatable {
    /// Materialized locally (or a plain local file).
    case downloaded
    /// File Provider stub only — reading bytes would force a download.
    case notDownloaded
    /// Not a cloud-storage path.
    case notCloud

    public static func state(for url: URL) -> CloudHydrationState {
        let standardized = url.standardizedFileURL
        guard CloudStoragePathClassifier.isCloudStoragePath(standardized.path) else {
            return .notCloud
        }
        // The key exists for File Provider items; nil means a regular materialized file.
        guard let status = try? standardized.resourceValues(
            forKeys: [.ubiquitousItemDownloadingStatusKey]
        ).ubiquitousItemDownloadingStatus else {
            return .downloaded
        }
        return status == .notDownloaded ? .notDownloaded : .downloaded
    }
}

public enum CloudFolderPickResult: Sendable, Equatable {
    case chosen(URL)
    case cancelled
    /// No `~/Library/CloudStorage` container — Google Drive for Desktop not installed.
    case googleDriveUnavailable
}

extension FolderPicker {
    /// Panel pre-pointed at `~/Library/CloudStorage`, defaulting to the first
    /// `GoogleDrive-*` volume when present. The chosen URL still feeds the
    /// existing security-scoped bookmark flow at the call site.
    @MainActor
    public static func chooseCloudFolder() -> CloudFolderPickResult {
        let cloudRoot = URL(
            fileURLWithPath: CloudStoragePathClassifier.cloudStorageRootPath,
            isDirectory: true
        )
        guard FileManager.default.fileExists(atPath: cloudRoot.path) else {
            return .googleDriveUnavailable
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        panel.directoryURL = CloudStoragePathClassifier.firstGoogleDriveRoot() ?? cloudRoot
        panel.prompt = "Add Cloud Folder"
        panel.message = "Choose a Google Drive (or other cloud storage) folder. "
            + "Google Drive for Desktop must be in Stream files mode."

        guard panel.runModal() == .OK, let raw = panel.urls.first else {
            return .cancelled
        }
        let url = raw.standardizedFileURL
        guard CloudStoragePathClassifier.isCloudStoragePath(url.path) else {
            return .cancelled
        }
        return .chosen(url)
    }
}
