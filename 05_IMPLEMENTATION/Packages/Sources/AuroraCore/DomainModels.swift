import Darwin
import Foundation

/// Status lifecycle for a folder indexing run.
public enum IndexRunStatus: String, Sendable, Equatable, Codable {
    case running
    case completed
    case cancelled
    case failed
    case interrupted
}

/// Domain model representing a user-authorized indexed folder root.
public struct IndexedFolderRecord: Sendable, Equatable, Identifiable, Codable {
    public let id: Int64?
    public let volumeUUID: String
    public let isSyntheticVolumeID: Bool
    public let relativeRootPath: String
    public let canonicalPath: String
    public let bookmarkData: Data?
    public let isOnline: Bool
    public let parentFolderID: Int64?
    public let lastCompletedScanID: Int64?
    public let lastIndexedAt: Date?

    public init(
        id: Int64? = nil,
        volumeUUID: String,
        isSyntheticVolumeID: Bool = false,
        relativeRootPath: String,
        canonicalPath: String,
        bookmarkData: Data? = nil,
        isOnline: Bool = true,
        parentFolderID: Int64? = nil,
        lastCompletedScanID: Int64? = nil,
        lastIndexedAt: Date? = nil
    ) {
        self.id = id
        self.volumeUUID = volumeUUID
        self.isSyntheticVolumeID = isSyntheticVolumeID
        self.relativeRootPath = relativeRootPath
        self.canonicalPath = canonicalPath
        self.bookmarkData = bookmarkData
        self.isOnline = isOnline
        self.parentFolderID = parentFolderID
        self.lastCompletedScanID = lastCompletedScanID
        self.lastIndexedAt = lastIndexedAt
    }

    /// Display name derived from the canonical path.
    public var displayName: String {
        let name = URL(fileURLWithPath: canonicalPath).lastPathComponent
        return name.isEmpty ? canonicalPath : name
    }
}

/// Domain model representing a single folder indexing scan run.
public struct IndexRunRecord: Sendable, Equatable, Identifiable, Codable {
    public let id: Int64?
    public let folderID: Int64
    public let status: IndexRunStatus
    public let scanErrors: Int
    public let rootReadable: Bool
    public let rootVolumeOnline: Bool
    public let scannedCount: Int
    public let addedCount: Int
    public let updatedCount: Int
    public let missingMarkedCount: Int
    public let lastError: String?
    public let startedAt: Date
    public let updatedAt: Date
    public let finishedAt: Date?

    public init(
        id: Int64? = nil,
        folderID: Int64,
        status: IndexRunStatus,
        scanErrors: Int = 0,
        rootReadable: Bool = true,
        rootVolumeOnline: Bool = true,
        scannedCount: Int = 0,
        addedCount: Int = 0,
        updatedCount: Int = 0,
        missingMarkedCount: Int = 0,
        lastError: String? = nil,
        startedAt: Date = Date(),
        updatedAt: Date = Date(),
        finishedAt: Date? = nil
    ) {
        self.id = id
        self.folderID = folderID
        self.status = status
        self.scanErrors = scanErrors
        self.rootReadable = rootReadable
        self.rootVolumeOnline = rootVolumeOnline
        self.scannedCount = scannedCount
        self.addedCount = addedCount
        self.updatedCount = updatedCount
        self.missingMarkedCount = missingMarkedCount
        self.lastError = lastError
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.finishedAt = finishedAt
    }
}

/// Domain model representing a single indexed media item.
public struct MediaItemRecord: Sendable, Equatable, Identifiable, Codable {
    public let id: Int64?
    public let folderID: Int64
    public let volumeUUID: String
    public let relativePath: String
    public let canonicalPath: String
    public let fileResourceIDBlob: Data?
    public let fileResourceIDHash: String?
    public let posixInode: Int64?
    public let fileName: String
    public let fileExtension: String
    public let uti: String?
    public let mediaType: String
    public let fileSize: Int64
    public let contentHash: String?
    public let capturedAt: Date?
    public let modifiedAt: Date?
    public let addedAt: Date
    public let lastOpenedAt: Date?
    public let lastSeenScanID: Int64?
    public let missingAt: Date?
    public let width: Int?
    public let height: Int?
    public let durationSec: Double?
    public let isFavorite: Bool
    public let rating: Int
    public let deletedAt: Date?
    public let hiddenAt: Date?

