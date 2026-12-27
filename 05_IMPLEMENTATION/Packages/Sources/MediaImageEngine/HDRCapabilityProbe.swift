import AppKit
import Foundation

/// Live display HDR/EDR headroom probe for Phase 6 research & diagnostics.
/// Accurately reports current macOS display capability without claiming unverified video EDR output.
public struct HDRCapabilityInfo: Sendable, Equatable {
    public let displayName: String
    public let currentEDRHeadroom: Double
    public let potentialEDRHeadroom: Double
    public let referenceEDRHeadroom: Double
    public let backingScaleFactor: Double

    public var supportsEDR: Bool {
        potentialEDRHeadroom > 1.05
    }

    public var summaryLabel: String {
        if supportsEDR {
            return String(format: "EDR Capable (%.2f× potential / %.2f× current)", potentialEDRHeadroom, currentEDRHeadroom)
        }
        return "Standard Dynamic Range (1.00×)"
    }

    /// Queries the main screen on the main actor.
    @MainActor
    public static func current() -> HDRCapabilityInfo {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return HDRCapabilityInfo(
                displayName: "Unknown Display",
                currentEDRHeadroom: 1.0,
                potentialEDRHeadroom: 1.0,
                referenceEDRHeadroom: 1.0,
                backingScaleFactor: 1.0
            )
        }
        return HDRCapabilityInfo(
            displayName: screen.localizedName,
            currentEDRHeadroom: Double(screen.maximumExtendedDynamicRangeColorComponentValue),
            potentialEDRHeadroom: Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue),
            referenceEDRHeadroom: Double(screen.maximumReferenceExtendedDynamicRangeColorComponentValue),
            backingScaleFactor: Double(screen.backingScaleFactor)
        )
    }
}
