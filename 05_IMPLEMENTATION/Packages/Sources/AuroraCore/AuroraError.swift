import Foundation

/// Shared foundational error type for AURORA modules.
public enum AuroraError: Error, Sendable, Equatable, LocalizedError {
    case invalidInput(reason: String)
    case resourceUnavailable(description: String)
    case operationFailed(reason: String)

    public var errorDescription: String? {
        switch self {
        case let .invalidInput(reason):
            return reason
        case let .resourceUnavailable(description):
            return description
        case let .operationFailed(reason):
            return reason
        }
    }
}