    public init(
        id: Int64? = nil,
        folderID: Int64,
        volumeUUID: String,
        relativePath: String,
        canonicalPath: String,
        fileResourceIDBlob: Data? = nil,
        fileResourceIDHash: String? = nil,
        posixInode: Int64? = nil,
        fileName: String,
        fileExtension: String,
        uti: String? = nil,
        mediaType: String,
        fileSize: Int64 = 0,
        contentHash: String? = nil,
        capturedAt: Date? = nil,
        modifiedAt: Date? = nil,
        addedAt: Date = Date(),
        lastOpenedAt: Date? = nil,
        lastSeenScanID: Int64? = nil,
        missingAt: Date? = nil,
        width: Int? = nil,
        height: Int? = nil,
        durationSec: Double? = nil,
        isFavorite: Bool = false,
        rating: Int = 0,
        deletedAt: Date? = nil,
        hiddenAt: Date? = nil
    ) {
        self.id = id
        self.folderID = folderID
        self.volumeUUID = volumeUUID
        self.relativePath = relativePath
        self.canonicalPath = canonicalPath
        self.fileResourceIDBlob = fileResourceIDBlob
        self.fileResourceIDHash = fileResourceIDHash
        self.posixInode = posixInode
        self.fileName = fileName
        self.fileExtension = fileExtension
        self.uti = uti
        self.mediaType = mediaType
        self.fileSize = fileSize
        self.contentHash = contentHash
        self.capturedAt = capturedAt
        self.modifiedAt = modifiedAt
        self.addedAt = addedAt
        self.lastOpenedAt = lastOpenedAt
        self.lastSeenScanID = lastSeenScanID
        self.missingAt = missingAt
        self.width = width
        self.height = height
        self.durationSec = durationSec
        self.isFavorite = isFavorite
        self.rating = rating
        self.deletedAt = deletedAt
        self.hiddenAt = hiddenAt
    }
}


// MARK: - Phase 5: Organization & Non-Destructive Editing Models

/// User-created media collection record.
public struct CollectionRecord: Sendable, Equatable, Identifiable, Codable {
    public let id: Int64
    public let name: String
    public let createdAt: Date
    public let itemCount: Int

    public init(id: Int64, name: String, createdAt: Date = Date(), itemCount: Int = 0) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.itemCount = itemCount
    }
}

/// Tag record with current usage count.
public struct TagRecord: Sendable, Equatable, Identifiable, Codable {
    public let id: Int64
    public let name: String
    public let usageCount: Int

    public init(id: Int64, name: String, usageCount: Int = 0) {
        self.id = id
        self.name = name
        self.usageCount = usageCount
    }
}

/// Built-in rule-based Smart Collections evaluated dynamically over the library.
public enum SmartCollectionKind: String, CaseIterable, Identifiable, Sendable {
    case topRated
    case recent
    case picks
    case rejected

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .topRated:
            return "Top Rated"
        case .recent:
            return "Last 7 Days"
        case .picks: return "Picks"
        case .rejected: return "Rejected"
        }
    }

    public var systemImage: String {
        switch self {
        case .topRated:
            return "star.fill"
        case .recent:
            return "clock"
        case .picks: return "flag.fill"
        case .rejected: return "xmark.circle"
        }
    }
}

/// Non-destructive crop, Core Image adjustment, and optional RAW tuning recipe persisted in `edit_recipes`.
public struct EditRecipe: Sendable, Equatable, Codable {
    public var exposure: Double
    public var contrast: Double
    public var saturation: Double
    public var temperature: Double
    public var vignette: Double
    public var cropX: Double
    public var cropY: Double
    public var cropWidth: Double
    public var cropHeight: Double

