import Foundation

/// Case transformation applied to the base filename during batch renaming.
public enum BatchRenameCaseTransform: String, CaseIterable, Identifiable, Sendable, Codable {
    case none
    case lowercase
    case uppercase
    case capitalized

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "Keep Original"
        case .lowercase: return "lowercase"
        case .uppercase: return "UPPERCASE"
        case .capitalized: return "Title Case"
        }
    }
}

/// Configuration for pattern-based batch renaming.
public struct BatchRenameOptions: Sendable, Equatable, Codable {
    /// Supports `{name}`, `{index}`, and `{ext}` tokens.
    public var pattern: String
    public var prefix: String
    public var suffix: String
    public var findText: String
    public var replaceText: String
    public var startIndex: Int
    public var indexPadding: Int
    public var caseTransform: BatchRenameCaseTransform

    public init(
        pattern: String = "{name}",
        prefix: String = "",
        suffix: String = "",
        findText: String = "",
        replaceText: String = "",
        startIndex: Int = 1,
        indexPadding: Int = 3,
        caseTransform: BatchRenameCaseTransform = .none
    ) {
        self.pattern = pattern
        self.prefix = prefix
        self.suffix = suffix
        self.findText = findText
        self.replaceText = replaceText
        self.startIndex = startIndex
        self.indexPadding = indexPadding
        self.caseTransform = caseTransform
    }
}

/// Dry-run preview item produced by `BatchRenameEngine`.
public struct BatchRenamePreview: Identifiable, Sendable, Equatable {
    public let id: String
    public let sourceURL: URL
    public let originalFileName: String
    public let proposedFileName: String
    public let destinationURL: URL
    public let isUnchanged: Bool
    public let hasCollision: Bool
    public let validationError: String?

    public var isReadyToApply: Bool {
        !isUnchanged && !hasCollision && validationError == nil
    }
}

/// Pure, testable batch rename planner with collision and invalid-character detection.
public enum BatchRenameEngine: Sendable {
    /// Generates a dry-run preview for renaming `urls` using `options`.
    public static func preview(urls: [URL], options: BatchRenameOptions) -> [BatchRenamePreview] {
        let padding = max(1, min(options.indexPadding, 8))
        let safePattern = options.pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "{name}"
            : options.pattern

        var drafts: [(url: URL, original: String, proposed: String, dest: URL, error: String?)] = []
        drafts.reserveCapacity(urls.count)

        for (offset, rawURL) in urls.enumerated() {
            let url = rawURL.standardizedFileURL
            let originalFileName = url.lastPathComponent
            let rawBase = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension

            var transformedBase = rawBase
            if !options.findText.isEmpty {
                transformedBase = transformedBase.replacingOccurrences(of: options.findText, with: options.replaceText)
            }
            switch options.caseTransform {
            case .none:
                break
            case .lowercase:
                transformedBase = transformedBase.lowercased()
            case .uppercase:
                transformedBase = transformedBase.uppercased()
            case .capitalized:
                transformedBase = transformedBase.capitalized
            }

            let indexNumber = options.startIndex + offset
            let formattedIndex = String(format: "%0\(padding)d", indexNumber)

            let expanded = safePattern
                .replacingOccurrences(of: "{name}", with: transformedBase)
                .replacingOccurrences(of: "{index}", with: formattedIndex)
                .replacingOccurrences(of: "{ext}", with: ext)

            let combinedBase = "\(options.prefix)\(expanded)\(options.suffix)"
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let validationError: String?
            if combinedBase.isEmpty {
                validationError = "Resulting filename cannot be empty."
            } else if combinedBase.contains("/") || combinedBase.contains(":") {
                validationError = "Filename cannot contain '/' or ':'."
            } else if combinedBase == "." || combinedBase == ".." {
                validationError = "Invalid filename."
            } else {
                validationError = nil
            }

            let finalFileName = ext.isEmpty ? combinedBase : "\(combinedBase).\(ext)"
            let destURL = url.deletingLastPathComponent().appendingPathComponent(finalFileName).standardizedFileURL
            drafts.append((url, originalFileName, finalFileName, destURL, validationError))
        }

        // Count proposed destination paths (case-insensitive for macOS APFS default)
        var targetCounts: [String: Int] = [:]
        for draft in drafts {
            targetCounts[draft.dest.path.lowercased(), default: 0] += 1
        }

        let sourcePathsLower = Set(drafts.map { $0.url.path.lowercased() })
        let fm = FileManager.default

        return drafts.map { draft in
            let isUnchanged = draft.url.path == draft.dest.path
            let lowerDest = draft.dest.path.lowercased()
            let duplicateInBatch = (targetCounts[lowerDest] ?? 0) > 1
            let existsExternally = !isUnchanged
                && !sourcePathsLower.contains(lowerDest)
                && fm.fileExists(atPath: draft.dest.path)
            let hasCollision = duplicateInBatch || existsExternally

            return BatchRenamePreview(
                id: draft.url.path,
                sourceURL: draft.url,
                originalFileName: draft.original,
                proposedFileName: draft.proposed,
                destinationURL: draft.dest,
                isUnchanged: isUnchanged,
                hasCollision: hasCollision,
                validationError: draft.error
            )
        }
    }
}
