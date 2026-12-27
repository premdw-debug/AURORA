import Foundation

/// Non-destructive viewing and export orientation transform applied at render/export time.
/// The source file on disk is never modified.
public struct ImageOrientationTransform: Sendable, Equatable, Codable {
    /// Clockwise 90-degree rotation steps, normalized to `0...3`.
    public private(set) var quarterTurns: Int
    public private(set) var flipHorizontal: Bool
    public private(set) var flipVertical: Bool

    public init(
        quarterTurns: Int = 0,
        flipHorizontal: Bool = false,
        flipVertical: Bool = false
    ) {
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
    }

    public static let identity = ImageOrientationTransform()

    public var isIdentity: Bool {
        quarterTurns == 0 && !flipHorizontal && !flipVertical
    }

    /// Rotation angle in clockwise degrees (`0`, `90`, `180`, `270`).
    public var rotationDegrees: Double {
        Double(quarterTurns) * 90.0
    }

    /// Returns `true` when the rotation swaps image width and height.
    public var swapsDimensions: Bool {
        quarterTurns % 2 == 1
    }

    public mutating func rotateRight() {
        quarterTurns = (quarterTurns + 1) % 4
    }

    public mutating func rotateLeft() {
        quarterTurns = (quarterTurns + 3) % 4
    }

    public mutating func toggleFlipHorizontal() {
        flipHorizontal.toggle()
    }

    public mutating func toggleFlipVertical() {
        flipVertical.toggle()
    }

    public mutating func reset() {
        quarterTurns = 0
        flipHorizontal = false
        flipVertical = false
    }

    /// Human-readable summary suitable for status bars and the inspector.
    public var summaryLabel: String {
        var parts: [String] = []
        if quarterTurns != 0 {
            parts.append("\(Int(rotationDegrees))°")
        }
        if flipHorizontal {
            parts.append("Flip H")
        }
        if flipVertical {
            parts.append("Flip V")
        }
        return parts.isEmpty ? "Original" : parts.joined(separator: " · ")
    }
}
