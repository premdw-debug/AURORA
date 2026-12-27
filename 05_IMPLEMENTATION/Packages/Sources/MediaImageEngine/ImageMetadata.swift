import Foundation

/// Immutable image and EXIF metadata extracted via `ImageIO` without allocating full bitmaps.
public struct ImageMetadata: Sendable, Equatable {
    public let fileURL: URL
    public let fileName: String
    public let fileSizeBytes: Int64
    public let uti: String?
    public let formatName: String
    public let width: Int
    public let height: Int
    public let orientation: Int
    public let colorSpaceName: String?
    public let bitDepth: Int?
    public let hasAlpha: Bool
    public let dpiWidth: Double?
    public let dpiHeight: Double?
    public let frameCount: Int

    public let cameraMake: String?
    public let cameraModel: String?
    public let lensModel: String?
    public let capturedAt: Date?
    public let isoSpeed: Int?
    public let fNumber: Double?
    public let exposureTimeSeconds: Double?
    public let focalLengthMM: Double?

    public init(
        fileURL: URL,
        fileName: String,
        fileSizeBytes: Int64,
        uti: String?,
        formatName: String,
        width: Int,
        height: Int,
        orientation: Int = 1,
        colorSpaceName: String? = nil,
        bitDepth: Int? = nil,
        hasAlpha: Bool = false,
        dpiWidth: Double? = nil,
        dpiHeight: Double? = nil,
        frameCount: Int = 1,
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        lensModel: String? = nil,
        capturedAt: Date? = nil,
        isoSpeed: Int? = nil,
        fNumber: Double? = nil,
        exposureTimeSeconds: Double? = nil,
        focalLengthMM: Double? = nil
    ) {
        self.fileURL = fileURL
        self.fileName = fileName
        self.fileSizeBytes = fileSizeBytes
        self.uti = uti
        self.formatName = formatName
        self.width = width
        self.height = height
        self.orientation = orientation
        self.colorSpaceName = colorSpaceName
        self.bitDepth = bitDepth
        self.hasAlpha = hasAlpha
        self.dpiWidth = dpiWidth
        self.dpiHeight = dpiHeight
        self.frameCount = max(1, frameCount)
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.lensModel = lensModel
        self.capturedAt = capturedAt
        self.isoSpeed = isoSpeed
        self.fNumber = fNumber
        self.exposureTimeSeconds = exposureTimeSeconds
        self.focalLengthMM = focalLengthMM
    }

    /// Oriented display width respecting EXIF orientations 5–8.
    public var orientedWidth: Int {
        (5...8).contains(orientation) ? height : width
    }

    /// Oriented display height respecting EXIF orientations 5–8.
    public var orientedHeight: Int {
        (5...8).contains(orientation) ? width : height
    }

    public var dimensionsLabel: String {
        "\(orientedWidth) × \(orientedHeight)"
    }

    public var fileSizeLabel: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    public var apertureLabel: String? {
        guard let fNumber, fNumber > 0 else { return nil }
        return String(format: "ƒ/%.1f", fNumber)
    }

    public var shutterSpeedLabel: String? {
        guard let exposureTimeSeconds, exposureTimeSeconds > 0 else { return nil }
        if exposureTimeSeconds >= 1.0 {
            return String(format: "%.1fs", exposureTimeSeconds)
        }
        let denominator = max(1, Int((1.0 / exposureTimeSeconds).rounded()))
        return "1/\(denominator)s"
    }

    public var focalLengthLabel: String? {
        guard let focalLengthMM, focalLengthMM > 0 else { return nil }
        if focalLengthMM.rounded() == focalLengthMM {
            return String(format: "%.0f mm", focalLengthMM)
        }
        return String(format: "%.1f mm", focalLengthMM)
    }

    public var isoLabel: String? {
        guard let isoSpeed, isoSpeed > 0 else { return nil }
        return "ISO \(isoSpeed)"
    }

    public var cameraSummaryLabel: String? {
        let parts = [cameraMake, cameraModel]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        if parts.count == 2, parts[1].localizedCaseInsensitiveContains(parts[0]) {
            return parts[1]
        }
        return parts.joined(separator: " ")
    }
}