    // Phase 6 — Optional non-destructive Camera RAW tuning parameters (`CIRAWFilter`).
    public var rawExposureEV: Double
    public var rawBoostAmount: Double
    public var rawNoiseReduction: Double
    public var rawSharpness: Double

    public static let identity = EditRecipe()

    public init(
        exposure: Double = 0.0,
        contrast: Double = 1.0,
        saturation: Double = 1.0,
        temperature: Double = 0.0,
        vignette: Double = 0.0,
        cropX: Double = 0.0,
        cropY: Double = 0.0,
        cropWidth: Double = 1.0,
        cropHeight: Double = 1.0,
        rawExposureEV: Double = 0.0,
        rawBoostAmount: Double = 1.0,
        rawNoiseReduction: Double = 0.0,
        rawSharpness: Double = 0.0
    ) {
        self.exposure = exposure
        self.contrast = contrast
        self.saturation = saturation
        self.temperature = temperature
        self.vignette = vignette
        self.cropX = cropX
        self.cropY = cropY
        self.cropWidth = cropWidth
        self.cropHeight = cropHeight
        self.rawExposureEV = rawExposureEV
        self.rawBoostAmount = rawBoostAmount
        self.rawNoiseReduction = rawNoiseReduction
        self.rawSharpness = rawSharpness
    }

    enum CodingKeys: String, CodingKey {
        case exposure, contrast, saturation, temperature, vignette
        case cropX, cropY, cropWidth, cropHeight
        case rawExposureEV, rawBoostAmount, rawNoiseReduction, rawSharpness
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        exposure = try container.decodeIfPresent(Double.self, forKey: .exposure) ?? 0.0
        contrast = try container.decodeIfPresent(Double.self, forKey: .contrast) ?? 1.0
        saturation = try container.decodeIfPresent(Double.self, forKey: .saturation) ?? 1.0
        temperature = try container.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.0
        vignette = try container.decodeIfPresent(Double.self, forKey: .vignette) ?? 0.0
        cropX = try container.decodeIfPresent(Double.self, forKey: .cropX) ?? 0.0
        cropY = try container.decodeIfPresent(Double.self, forKey: .cropY) ?? 0.0
        cropWidth = try container.decodeIfPresent(Double.self, forKey: .cropWidth) ?? 1.0
        cropHeight = try container.decodeIfPresent(Double.self, forKey: .cropHeight) ?? 1.0
        rawExposureEV = try container.decodeIfPresent(Double.self, forKey: .rawExposureEV) ?? 0.0
        rawBoostAmount = try container.decodeIfPresent(Double.self, forKey: .rawBoostAmount) ?? 1.0
        rawNoiseReduction = try container.decodeIfPresent(Double.self, forKey: .rawNoiseReduction) ?? 0.0
        rawSharpness = try container.decodeIfPresent(Double.self, forKey: .rawSharpness) ?? 0.0
    }

    public var hasCrop: Bool {
        abs(cropX) > 0.001 || abs(cropY) > 0.001 || abs(cropWidth - 1.0) > 0.001 || abs(cropHeight - 1.0) > 0.001
    }

    public var hasColorAdjustments: Bool {
        abs(exposure) > 0.001
            || abs(contrast - 1.0) > 0.001
            || abs(saturation - 1.0) > 0.001
            || abs(temperature) > 0.001
            || abs(vignette) > 0.001
    }

    public var hasRAWAdjustments: Bool {
        abs(rawExposureEV) > 0.001
            || abs(rawBoostAmount - 1.0) > 0.001
            || abs(rawNoiseReduction) > 0.001
            || abs(rawSharpness) > 0.001
    }

    public var isIdentity: Bool {
        !hasCrop && !hasColorAdjustments && !hasRAWAdjustments
    }

    public mutating func reset() {
        self = .identity
    }

    public func encodedJSON() throws -> String {
        let data = try JSONEncoder().encode(self)
        return String(decoding: data, as: UTF8.self)
    }

    public static func decoded(from json: String) -> EditRecipe? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(EditRecipe.self, from: data)
    }
}


/// Review decisions are independent of ratings, favorites and deletion.
public enum ReviewFlag: String, Sendable {
    case pick, reject
}

