import OSLog

/// Centralized OSLog categories for AURORA.
public enum AuroraLogger: Sendable {
    public static let subsystem = "local.aurora"

    public enum Category: String, Sendable, CaseIterable {
        case app
        case core
        case database
        case fileAccess
        case media
    }

    public static func logger(for category: Category) -> Logger {
        Logger(subsystem: subsystem, category: category.rawValue)
    }

    public static let app = logger(for: .app)
    public static let core = logger(for: .core)
    public static let database = logger(for: .database)
    public static let fileAccess = logger(for: .fileAccess)
    public static let media = logger(for: .media)
}