public struct RecipeVersion: Identifiable, Sendable {
    public let id: Int64
    public let name: String
    public let recipe: EditRecipe

    public init(id: Int64, name: String, recipe: EditRecipe) {
        self.id = id
        self.name = name
        self.recipe = recipe
    }
}

// MARK: - Option A: Cloud (File Provider) folder detection — no schema migration

/// Pure, testable detection of macOS File Provider cloud-storage folders
/// (Google Drive for Desktop, Dropbox, …) under `~/Library/CloudStorage/`.
public enum CloudStoragePathClassifier: Sendable {
    /// Real user home directory. Under the App Sandbox (`com.apple.security.app-sandbox`),
    /// `NSHomeDirectory()` returns the sandbox container (`~/Library/Containers/<bundle>/Data`),
    /// hiding `~/Library/CloudStorage`. `getpwuid(getuid())` resolves the true user home.
    static var realUserHomePath: String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            let path = String(cString: dir)
            if !path.isEmpty { return path }
        }
        if let envHome = ProcessInfo.processInfo.environment["HOME"], !envHome.isEmpty {
            return envHome
        }
        return NSHomeDirectory()
    }

    /// Default container path; injectable in tests via the `root:` parameters.
    public static var cloudStorageRootPath: String {
        realUserHomePath + "/Library/CloudStorage"
    }

    /// True when `path` lives inside the CloudStorage container (not the container root itself).
    public static func isCloudStoragePath(_ path: String, root: String? = nil) -> Bool {
        let base = (root ?? cloudStorageRootPath).standardizedFilePath
        guard !base.isEmpty else { return false }
        let standardized = path.standardizedFilePath
        guard !standardized.isEmpty else { return false }
        return standardized.hasPrefix(base + "/")
    }

    /// True when `path` belongs to a Google Drive for Desktop volume
    /// (`~/Library/CloudStorage/GoogleDrive-<account>/…`).
    public static func isGoogleDrivePath(_ path: String, root: String? = nil) -> Bool {
        let base = (root ?? cloudStorageRootPath).standardizedFilePath
        guard isCloudStoragePath(path, root: root) else { return false }
        let remainder = String(path.standardizedFilePath.dropFirst(base.count + 1))
        let firstComponent = remainder.split(separator: "/").first.map(String.init) ?? ""
        return firstComponent.hasPrefix("GoogleDrive-")
    }

    /// Human-readable provider name, or nil for non-cloud paths.
    public static func cloudProviderName(for path: String, root: String? = nil) -> String? {
        guard isCloudStoragePath(path, root: root) else { return nil }
        return isGoogleDrivePath(path, root: root) ? "Google Drive" : "Cloud"
    }

    /// First installed `GoogleDrive-*` root inside the CloudStorage container, or nil.
    public static func firstGoogleDriveRoot(in root: URL? = nil) -> URL? {
        let base = root ?? URL(fileURLWithPath: cloudStorageRootPath, isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else {
            return nil
        }
        return names
            .filter { $0.hasPrefix("GoogleDrive-") }
            .sorted()
            .first
            .map { base.appendingPathComponent($0, isDirectory: true) }
    }
}

private extension String {
    var standardizedFilePath: String {
        (self as NSString).standardizingPath
            .precomposedStringWithCanonicalMapping
    }
}

public extension IndexedFolderRecord {
    /// True when this folder root is a cloud (File Provider) folder. Computed
    /// from `canonicalPath`, so no `is_cloud` migration is required and all
    /// existing rows remain valid.
    var isCloud: Bool {
        CloudStoragePathClassifier.isCloudStoragePath(canonicalPath)
    }

    /// True specifically for Google Drive for Desktop roots.
    var isGoogleDrive: Bool {
        CloudStoragePathClassifier.isGoogleDrivePath(canonicalPath)
    }

    /// "Google Drive" / "Cloud" for cloud folders, else "".
    var cloudProviderName: String {
        CloudStoragePathClassifier.cloudProviderName(for: canonicalPath) ?? ""
    }
}
