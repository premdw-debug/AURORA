import AuroraCore
import Foundation
import GRDB

/// Candidate row returned for rename reconciliation checks.
/// Callers MUST verify equality by deserializing `fileResourceIDBlob` via `FileResourceIDCodec.areEqual`.
public struct MediaRenameCandidate: Sendable, Equatable {
    public let id: Int64
    public let folderID: Int64
    public let fileResourceIDBlob: Data
    public let relativePath: String

    public init(id: Int64, folderID: Int64, fileResourceIDBlob: Data, relativePath: String) {
        self.id = id
        self.folderID = folderID
        self.fileResourceIDBlob = fileResourceIDBlob
        self.relativePath = relativePath
    }
}

/// Sort orders supported for library queries.
public enum MediaSortOrder: String, CaseIterable, Identifiable, Sendable {
    case nameAsc
    case nameDesc
    case modifiedDesc
    case modifiedAsc
    case sizeDesc
    case sizeAsc
    case typeAsc

    public var id: String { rawValue }
}

/// Aggregate library counts returned by SQLite.
public struct MediaLibraryCounts: Sendable, Equatable {
    public let photos: Int
    public let videos: Int
    public let missing: Int
    public let totalBytes: Int64

    public var total: Int { photos + videos }

    public init(photos: Int = 0, videos: Int = 0, missing: Int = 0, totalBytes: Int64 = 0) {
        self.photos = photos
        self.videos = videos
        self.missing = missing
        self.totalBytes = totalBytes
    }
}

/// Encapsulated SQLite database boundary for AURORA.
/// All `GRDB` types remain private to this module.
/// Supports both on-disk WAL `DatabasePool` and in-memory `DatabaseQueue` (for unit tests).
public struct AuroraDatabase: Sendable {
    private let writer: any DatabaseWriter
    private let isInMemory: Bool

    private init(writer: any DatabaseWriter, isInMemory: Bool) {
        self.writer = writer
        self.isInMemory = isInMemory
    }

    /// Creates an in-memory database configured with foreign keys and `v1_initial` migrations applied.
    public static func inMemory(runMigrations: Bool = true) throws -> AuroraDatabase {
        var config = Configuration()
        config.foreignKeysEnabled = true

        do {
            let queue = try DatabaseQueue(configuration: config)
            let db = AuroraDatabase(writer: queue, isInMemory: true)
            if runMigrations {
                try db.migrate()
            }
            return db
        } catch {
            AuroraLogger.database.error("Failed to open in-memory database: \(error.localizedDescription, privacy: .private)")
            throw AuroraError.operationFailed(reason: "Failed to open in-memory database: \(error.localizedDescription)")
        }
    }

    /// Opens an on-disk SQLite database using `DatabasePool` (WAL mode + `PRAGMA foreign_keys = ON`).
    /// Optionally runs a `VACUUM INTO` backup before applying schema migrations if the file already exists.
    public static func open(
        at url: URL,
        backupDirectory: URL? = nil,
        runMigrations: Bool = true
    ) throws -> AuroraDatabase {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let fileExisted = fm.fileExists(atPath: url.path)

        var config = Configuration()
        config.foreignKeysEnabled = true
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON;")
            // Zero freed pages, so purged OCR text does not linger in the database file.
            try db.execute(sql: "PRAGMA secure_delete = ON;")
        }

        do {
            let pool = try DatabasePool(path: url.path, configuration: config)
            let db = AuroraDatabase(writer: pool, isInMemory: false)

            if runMigrations {
                var pruneAfterSuccess: URL?
                if fileExisted, let backupDirectory, try db.hasPendingMigrations(),
                   try pool.read({ try $0.tableExists("media_items") }) {
                    try fm.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
                    let token = UUID().uuidString
                    let pending = backupDirectory.appendingPathComponent(".pending-\(token).sqlite")
                    defer { try? fm.removeItem(at: pending) }
                    try db.backupDatabase(to: pending)
                    try Self.validateBackup(at: pending)
                    let backupURL = backupDirectory.appendingPathComponent("catalog-backup-\(token).sqlite")
                    try fm.moveItem(at: pending, to: backupURL)
                    pruneAfterSuccess = backupDirectory
                }
                try db.migrate()
                if let directory = pruneAfterSuccess { Self.pruneBackups(in: directory, keep: 5) }
            }
            return db
        } catch let error as AuroraError {
            throw error
        } catch {
            AuroraLogger.database.error("Failed to open database at \(url.path, privacy: .private): \(error.localizedDescription, privacy: .private)")
            throw AuroraError.operationFailed(reason: "Failed to open database: \(error.localizedDescription)")
        }
    }

    /// Inspect a standalone VACUUM INTO copy without creating a new schema in an empty file.
    public static func validateBackup(at url: URL) throws {
        var config = Configuration()
        config.readonly = true
        let queue = try DatabaseQueue(path: url.path, configuration: config)
        try queue.read { db in
            let tables = try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name IN ('indexed_folders','media_items','edit_recipes')")
            let result = try String.fetchOne(db, sql: "PRAGMA integrity_check")
            let violations = try Row.fetchAll(db, sql: "PRAGMA foreign_key_check")
            guard tables == 3, result == "ok", violations.isEmpty else {
                throw AuroraError.operationFailed(reason: "Not a valid AURORA catalog backup.")
            }
        }
    }

    // MARK: - Diagnostics & Maintenance

    /// Returns the runtime SQLite version string.
    public func sqliteVersion() throws -> String {
        try wrap("query SQLite version") {
            try writer.read { db in
                try String.fetchOne(db, sql: "SELECT sqlite_version()") ?? ""
            }
        }
    }

    /// Returns whether `PRAGMA foreign_keys` is enabled on database connections.
    public func foreignKeysEnabled() throws -> Bool {
        try wrap("query PRAGMA foreign_keys") {
            try writer.read { db in
                let value = try Int.fetchOne(db, sql: "PRAGMA foreign_keys") ?? 0
                return value == 1
            }
        }
    }

    /// Returns the SQLite journal mode (e.g., `wal` for on-disk `DatabasePool`).
    public func journalMode() throws -> String {
        try wrap("query PRAGMA journal_mode") {
            try writer.read { db in
                try String.fetchOne(db, sql: "PRAGMA journal_mode") ?? ""
            }
        }
    }

    /// Runs `PRAGMA foreign_key_check` and returns the count of violations (`0` means clean).
    public func foreignKeyViolationCount() throws -> Int {
        try wrap("run PRAGMA foreign_key_check") {
            try writer.read { db in
                let rows = try Row.fetchAll(db, sql: "PRAGMA foreign_key_check;")
                return rows.count
            }
        }
    }

    /// Runs `PRAGMA integrity_check` and returns the status message (`"ok"` means clean).
    public func integrityCheck() throws -> String {
        try wrap("run PRAGMA integrity_check") {
            try writer.read { db in
                try String.fetchOne(db, sql: "PRAGMA integrity_check;") ?? ""
            }
        }
    }

    /// Writes a consistent SQLite backup using `VACUUM INTO`. Disabled for in-memory databases.
    public func backupDatabase(to destinationURL: URL) throws {
        guard !isInMemory else {
            throw AuroraError.invalidInput(reason: "VACUUM INTO backup is disabled for in-memory databases.")
        }
        let escaped = destinationURL.path.replacingOccurrences(of: "'", with: "''")
        try wrap("create VACUUM INTO backup") {
            try writer.writeWithoutTransaction { db in
                try db.execute(sql: "VACUUM INTO '\(escaped)';")
            }
        }
    }

    private static func pruneBackups(in directory: URL, keep: Int = 5) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let backups = files
            .filter { $0.lastPathComponent.hasPrefix("catalog-backup-") && $0.pathExtension == "sqlite" }
            .sorted { lhs, rhs in
                let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if lDate != rDate { return lDate > rDate }
                return lhs.lastPathComponent > rhs.lastPathComponent
            }

        guard backups.count > keep else { return }
        for old in backups.dropFirst(keep) {
            try? fm.removeItem(at: old)
        }
    }

    // MARK: - Migrations

    /// Returns true if any registered migration has not yet been applied.
    public func hasPendingMigrations() throws -> Bool {
        let migrator = makeMigrator()
        return try wrap("check pending database migrations") {
            try writer.read { db in
                try !migrator.hasCompletedMigrations(db)
            }
        }
    }

    /// Applies sequential named GRDB migrations (`eraseDatabaseOnSchemaChange = false`).
    public func migrate() throws {
        let migrator = makeMigrator()
        try wrap("run database migrations") {
            try migrator.migrate(writer)
        }
        enableSecureDiscoveryDelete()
    }

    /// FTS5 keeps deleted words inside its index segments unless `secure-delete` is on.
    /// The setting persists in the catalog. The one-time `optimize` also drops words
    /// left behind by deletions made before it was enabled. Best effort: a failure here
    /// must not stop the library from opening.
    private func enableSecureDiscoveryDelete() {
        do {
            try writer.write { db in
                let enabled = try Int.fetchOne(db, sql: "SELECT v FROM discovery_fts_config WHERE k = 'secure-delete'")
                guard enabled != 1 else { return }
                try db.execute(sql: "INSERT INTO discovery_fts(discovery_fts, rank) VALUES('secure-delete', 1)")
                try db.execute(sql: "INSERT INTO discovery_fts(discovery_fts) VALUES('optimize')")
            }
        } catch {
            AuroraLogger.database.error("Could not enable secure delete for search analysis: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func makeMigrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.eraseDatabaseOnSchemaChange = false

        migrator.registerMigration("v1_initial") { db in
            try db.execute(sql: """
                CREATE TABLE indexed_folders (
                    id                     INTEGER PRIMARY KEY AUTOINCREMENT,
                    volume_uuid            TEXT NOT NULL,
                    is_synthetic_volume_id INTEGER NOT NULL DEFAULT 0,
                    relative_root_path     TEXT NOT NULL,
                    canonical_path         TEXT NOT NULL,
                    bookmark_data          BLOB,
                    is_online              INTEGER NOT NULL DEFAULT 1,
                    parent_folder_id       INTEGER REFERENCES indexed_folders(id) ON DELETE SET NULL,
                    last_completed_scan_id INTEGER,
                    last_indexed_at        REAL,
                    UNIQUE(volume_uuid, relative_root_path)
                );

                CREATE TABLE index_runs (
                    id                   INTEGER PRIMARY KEY AUTOINCREMENT,
                    folder_id            INTEGER NOT NULL REFERENCES indexed_folders(id) ON DELETE CASCADE,
                    status               TEXT NOT NULL CHECK (status IN ('running','completed','cancelled','failed','interrupted')),
                    scan_errors          INTEGER NOT NULL DEFAULT 0,
                    root_readable        INTEGER NOT NULL DEFAULT 1,
                    root_volume_online   INTEGER NOT NULL DEFAULT 1,
                    scanned_count        INTEGER NOT NULL DEFAULT 0,
                    added_count          INTEGER NOT NULL DEFAULT 0,
                    updated_count        INTEGER NOT NULL DEFAULT 0,
                    missing_marked_count INTEGER NOT NULL DEFAULT 0,
                    last_error           TEXT,
                    started_at           REAL NOT NULL,
                    updated_at           REAL NOT NULL,
                    finished_at          REAL
                );

                CREATE TABLE media_items (
                    id                    INTEGER PRIMARY KEY AUTOINCREMENT,
                    folder_id             INTEGER NOT NULL REFERENCES indexed_folders(id) ON DELETE RESTRICT,
                    volume_uuid           TEXT NOT NULL,
                    relative_path         TEXT NOT NULL,
                    canonical_path        TEXT NOT NULL,
                    file_resource_id_blob BLOB,
                    file_resource_id_hash TEXT,
                    posix_inode           INTEGER,
                    file_name             TEXT NOT NULL,
                    extension             TEXT NOT NULL DEFAULT '',
                    uti                   TEXT,
                    media_type            TEXT NOT NULL,
                    file_size             INTEGER NOT NULL DEFAULT 0,
                    content_hash          TEXT,
                    captured_at           REAL,
                    modified_at           REAL,
                    added_at              REAL NOT NULL,
                    last_opened_at        REAL,
                    last_seen_scan_id     INTEGER,
                    missing_at            REAL,
                    width                 INTEGER,
                    height                INTEGER,
                    duration_sec          REAL,
                    is_favorite           INTEGER NOT NULL DEFAULT 0,
                    rating                INTEGER NOT NULL DEFAULT 0,
                    UNIQUE(volume_uuid, relative_path)
                );

                CREATE INDEX idx_media_items_folder ON media_items(folder_id);
                CREATE INDEX idx_media_items_resource_hash ON media_items(file_resource_id_hash);
                CREATE INDEX idx_media_items_missing ON media_items(missing_at);

                CREATE TABLE image_metadata (
                    media_id     INTEGER PRIMARY KEY REFERENCES media_items(id) ON DELETE CASCADE,
                    camera_make  TEXT,
                    camera_model TEXT,
                    lens_model   TEXT,
                    iso          INTEGER,
                    aperture     REAL,
                    shutter_desc TEXT
                );

                CREATE TABLE video_metadata (
                    media_id    INTEGER PRIMARY KEY REFERENCES media_items(id) ON DELETE CASCADE,
                    video_codec TEXT,
                    audio_codec TEXT,
                    container   TEXT,
                    frame_rate  REAL,
                    bit_rate    INTEGER
                );

                CREATE TABLE edit_recipes (
                    media_id    INTEGER PRIMARY KEY REFERENCES media_items(id) ON DELETE CASCADE,
                    recipe_json TEXT NOT NULL,
                    updated_at  REAL NOT NULL
                );

                CREATE TABLE playback_state (
                    media_id     INTEGER PRIMARY KEY REFERENCES media_items(id) ON DELETE CASCADE,
                    position_sec REAL NOT NULL DEFAULT 0,
                    audio_track  INTEGER,
                    sub_track    INTEGER,
                    updated_at   REAL NOT NULL
                );

                CREATE TABLE collections (
                    id         INTEGER PRIMARY KEY AUTOINCREMENT,
                    name       TEXT NOT NULL,
                    created_at REAL NOT NULL
                );

                CREATE TABLE collection_items (
                    collection_id INTEGER NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
                    media_id      INTEGER NOT NULL REFERENCES media_items(id) ON DELETE CASCADE,
                    added_at      REAL NOT NULL,
                    PRIMARY KEY (collection_id, media_id)
                );

                CREATE TABLE tags (
                    id   INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL UNIQUE COLLATE NOCASE
                );

                CREATE TABLE media_tags (
                    media_id INTEGER NOT NULL REFERENCES media_items(id) ON DELETE CASCADE,
                    tag_id   INTEGER NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
                    PRIMARY KEY (media_id, tag_id)
                );

                CREATE TABLE media_search_docs (
                    media_id      INTEGER PRIMARY KEY REFERENCES media_items(id) ON DELETE CASCADE,
                    file_name     TEXT NOT NULL DEFAULT '',
                    relative_path TEXT NOT NULL DEFAULT '',
                    camera_model  TEXT NOT NULL DEFAULT '',
                    lens_model    TEXT NOT NULL DEFAULT '',
                    tags_text     TEXT NOT NULL DEFAULT ''
                );

                CREATE VIRTUAL TABLE media_fts USING fts5(
                    file_name,
                    relative_path,
                    camera_model,
                    lens_model,
                    tags_text,
                    content='media_search_docs',
                    content_rowid='media_id',
                    tokenize='unicode61 remove_diacritics 2'
                );

                CREATE TRIGGER trg_media_search_ai AFTER INSERT ON media_search_docs BEGIN
                    INSERT INTO media_fts(rowid, file_name, relative_path, camera_model, lens_model, tags_text)
                    VALUES (new.media_id, new.file_name, new.relative_path, new.camera_model, new.lens_model, new.tags_text);
                END;

                CREATE TRIGGER trg_media_search_ad AFTER DELETE ON media_search_docs BEGIN
                    INSERT INTO media_fts(media_fts, rowid, file_name, relative_path, camera_model, lens_model, tags_text)
                    VALUES ('delete', old.media_id, old.file_name, old.relative_path, old.camera_model, old.lens_model, old.tags_text);
                END;

                CREATE TRIGGER trg_media_search_au AFTER UPDATE ON media_search_docs BEGIN
                    INSERT INTO media_fts(media_fts, rowid, file_name, relative_path, camera_model, lens_model, tags_text)
                    VALUES ('delete', old.media_id, old.file_name, old.relative_path, old.camera_model, old.lens_model, old.tags_text);
                    INSERT INTO media_fts(rowid, file_name, relative_path, camera_model, lens_model, tags_text)
                    VALUES (new.media_id, new.file_name, new.relative_path, new.camera_model, new.lens_model, new.tags_text);
                END;

                INSERT INTO media_fts(media_fts) VALUES('rebuild');
            """)
        }

        migrator.registerMigration("v2_hidden_and_recently_deleted") { db in
            try db.execute(sql: """
                ALTER TABLE media_items ADD COLUMN deleted_at REAL;
                ALTER TABLE media_items ADD COLUMN hidden_at REAL;
                CREATE INDEX idx_media_items_deleted ON media_items(deleted_at);
                CREATE INDEX idx_media_items_hidden ON media_items(hidden_at);
            """)
        }

        migrator.registerMigration("v3_photo_review") { db in
            try db.execute(sql: """
                CREATE TABLE review_flags (
                    media_id INTEGER PRIMARY KEY REFERENCES media_items(id) ON DELETE CASCADE,
                    flag TEXT NOT NULL CHECK(flag IN ('pick','reject'))
                );
                CREATE TABLE recipe_versions (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    media_id INTEGER NOT NULL REFERENCES media_items(id) ON DELETE CASCADE,
                    name TEXT NOT NULL COLLATE NOCASE,
                    recipe_json TEXT NOT NULL,
                    UNIQUE(media_id, name)
                );
            """)
        }
        migrator.registerMigration("v4_discovery") { db in
            try db.execute(sql: """
                CREATE TABLE discovery(
                    id INTEGER PRIMARY KEY REFERENCES media_items(id) ON DELETE CASCADE,
                    fingerprint INTEGER, pair TEXT
                );
                CREATE INDEX discovery_pair ON discovery(pair) WHERE pair IS NOT NULL;
                CREATE VIRTUAL TABLE discovery_fts USING fts5(words, labels);
                CREATE TRIGGER drop_words AFTER DELETE ON discovery BEGIN
                    DELETE FROM discovery_fts WHERE rowid=old.id;
                END;
                CREATE TRIGGER invalidate_discovery AFTER UPDATE ON media_items
                WHEN new.hidden_at IS NOT NULL OR new.deleted_at IS NOT NULL OR new.missing_at IS NOT NULL
                    OR new.file_size != old.file_size OR new.modified_at IS NOT old.modified_at
                    OR new.file_resource_id_hash IS NOT old.file_resource_id_hash OR new.canonical_path != old.canonical_path
                BEGIN DELETE FROM discovery WHERE id=new.id; END;
                CREATE TABLE pending_rename(
                    id INTEGER PRIMARY KEY REFERENCES media_items(id) ON DELETE RESTRICT,
                    source TEXT NOT NULL, destination TEXT NOT NULL, identity BLOB NOT NULL
                );
                """)
        }

        migrator.registerMigration("v5_removed_items") { db in
            try db.execute(sql: """
                CREATE TABLE removed_items (
                    volume_uuid   TEXT NOT NULL,
                    relative_path TEXT NOT NULL,
                    folder_id     INTEGER NOT NULL REFERENCES indexed_folders(id) ON DELETE CASCADE,
                    removed_at    REAL NOT NULL,
                    PRIMARY KEY (volume_uuid, relative_path)
                );
            """)
        }

        return migrator
    }

    // MARK: - Indexed Folders & Nested Folder Reassignment

    /// Adds a new indexed folder root inside a single write transaction, automatically
    /// linking `parent_folder_id`, re-parenting descendant roots, and reassigning deeper `media_items`.
    @discardableResult
    public func addIndexedFolder(_ folder: IndexedFolderRecord) throws -> IndexedFolderRecord {
        let normalizedRoot = normalize(folder.relativeRootPath)

        return try wrap("add indexed folder") {
            try writer.write { db in
                // Reject duplicate (volume_uuid, relative_root_path)
                let existingCount = try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM indexed_folders WHERE volume_uuid = ? AND relative_root_path = ?",
                    arguments: [folder.volumeUUID, normalizedRoot]
                ) ?? 0
                if existingCount > 0 {
                    throw AuroraError.invalidInput(reason: "Folder already indexed on this volume: \(normalizedRoot)")
                }

                // Fetch all existing roots on the same volume
                let allOnVolume = try Row.fetchAll(
                    db,
                    sql: "SELECT id, relative_root_path, parent_folder_id FROM indexed_folders WHERE volume_uuid = ?",
                    arguments: [folder.volumeUUID]
                )

                // Find deepest ancestor P where normalizedRoot starts with P + "/"
                var deepestParentID: Int64?
                var deepestParentLength = -1
                for row in allOnVolume {
                    let candidateID: Int64 = row["id"]
                    let candidatePath: String = row["relative_root_path"]
                    if isStrictAncestor(candidatePath, of: normalizedRoot), candidatePath.count > deepestParentLength {
                        deepestParentID = candidateID
                        deepestParentLength = candidatePath.count
                    }
                }

                try db.execute(
                    sql: """
                        INSERT INTO indexed_folders (
                            volume_uuid, is_synthetic_volume_id, relative_root_path,
                            canonical_path, bookmark_data, is_online, parent_folder_id,
                            last_completed_scan_id, last_indexed_at
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        folder.volumeUUID,
                        folder.isSyntheticVolumeID ? 1 : 0,
                        normalizedRoot,
                        folder.canonicalPath,
                        folder.bookmarkData,
                        folder.isOnline ? 1 : 0,
                        deepestParentID,
                        folder.lastCompletedScanID,
                        folder.lastIndexedAt?.timeIntervalSince1970,
                    ]
                )
                let newFolderID = db.lastInsertedRowID

                // Re-parent existing descendant roots C whose current parent is shallower than newFolder
                for row in allOnVolume {
                    let childID: Int64 = row["id"]
                    let childPath: String = row["relative_root_path"]
                    let currentParentID: Int64? = row["parent_folder_id"]

                    guard isStrictAncestor(normalizedRoot, of: childPath) else { continue }
                    let shouldReparent: Bool
                    if let currentParentID {
                        let parentPath = allOnVolume.first { ($0["id"] as Int64) == currentParentID }?["relative_root_path"] as? String ?? ""
                        shouldReparent = normalizedRoot.count > parentPath.count
                    } else {
                        shouldReparent = true
                    }
                    if shouldReparent {
                        try db.execute(
                            sql: "UPDATE indexed_folders SET parent_folder_id = ? WHERE id = ?",
                            arguments: [newFolderID, childID]
                        )
                    }
                }

                // Reassign media_items under normalizedRoot to newFolderID only if newFolder is deeper
                let folderLengths: [Int64: Int] = Dictionary(
                    uniqueKeysWithValues: allOnVolume.map { ($0["id"] as Int64, ($0["relative_root_path"] as String).count) }
                )
                let candidateMedia = try Row.fetchAll(
                    db,
                    sql: "SELECT id, folder_id, relative_path FROM media_items WHERE volume_uuid = ?",
                    arguments: [folder.volumeUUID]
                )
                for row in candidateMedia {
                    let mediaID: Int64 = row["id"]
                    let currentFolderID: Int64 = row["folder_id"]
                    let mediaPath: String = row["relative_path"]
                    guard isStrictAncestor(normalizedRoot, of: mediaPath) else { continue }
                    let currentLen = folderLengths[currentFolderID] ?? -1
                    if normalizedRoot.count > currentLen {
                        try db.execute(
                            sql: "UPDATE media_items SET folder_id = ? WHERE id = ?",
                            arguments: [newFolderID, mediaID]
                        )
                    }
                }

                return IndexedFolderRecord(
                    id: newFolderID,
                    volumeUUID: folder.volumeUUID,
                    isSyntheticVolumeID: folder.isSyntheticVolumeID,
                    relativeRootPath: normalizedRoot,
                    canonicalPath: folder.canonicalPath,
                    bookmarkData: folder.bookmarkData,
                    isOnline: folder.isOnline,
                    parentFolderID: deepestParentID,
                    lastCompletedScanID: folder.lastCompletedScanID,
                    lastIndexedAt: folder.lastIndexedAt
                )
            }
        }
    }

    /// Removes an indexed folder root:
    /// - If `parent_folder_id` exists, reassigns its direct media items and child roots upward to the parent (preserving all metadata).
    /// - If no ancestor exists, deletes owned `media_items` (cascading metadata/links) then removes the folder.
    public func removeIndexedFolder(id folderID: Int64) throws {
        try wrap("remove indexed folder") {
            try writer.write { db in
                guard let row = try Row.fetchOne(
                    db,
                    sql: "SELECT parent_folder_id FROM indexed_folders WHERE id = ?",
                    arguments: [folderID]
                ) else {
                    throw AuroraError.resourceUnavailable(description: "Indexed folder \(folderID) not found.")
                }

                let parentID: Int64? = row["parent_folder_id"]
                if let parentID {
                    try db.execute(
                        sql: "UPDATE media_items SET folder_id = ? WHERE folder_id = ?",
                        arguments: [parentID, folderID]
                    )
                    try db.execute(
                        sql: "UPDATE removed_items SET folder_id = ? WHERE folder_id = ?",
                        arguments: [parentID, folderID]
                    )
                    try db.execute(
                        sql: "UPDATE indexed_folders SET parent_folder_id = ? WHERE parent_folder_id = ?",
                        arguments: [parentID, folderID]
                    )
                } else {
                    try db.execute(
                        sql: "DELETE FROM media_items WHERE folder_id = ?",
                        arguments: [folderID]
                    )
                }

                try db.execute(
                    sql: "DELETE FROM indexed_folders WHERE id = ?",
                    arguments: [folderID]
                )
            }
        }
    }

    /// Attempts a raw DELETE on `indexed_folders` without reassigning children (used to verify `ON DELETE RESTRICT`).
    public func deleteFolderRowDirectly(id folderID: Int64) throws {
        try wrap("delete folder row directly") {
            try writer.write { db in
                try db.execute(sql: "DELETE FROM indexed_folders WHERE id = ?", arguments: [folderID])
            }
        }
    }

    public func fetchIndexedFolders() throws -> [IndexedFolderRecord] {
        try wrap("fetch indexed folders") {
            try writer.read { db in
                let rows = try Row.fetchAll(db, sql: "SELECT * FROM indexed_folders ORDER BY id ASC")
                return rows.map { row in
                    IndexedFolderRecord(
                        id: row["id"],
                        volumeUUID: row["volume_uuid"],
                        isSyntheticVolumeID: (row["is_synthetic_volume_id"] as Int) == 1,
                        relativeRootPath: row["relative_root_path"],
                        canonicalPath: row["canonical_path"],
                        bookmarkData: row["bookmark_data"],
                        isOnline: (row["is_online"] as Int) == 1,
                        parentFolderID: row["parent_folder_id"],
                        lastCompletedScanID: row["last_completed_scan_id"],
                        lastIndexedAt: (row["last_indexed_at"] as Double?).map(Date.init(timeIntervalSince1970:))
                    )
                }
            }
        }
    }

    public func updateFolderOnlineStatus(volumeUUID: String, isOnline: Bool) throws {
        try wrap("update folder online status") {
            try writer.write { db in
                try db.execute(
                    sql: "UPDATE indexed_folders SET is_online = ? WHERE volume_uuid = ?",
                    arguments: [isOnline ? 1 : 0, volumeUUID]
                )
            }
        }
    }

    public func updateFolderBookmark(id folderID: Int64, bookmarkData: Data) throws {
        try wrap("update folder bookmark") {
            try writer.write { db in
                try db.execute(
                    sql: "UPDATE indexed_folders SET bookmark_data = ? WHERE id = ?",
                    arguments: [bookmarkData, folderID]
                )
            }
        }
    }

    // MARK: - Media Items, Metadata, Collections & Tags

    @discardableResult
    public func upsertMediaItem(
        _ item: MediaItemRecord,
        cameraModel: String = "",
        lensModel: String = ""
    ) throws -> Int64 {
        let normalizedPath = normalize(item.relativePath)
        return try wrap("upsert media item") {
            try writer.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO media_items (
                            folder_id, volume_uuid, relative_path, canonical_path,
                            file_resource_id_blob, file_resource_id_hash, posix_inode,
                            file_name, extension, uti, media_type, file_size, content_hash,
                            captured_at, modified_at, added_at, last_opened_at,
                            last_seen_scan_id, missing_at, width, height, duration_sec,
                            is_favorite, rating
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(volume_uuid, relative_path) DO UPDATE SET
                            canonical_path = excluded.canonical_path,
                            file_resource_id_blob = excluded.file_resource_id_blob,
                            file_resource_id_hash = excluded.file_resource_id_hash,
                            posix_inode = excluded.posix_inode,
                            file_name = excluded.file_name,
                            extension = excluded.extension,
                            uti = excluded.uti,
                            file_size = excluded.file_size,
                            modified_at = excluded.modified_at,
                            last_seen_scan_id = excluded.last_seen_scan_id,
                            missing_at = NULL
                    """,
                    arguments: [
                        item.folderID,
                        item.volumeUUID,
                        normalizedPath,
                        item.canonicalPath,
                        item.fileResourceIDBlob,
                        item.fileResourceIDHash,
                        item.posixInode,
                        item.fileName,
                        item.fileExtension,
                        item.uti,
                        item.mediaType,
                        item.fileSize,
                        item.contentHash,
                        item.capturedAt?.timeIntervalSince1970,
                        item.modifiedAt?.timeIntervalSince1970,
                        item.addedAt.timeIntervalSince1970,
                        item.lastOpenedAt?.timeIntervalSince1970,
                        item.lastSeenScanID,
                        item.missingAt?.timeIntervalSince1970,
                        item.width,
                        item.height,
                        item.durationSec,
                        item.isFavorite ? 1 : 0,
                        item.rating,
                    ]
                )

                let mediaID = try Int64.fetchOne(
                    db,
                    sql: "SELECT id FROM media_items WHERE volume_uuid = ? AND relative_path = ?",
                    arguments: [item.volumeUUID, normalizedPath]
                ) ?? db.lastInsertedRowID

                let tagsText = try fetchTagsText(db: db, mediaID: mediaID)
                try db.execute(
                    sql: """
                        INSERT INTO media_search_docs (media_id, file_name, relative_path, camera_model, lens_model, tags_text)
                        VALUES (?, ?, ?, ?, ?, ?)
                        ON CONFLICT(media_id) DO UPDATE SET
                            file_name = excluded.file_name,
                            relative_path = excluded.relative_path,
                            camera_model = excluded.camera_model,
                            lens_model = excluded.lens_model,
                            tags_text = excluded.tags_text
                    """,
                    arguments: [mediaID, item.fileName, normalizedPath, cameraModel, lensModel, tagsText]
                )

                return mediaID
            }
        }
    }

    public func fetchMediaItem(id mediaID: Int64) throws -> MediaItemRecord? {
        try wrap("fetch media item") {
            try writer.read { db in
                guard let row = try Row.fetchOne(db, sql: "SELECT * FROM media_items WHERE id = ?", arguments: [mediaID]) else {
                    return nil
                }
                return decodeMediaItem(row)
            }
        }
    }

    public func deleteMediaItem(id mediaID: Int64) throws {
        try wrap("delete media item") {
            try writer.write { db in
                // Remember the removal, so the next folder scan does not add the file again.
                try db.execute(sql: """
                    INSERT OR REPLACE INTO removed_items (volume_uuid, relative_path, folder_id, removed_at)
                    SELECT volume_uuid, relative_path, folder_id, ? FROM media_items WHERE id = ?
                """, arguments: [Date().timeIntervalSince1970, mediaID])
                try db.execute(sql: "DELETE FROM media_items WHERE id = ?", arguments: [mediaID])
            }
        }
    }

    @discardableResult
    public func createCollection(name: String) throws -> Int64 {
        try wrap("create collection") {
            try writer.write { db in
                try db.execute(
                    sql: "INSERT INTO collections (name, created_at) VALUES (?, ?)",
                    arguments: [name, Date().timeIntervalSince1970]
                )
                return db.lastInsertedRowID
            }
        }
    }

    public func addMedia(_ mediaID: Int64, toCollection collectionID: Int64) throws {
        try wrap("add media to collection") {
            try writer.write { db in
                try db.execute(
                    sql: "INSERT OR IGNORE INTO collection_items (collection_id, media_id, added_at) VALUES (?, ?, ?)",
                    arguments: [collectionID, mediaID, Date().timeIntervalSince1970]
                )
            }
        }
    }

    public func deleteCollection(id collectionID: Int64) throws {
        try wrap("delete collection") {
            try writer.write { db in
                try db.execute(sql: "DELETE FROM collections WHERE id = ?", arguments: [collectionID])
            }
        }
    }

    public func addTag(_ tagName: String, toMedia mediaID: Int64) throws {
        try wrap("add tag to media") {
            try writer.write { db in
                try db.execute(sql: "INSERT OR IGNORE INTO tags (name) VALUES (?)", arguments: [tagName])
                guard let tagID = try Int64.fetchOne(db, sql: "SELECT id FROM tags WHERE name = ?", arguments: [tagName]) else {
                    return
                }
                try db.execute(
                    sql: "INSERT OR IGNORE INTO media_tags (media_id, tag_id) VALUES (?, ?)",
                    arguments: [mediaID, tagID]
                )
                let tagsText = try fetchTagsText(db: db, mediaID: mediaID)
                try db.execute(
                    sql: "UPDATE media_search_docs SET tags_text = ? WHERE media_id = ?",
                    arguments: [tagsText, mediaID]
                )
            }
        }
    }

    public func setReviewFlag(_ flag: ReviewFlag?, mediaID: Int64) throws {
        try writer.write { db in
            if let flag {
                try db.execute(sql: "INSERT INTO review_flags(media_id, flag) VALUES (?, ?) ON CONFLICT(media_id) DO UPDATE SET flag = excluded.flag",
                               arguments: [mediaID, flag.rawValue])
            } else {
                try db.execute(sql: "DELETE FROM review_flags WHERE media_id = ?", arguments: [mediaID])
            }
        }
    }

    public func reviewFlags() throws -> [Int64: ReviewFlag] {
        try writer.read { db in
            var result: [Int64: ReviewFlag] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT media_id, flag FROM review_flags") {
                let id: Int64 = row["media_id"]
                result[id] = ReviewFlag(rawValue: row["flag"])
            }
            return result
        }
    }

    public func saveVersion(_ recipe: EditRecipe, named name: String, mediaID: Int64) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 80 else {
            throw AuroraError.invalidInput(reason: "Enter a version name of 1–80 characters.")
        }
        let json = try recipe.encodedJSON()
        try writer.write { db in
            try db.execute(sql: "INSERT INTO recipe_versions(media_id, name, recipe_json) VALUES (?, ?, ?)",
                           arguments: [mediaID, title, json])
        }
    }

    public func versions(mediaID: Int64) throws -> [RecipeVersion] {
        try writer.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT id, name, recipe_json FROM recipe_versions WHERE media_id = ? ORDER BY id DESC", arguments: [mediaID])
            return try rows.map { row in
                guard let recipe = EditRecipe.decoded(from: row["recipe_json"]) else {
                    throw AuroraError.operationFailed(reason: "Unable to read a saved version.")
                }
                return RecipeVersion(id: row["id"], name: row["name"], recipe: recipe)
            }
        }
    }

    public func deleteVersion(id: Int64, mediaID: Int64) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM recipe_versions WHERE id = ? AND media_id = ?", arguments: [id, mediaID])
        }
    }

    public func upsertEditRecipe(mediaID: Int64, recipeJSON: String) throws {
        try wrap("upsert edit recipe") {
            try writer.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO edit_recipes (media_id, recipe_json, updated_at)
                        VALUES (?, ?, ?)
                        ON CONFLICT(media_id) DO UPDATE SET
                            recipe_json = excluded.recipe_json,
                            updated_at = excluded.updated_at
                    """,
                    arguments: [mediaID, recipeJSON, Date().timeIntervalSince1970]
                )
            }
        }
    }

    public func fetchEditRecipe(mediaID: Int64) throws -> String? {
        try wrap("fetch edit recipe") {
            try writer.read { db in
                try String.fetchOne(db, sql: "SELECT recipe_json FROM edit_recipes WHERE media_id = ?", arguments: [mediaID])
            }
        }
    }

    public func upsertPlaybackState(mediaID: Int64, positionSec: Double) throws {
        try wrap("upsert playback state") {
            try writer.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO playback_state (media_id, position_sec, updated_at)
                        VALUES (?, ?, ?)
                        ON CONFLICT(media_id) DO UPDATE SET
                            position_sec = excluded.position_sec,
                            updated_at = excluded.updated_at
                    """,
                    arguments: [mediaID, positionSec, Date().timeIntervalSince1970]
                )
            }
        }
    }

    public func fetchPlaybackPosition(mediaID: Int64) throws -> Double? {
        try wrap("fetch playback position") {
            try writer.read { db in
                try Double.fetchOne(db, sql: "SELECT position_sec FROM playback_state WHERE media_id = ?", arguments: [mediaID])
            }
        }
    }

    public func countCollectionLinks(mediaID: Int64) throws -> Int {
        try wrap("count collection links") {
            try writer.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM collection_items WHERE media_id = ?", arguments: [mediaID]) ?? 0
            }
        }
    }

    public func countTagLinks(mediaID: Int64) throws -> Int {
        try wrap("count tag links") {
            try writer.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM media_tags WHERE media_id = ?", arguments: [mediaID]) ?? 0
            }
        }
    }

    // MARK: - FTS5 Search & Recovery

    /// Searches `media_fts` and returns matching `media_id` values.
    public func searchMediaIDs(query: String) throws -> [Int64] {
        try wrap("search media_fts") {
            try writer.read { db in
                try Int64.fetchAll(
                    db,
                    sql: "SELECT rowid FROM media_fts WHERE media_fts MATCH ? ORDER BY rank",
                    arguments: [query]
                )
            }
        }
    }

    /// Runs `integrity-check` with `rank = 1` on `media_fts`, verifying both internal consistency
    /// and agreement with the external content table `media_search_docs`.
    /// Throws if the FTS5 index is corrupted or out of sync.
    public func checkSearchIndexIntegrity() throws {
        try wrap("verify FTS5 integrity-check") {
            try writer.write { db in
                try db.execute(sql: "INSERT INTO media_fts(media_fts, rank) VALUES('integrity-check', 1);")
            }
        }
    }

    /// Rebuilds and optimizes `media_fts` from `media_search_docs`.
    public func rebuildSearchIndex() throws {
        try wrap("rebuild media_fts index") {
            try writer.write { db in
                try db.execute(sql: "INSERT INTO media_fts(media_fts) VALUES('rebuild');")
                try db.execute(sql: "INSERT INTO media_fts(media_fts) VALUES('optimize');")
            }
        }
    }

    /// Deliberately inserts a desynchronized row directly into `media_fts` (for recovery unit tests only).
    internal func corruptSearchIndexForTesting(fakeRowID: Int64, fakeText: String) throws {
        try writer.write { db in
            try db.execute(
                sql: "INSERT INTO media_fts(rowid, file_name, relative_path, camera_model, lens_model, tags_text) VALUES (?, ?, '', '', '', '')",
                arguments: [fakeRowID, fakeText]
            )
        }
    }

    // MARK: - Index Runs & Safe Missing-File Reconciliation

    @discardableResult
    public func startIndexRun(folderID: Int64) throws -> Int64 {
        let now = Date().timeIntervalSince1970
        return try wrap("start index run") {
            try writer.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO index_runs (folder_id, status, started_at, updated_at)
                        VALUES (?, 'running', ?, ?)
                    """,
                    arguments: [folderID, now, now]
                )
                return db.lastInsertedRowID
            }
        }
    }

    public func finishIndexRun(
        id runID: Int64,
        status: IndexRunStatus,
        scanErrors: Int = 0,
        rootReadable: Bool = true,
        rootVolumeOnline: Bool = true,
        lastError: String? = nil
    ) throws {
        let now = Date().timeIntervalSince1970
        try wrap("finish index run") {
            try writer.write { db in
                try db.execute(
                    sql: """
                        UPDATE index_runs
                        SET status = ?, scan_errors = ?, root_readable = ?, root_volume_online = ?,
                            last_error = ?, updated_at = ?, finished_at = ?
                        WHERE id = ?
                    """,
                    arguments: [
                        status.rawValue,
                        scanErrors,
                        rootReadable ? 1 : 0,
                        rootVolumeOnline ? 1 : 0,
                        lastError,
                        now,
                        now,
                        runID,
                    ]
                )
            }
        }
    }

    /// Lightweight update marking unchanged media rows as seen in the current scan without rewriting metadata or FTS.
    public func markMediaItemsSeen(ids: [Int64], scanID: Int64) throws {
        guard !ids.isEmpty else { return }
        try wrap("mark media items seen") {
            try writer.write { db in
                let chunkSize = 500
                var start = 0
                while start < ids.count {
                    let end = min(start + chunkSize, ids.count)
                    let chunk = Array(ids[start..<end])
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                    var args: [DatabaseValueConvertible?] = [scanID]
                    args.append(contentsOf: chunk.map { $0 as DatabaseValueConvertible? })
                    try db.execute(
                        sql: "UPDATE media_items SET last_seen_scan_id = ?, missing_at = NULL WHERE id IN (\(placeholders))",
                        arguments: StatementArguments(args)
                    )
                    start = end
                }
            }
        }
    }

    /// Converts any `running` index runs left over from a crash or quit into `interrupted`.
    @discardableResult
    public func markInterruptedRuns() throws -> Int {
        let now = Date().timeIntervalSince1970
        return try wrap("mark interrupted runs") {
            try writer.write { db in
                try db.execute(
                    sql: "UPDATE index_runs SET status = 'interrupted', updated_at = ?, finished_at = ? WHERE status = 'running'",
                    arguments: [now, now]
                )
                return db.changesCount
            }
        }
    }

    /// Safely marks unvisited rows as missing ONLY if all four guardrails pass:
    /// `status == 'completed'`, `scan_errors == 0`, `root_volume_online == 1`, `root_readable == 1`.
    @discardableResult
    public func reconcileMissingFiles(folderID: Int64, scanID: Int64) throws -> Int {
        try wrap("reconcile missing files") {
            try writer.write { db in
                guard let run = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT status, scan_errors, root_volume_online, root_readable
                        FROM index_runs
                        WHERE id = ? AND folder_id = ?
                    """,
                    arguments: [scanID, folderID]
                ) else {
                    return 0
                }

                let status: String = run["status"]
                let scanErrors: Int = run["scan_errors"]
                let online: Int = run["root_volume_online"]
                let readable: Int = run["root_readable"]

                guard status == IndexRunStatus.completed.rawValue,
                      scanErrors == 0,
                      online == 1,
                      readable == 1
                else {
                    return 0
                }

                try db.execute(
                    sql: """
                        UPDATE media_items
                        SET missing_at = ?
                        WHERE folder_id = ?
                          AND missing_at IS NULL
                          AND (last_seen_scan_id IS NULL OR last_seen_scan_id != ?)
                    """,
                    arguments: [Date().timeIntervalSince1970, folderID, scanID]
                )
                let markedCount = db.changesCount

                try db.execute(
                    sql: "UPDATE index_runs SET missing_marked_count = ? WHERE id = ?",
                    arguments: [markedCount, scanID]
                )
                try db.execute(
                    sql: "UPDATE indexed_folders SET last_completed_scan_id = ?, last_indexed_at = ? WHERE id = ?",
                    arguments: [scanID, Date().timeIntervalSince1970, folderID]
                )
                return markedCount
            }
        }
    }

    // MARK: - Phase 4 Library Queries, Batch Upsert & Rename Reconciliation

    /// Fetches indexed media items filtered by folder, media type, favorite status, and missing state.
    public func fetchMediaItems(
        folderID: Int64? = nil,
        mediaType: String? = nil,
        favoritesOnly: Bool = false,
        includeMissing: Bool = false,
        sortBy: MediaSortOrder = .nameAsc
    ) throws -> [MediaItemRecord] {
        var clauses: [String] = []
        var arguments: [DatabaseValueConvertible?] = []

        if let folderID {
            clauses.append("folder_id = ?")
            arguments.append(folderID)
        }
        if let mediaType {
            clauses.append("media_type = ?")
            arguments.append(mediaType)
        }
        if favoritesOnly {
            clauses.append("is_favorite = 1")
        }
        if !includeMissing {
            clauses.append("missing_at IS NULL")
        }

        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let orderSQL: String
        switch sortBy {
        case .nameAsc:
            orderSQL = "ORDER BY file_name COLLATE NOCASE ASC"
        case .nameDesc:
            orderSQL = "ORDER BY file_name COLLATE NOCASE DESC"
        case .modifiedDesc:
            orderSQL = "ORDER BY COALESCE(modified_at, added_at) DESC, file_name COLLATE NOCASE ASC"
        case .modifiedAsc:
            orderSQL = "ORDER BY COALESCE(modified_at, added_at) ASC, file_name COLLATE NOCASE ASC"
        case .sizeDesc:
            orderSQL = "ORDER BY file_size DESC, file_name COLLATE NOCASE ASC"
        case .sizeAsc:
            orderSQL = "ORDER BY file_size ASC, file_name COLLATE NOCASE ASC"
        case .typeAsc:
            orderSQL = "ORDER BY media_type ASC, file_name COLLATE NOCASE ASC"
        }

        let sql = "SELECT * FROM media_items \(whereSQL) \(orderSQL)"
        return try wrap("fetch media items") {
            try writer.read { db in
                let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
                return rows.map(decodeMediaItem)
            }
        }
    }

    /// Fetches media items by their IDs, preserving the caller's ordering (e.g., FTS5 rank order).
    public func fetchMediaItems(ids: [Int64], includeMissing: Bool = false) throws -> [MediaItemRecord] {
        guard !ids.isEmpty else { return [] }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let missingClause = includeMissing ? "" : "AND missing_at IS NULL"
        let sql = "SELECT * FROM media_items WHERE id IN (\(placeholders)) \(missingClause)"
        return try wrap("fetch media items by IDs") {
            try writer.read { db in
                let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(ids))
                var byID: [Int64: MediaItemRecord] = [:]
                byID.reserveCapacity(rows.count)
                for row in rows {
                    let record = decodeMediaItem(row)
                    if let id = record.id {
                        byID[id] = record
                    }
                }
                return ids.compactMap { byID[$0] }
            }
        }
    }

    /// Returns aggregate counts for indexed items (active photos, videos, missing rows, and total bytes).
    public func countMediaItems(folderID: Int64? = nil, includeMissing: Bool = false) throws -> MediaLibraryCounts {
        var clauses: [String] = []
        var arguments: [DatabaseValueConvertible?] = []
        if let folderID {
            clauses.append("folder_id = ?")
            arguments.append(folderID)
        }
        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let activeFilter = includeMissing ? "1 = 1" : "missing_at IS NULL"

        let sql = """
            SELECT
                SUM(CASE WHEN media_type = 'photo' AND (\(activeFilter)) THEN 1 ELSE 0 END) AS photo_count,
                SUM(CASE WHEN media_type = 'video' AND (\(activeFilter)) THEN 1 ELSE 0 END) AS video_count,
                SUM(CASE WHEN missing_at IS NOT NULL THEN 1 ELSE 0 END) AS missing_count,
                SUM(CASE WHEN (\(activeFilter)) THEN file_size ELSE 0 END) AS total_bytes
            FROM media_items
            \(whereSQL)
        """
        return try wrap("count media items") {
            try writer.read { db in
                guard let row = try Row.fetchOne(db, sql: sql, arguments: StatementArguments(arguments)) else {
                    return MediaLibraryCounts()
                }
                return MediaLibraryCounts(
                    photos: row["photo_count"] ?? 0,
                    videos: row["video_count"] ?? 0,
                    missing: row["missing_count"] ?? 0,
                    totalBytes: row["total_bytes"] ?? 0
                )
            }
        }
    }

    /// Returns candidate rows matching `(volume_uuid, file_resource_id_hash)` for rename reconciliation.
    /// Callers MUST verify true identity equality with `FileResourceIDCodec.areEqual(lhsBlob:rhsBlob:)`.
    public func findRenameCandidates(volumeUUID: String, fileResourceIDHash: String) throws -> [MediaRenameCandidate] {
        try wrap("find rename candidates") {
            try writer.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, folder_id, file_resource_id_blob, relative_path
                        FROM media_items
                        WHERE volume_uuid = ?
                          AND file_resource_id_hash = ?
                          AND file_resource_id_blob IS NOT NULL
                    """,
                    arguments: [volumeUUID, fileResourceIDHash]
                )
                return rows.compactMap { row in
                    guard let blob: Data = row["file_resource_id_blob"] else { return nil }
                    return MediaRenameCandidate(
                        id: row["id"],
                        folderID: row["folder_id"],
                        fileResourceIDBlob: blob,
                        relativePath: row["relative_path"]
                    )
                }
            }
        }
    }

    /// Reconciles a renamed/moved file in place, updating path/name/size/timestamps while preserving
    /// `is_favorite`, `rating`, `collections`, `tags`, `edit_recipes`, and `playback_state`.
    public func reconcileRenamedMediaItem(
        id mediaID: Int64,
        folderID: Int64,
        newRelativePath: String,
        newCanonicalPath: String,
        newFileName: String,
        newExtension: String,
        uti: String?,
        modifiedAt: Date?,
        fileSize: Int64,
        width: Int? = nil,
        height: Int? = nil,
        scanID: Int64?
    ) throws {
        let normalizedPath = normalize(newRelativePath)
        try wrap("reconcile renamed media item") {
            try writer.write { db in
                try db.execute(
                    sql: """
                        UPDATE media_items
                        SET folder_id = ?,
                            relative_path = ?,
                            canonical_path = ?,
                            file_name = ?,
                            extension = ?,
                            uti = COALESCE(?, uti),
                            modified_at = ?,
                            file_size = ?,
                            width = COALESCE(?, width),
                            height = COALESCE(?, height),
                            last_seen_scan_id = ?,
                            missing_at = NULL
                        WHERE id = ?
                    """,
                    arguments: [
                        folderID,
                        normalizedPath,
                        newCanonicalPath,
                        newFileName,
                        newExtension,
                        uti,
                        modifiedAt?.timeIntervalSince1970,
                        fileSize,
                        width,
                        height,
                        scanID,
                        mediaID,
                    ]
                )

                let tagsText = try fetchTagsText(db: db, mediaID: mediaID)
                try db.execute(
                    sql: """
                        UPDATE media_search_docs
                        SET file_name = ?,
                            relative_path = ?,
                            tags_text = ?
                        WHERE media_id = ?
                    """,
                    arguments: [newFileName, normalizedPath, tagsText, mediaID]
                )
                try db.execute(sql: "DELETE FROM pending_rename WHERE id=? AND destination=?", arguments: [mediaID, newCanonicalPath])
            }
        }
    }

    /// Upserts a batch of media items inside a single SQLite write transaction for high-throughput scans.
    @discardableResult
    public func batchUpsertMediaItems(
        _ items: [(item: MediaItemRecord, cameraModel: String, lensModel: String)]
    ) throws -> (added: Int, updated: Int) {
        guard !items.isEmpty else { return (0, 0) }
        return try wrap("batch upsert media items") {
            try writer.write { db in
                var added = 0
                var updated = 0

                for entry in items {
                    let item = entry.item
                    let normalizedPath = normalize(item.relativePath)

                    let wasRemoved = try Bool.fetchOne(
                        db,
                        sql: "SELECT EXISTS(SELECT 1 FROM removed_items WHERE volume_uuid = ? AND relative_path = ?)",
                        arguments: [item.volumeUUID, normalizedPath]
                    ) ?? false
                    if wasRemoved { continue }

                    let existingID = try Int64.fetchOne(
                        db,
                        sql: "SELECT id FROM media_items WHERE volume_uuid = ? AND relative_path = ?",
                        arguments: [item.volumeUUID, normalizedPath]
                    )

                    if existingID == nil {
                        added += 1
                    } else {
                        updated += 1
                    }

                    try db.execute(
                        sql: """
                            INSERT INTO media_items (
                                folder_id, volume_uuid, relative_path, canonical_path,
                                file_resource_id_blob, file_resource_id_hash, posix_inode,
                                file_name, extension, uti, media_type, file_size, content_hash,
                                captured_at, modified_at, added_at, last_opened_at,
                                last_seen_scan_id, missing_at, width, height, duration_sec,
                                is_favorite, rating
                            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                            ON CONFLICT(volume_uuid, relative_path) DO UPDATE SET
                                folder_id = excluded.folder_id,
                                canonical_path = excluded.canonical_path,
                                file_resource_id_blob = COALESCE(excluded.file_resource_id_blob, media_items.file_resource_id_blob),
                                file_resource_id_hash = COALESCE(excluded.file_resource_id_hash, media_items.file_resource_id_hash),
                                posix_inode = COALESCE(excluded.posix_inode, media_items.posix_inode),
                                file_name = excluded.file_name,
                                extension = excluded.extension,
                                uti = COALESCE(excluded.uti, media_items.uti),
                                media_type = excluded.media_type,
                                file_size = excluded.file_size,
                                modified_at = excluded.modified_at,
                                last_seen_scan_id = excluded.last_seen_scan_id,
                                width = COALESCE(excluded.width, media_items.width),
                                height = COALESCE(excluded.height, media_items.height),
                                duration_sec = COALESCE(excluded.duration_sec, media_items.duration_sec),
                                missing_at = NULL
                        """,
                        arguments: [
                            item.folderID,
                            item.volumeUUID,
                            normalizedPath,
                            item.canonicalPath,
                            item.fileResourceIDBlob,
                            item.fileResourceIDHash,
                            item.posixInode,
                            item.fileName,
                            item.fileExtension,
                            item.uti,
                            item.mediaType,
                            item.fileSize,
                            item.contentHash,
                            item.capturedAt?.timeIntervalSince1970,
                            item.modifiedAt?.timeIntervalSince1970,
                            item.addedAt.timeIntervalSince1970,
                            item.lastOpenedAt?.timeIntervalSince1970,
                            item.lastSeenScanID,
                            item.missingAt?.timeIntervalSince1970,
                            item.width,
                            item.height,
                            item.durationSec,
                            item.isFavorite ? 1 : 0,
                            item.rating,
                        ]
                    )

                    let mediaID = existingID ?? db.lastInsertedRowID
                    let tagsText = try fetchTagsText(db: db, mediaID: mediaID)
                    try db.execute(
                        sql: """
                            INSERT INTO media_search_docs (media_id, file_name, relative_path, camera_model, lens_model, tags_text)
                            VALUES (?, ?, ?, ?, ?, ?)
                            ON CONFLICT(media_id) DO UPDATE SET
                                file_name = excluded.file_name,
                                relative_path = excluded.relative_path,
                                camera_model = CASE WHEN excluded.camera_model != '' THEN excluded.camera_model ELSE media_search_docs.camera_model END,
                                lens_model = CASE WHEN excluded.lens_model != '' THEN excluded.lens_model ELSE media_search_docs.lens_model END,
                                tags_text = excluded.tags_text
                        """,
                        arguments: [mediaID, item.fileName, normalizedPath, entry.cameraModel, entry.lensModel, tagsText]
                    )
                }

                return (added, updated)
            }
        }
    }

    /// Updates live scan progress counters on an active `index_runs` row.
    public func updateIndexRunCounts(id runID: Int64, scannedCount: Int, addedCount: Int, updatedCount: Int) throws {
        try wrap("update index run counts") {
            try writer.write { db in
                try db.execute(
                    sql: """
                        UPDATE index_runs
                        SET scanned_count = ?, added_count = ?, updated_count = ?, updated_at = ?
                        WHERE id = ?
                    """,
                    arguments: [scannedCount, addedCount, updatedCount, Date().timeIntervalSince1970, runID]
                )
            }
        }
    }

    /// Fetches recent index runs for a folder (newest first).
    public func fetchIndexRuns(folderID: Int64, limit: Int = 20) throws -> [IndexRunRecord] {
        try wrap("fetch index runs") {
            try writer.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: "SELECT * FROM index_runs WHERE folder_id = ? ORDER BY id DESC LIMIT ?",
                    arguments: [folderID, max(1, limit)]
                )
                return rows.map { row in
                    let statusRaw: String = row["status"]
                    return IndexRunRecord(
                        id: row["id"],
                        folderID: row["folder_id"],
                        status: IndexRunStatus(rawValue: statusRaw) ?? .failed,
                        scanErrors: row["scan_errors"],
                        rootReadable: (row["root_readable"] as Int) == 1,
                        rootVolumeOnline: (row["root_volume_online"] as Int) == 1,
                        scannedCount: row["scanned_count"],
                        addedCount: row["added_count"],
                        updatedCount: row["updated_count"],
                        missingMarkedCount: row["missing_marked_count"],
                        lastError: row["last_error"],
                        startedAt: Date(timeIntervalSince1970: row["started_at"]),
                        updatedAt: Date(timeIntervalSince1970: row["updated_at"]),
                        finishedAt: (row["finished_at"] as Double?).map(Date.init(timeIntervalSince1970:))
                    )
                }
            }
        }
    }

    /// Permanently removes rows marked missing for a folder (explicit user cleanup action).
    @discardableResult
    public func deleteMissingMediaItems(folderID: Int64) throws -> Int {
        try wrap("delete missing media items") {
            try writer.write { db in
                try db.execute(
                    sql: "DELETE FROM media_items WHERE folder_id = ? AND missing_at IS NOT NULL",
                    arguments: [folderID]
                )
                return db.changesCount
            }
        }
    }

    /// Updates the persisted favorite flag for a media item.
    public func setFavorite(mediaID: Int64, isFavorite: Bool) throws {
        try wrap("set favorite flag") {
            try writer.write { db in
                try db.execute(
                    sql: "UPDATE media_items SET is_favorite = ? WHERE id = ?",
                    arguments: [isFavorite ? 1 : 0, mediaID]
                )
            }
        }
    }

    /// Updates the persisted star rating (0...5) for a media item.
    public func setRating(mediaID: Int64, rating: Int) throws {
        let clamped = min(max(rating, 0), 5)
        try wrap("set rating") {
            try writer.write { db in
                try db.execute(
                    sql: "UPDATE media_items SET rating = ? WHERE id = ?",
                    arguments: [clamped, mediaID]
                )
            }
        }
    }

    /// Updates the persisted last-opened timestamp for a media item.
    public func setLastOpened(mediaID: Int64, date: Date = Date()) throws {
        try wrap("set last opened timestamp") {
            try writer.write { db in
                try db.execute(
                    sql: "UPDATE media_items SET last_opened_at = ? WHERE id = ?",
                    arguments: [date.timeIntervalSince1970, mediaID]
                )
            }
        }
    }

    /// Soft-deletes or restores a media item in AURORA's internal Recently Deleted section.
    /// When moving to Recently Deleted (`deletedAt != nil`), any `hidden_at` flag is cleared.
    public func setDeleted(mediaID: Int64, deletedAt: Date?) throws {
        try wrap("update deleted_at flag") {
            try writer.write { db in
                if let deletedAt {
                    try db.execute(
                        sql: "UPDATE media_items SET deleted_at = ?, hidden_at = NULL WHERE id = ?",
                        arguments: [deletedAt.timeIntervalSince1970, mediaID]
                    )
                } else {
                    try db.execute(
                        sql: "UPDATE media_items SET deleted_at = NULL WHERE id = ?",
                        arguments: [mediaID]
                    )
                }
            }
        }
    }

    /// Moves or restores a media item in AURORA's password-protected Hidden section.
    /// When hiding (`hiddenAt != nil`), any `deleted_at` flag is cleared.
    public func setHidden(mediaID: Int64, hiddenAt: Date?) throws {
        try wrap("update hidden_at flag") {
            try writer.write { db in
                if let hiddenAt {
                    try db.execute(
                        sql: "UPDATE media_items SET hidden_at = ?, deleted_at = NULL WHERE id = ?",
                        arguments: [hiddenAt.timeIntervalSince1970, mediaID]
                    )
                } else {
                    try db.execute(
                        sql: "UPDATE media_items SET hidden_at = NULL WHERE id = ?",
                        arguments: [mediaID]
                    )
                }
            }
        }
    }

    /// Converts arbitrary user search text into a safe FTS5 prefix query and returns matching `media_id` values.
    public func searchMediaIDsSafe(query rawQuery: String) throws -> [Int64] {
        let tokens = rawQuery
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }
        let ftsQuery = tokens.map { "\"\($0)\"*" }.joined(separator: " ")
        let metadata = try searchMediaIDs(query: ftsQuery)
        let extra = try writer.read { db in
            try Int64.fetchAll(db, sql: "SELECT rowid FROM discovery_fts WHERE discovery_fts MATCH ? ORDER BY rank", arguments: [ftsQuery])
        }
        let seen = Set(metadata)
        return metadata + extra.filter { !seen.contains($0) }
    }

    // MARK: - Phase 5: Collections, Tags, Edit Recipes & Safe Rename Sync

    public func fetchCollections() throws -> [CollectionRecord] {
        try wrap("fetch collections") {
            try writer.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT c.id, c.name, c.created_at,
                               COUNT(CASE WHEN m.missing_at IS NULL THEN ci.media_id ELSE NULL END) AS item_count
                        FROM collections c
                        LEFT JOIN collection_items ci ON ci.collection_id = c.id
                        LEFT JOIN media_items m ON m.id = ci.media_id
                        GROUP BY c.id
                        ORDER BY c.name COLLATE NOCASE ASC
                    """
                )
                return rows.map { row in
                    CollectionRecord(
                        id: row["id"],
                        name: row["name"],
                        createdAt: Date(timeIntervalSince1970: row["created_at"]),
                        itemCount: row["item_count"] ?? 0
                    )
                }
            }
        }
    }

    public func renameCollection(id collectionID: Int64, name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AuroraError.invalidInput(reason: "Collection name cannot be empty.")
        }
        try wrap("rename collection") {
            try writer.write { db in
                try db.execute(
                    sql: "UPDATE collections SET name = ? WHERE id = ?",
                    arguments: [trimmed, collectionID]
                )
            }
        }
    }

    public func removeMedia(_ mediaID: Int64, fromCollection collectionID: Int64) throws {
        try wrap("remove media from collection") {
            try writer.write { db in
                try db.execute(
                    sql: "DELETE FROM collection_items WHERE collection_id = ? AND media_id = ?",
                    arguments: [collectionID, mediaID]
                )
            }
        }
    }

    public func fetchMediaIDs(inCollection collectionID: Int64) throws -> [Int64] {
        try wrap("fetch media IDs in collection") {
            try writer.read { db in
                try Int64.fetchAll(
                    db,
                    sql: """
                        SELECT ci.media_id
                        FROM collection_items ci
                        JOIN media_items m ON m.id = ci.media_id
                        WHERE ci.collection_id = ? AND m.missing_at IS NULL
                        ORDER BY ci.added_at DESC
                    """,
                    arguments: [collectionID]
                )
            }
        }
    }

    public func fetchCollectionIDs(forMedia mediaID: Int64) throws -> [Int64] {
        try wrap("fetch collection IDs for media") {
            try writer.read { db in
                try Int64.fetchAll(
                    db,
                    sql: "SELECT collection_id FROM collection_items WHERE media_id = ?",
                    arguments: [mediaID]
                )
            }
        }
    }

    public func fetchTags() throws -> [TagRecord] {
        try wrap("fetch tags") {
            try writer.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT t.id, t.name,
                               COUNT(CASE WHEN m.missing_at IS NULL THEN mt.media_id ELSE NULL END) AS usage_count
                        FROM tags t
                        LEFT JOIN media_tags mt ON mt.tag_id = t.id
                        LEFT JOIN media_items m ON m.id = mt.media_id
                        GROUP BY t.id
                        ORDER BY t.name COLLATE NOCASE ASC
                    """
                )
                return rows.map { row in
                    TagRecord(
                        id: row["id"],
                        name: row["name"],
                        usageCount: row["usage_count"] ?? 0
                    )
                }
            }
        }
    }

    public func fetchTags(forMedia mediaID: Int64) throws -> [String] {
        try wrap("fetch tags for media") {
            try writer.read { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT t.name
                        FROM tags t
                        JOIN media_tags mt ON mt.tag_id = t.id
                        WHERE mt.media_id = ?
                        ORDER BY t.name COLLATE NOCASE ASC
                    """,
                    arguments: [mediaID]
                )
            }
        }
    }

    public func removeTag(_ tagName: String, fromMedia mediaID: Int64) throws {
        try wrap("remove tag from media") {
            try writer.write { db in
                guard let tagID = try Int64.fetchOne(
                    db,
                    sql: "SELECT id FROM tags WHERE name = ?",
                    arguments: [tagName]
                ) else {
                    return
                }
                try db.execute(
                    sql: "DELETE FROM media_tags WHERE media_id = ? AND tag_id = ?",
                    arguments: [mediaID, tagID]
                )
                let tagsText = try fetchTagsText(db: db, mediaID: mediaID)
                try db.execute(
                    sql: "UPDATE media_search_docs SET tags_text = ? WHERE media_id = ?",
                    arguments: [tagsText, mediaID]
                )
            }
        }
    }

    public func deleteTag(id tagID: Int64) throws {
        try wrap("delete tag") {
            try writer.write { db in
                let affectedMediaIDs = try Int64.fetchAll(
                    db,
                    sql: "SELECT media_id FROM media_tags WHERE tag_id = ?",
                    arguments: [tagID]
                )
                try db.execute(sql: "DELETE FROM tags WHERE id = ?", arguments: [tagID])
                for mediaID in affectedMediaIDs {
                    let tagsText = try fetchTagsText(db: db, mediaID: mediaID)
                    try db.execute(
                        sql: "UPDATE media_search_docs SET tags_text = ? WHERE media_id = ?",
                        arguments: [tagsText, mediaID]
                    )
                }
            }
        }
    }

    public func fetchMediaIDs(withTag tagName: String) throws -> [Int64] {
        try wrap("fetch media IDs with tag") {
            try writer.read { db in
                try Int64.fetchAll(
                    db,
                    sql: """
                        SELECT mt.media_id
                        FROM media_tags mt
                        JOIN tags t ON t.id = mt.tag_id
                        JOIN media_items m ON m.id = mt.media_id
                        WHERE t.name = ? COLLATE NOCASE AND m.missing_at IS NULL
                    """,
                    arguments: [tagName]
                )
            }
        }
    }

    public func deleteEditRecipe(mediaID: Int64) throws {
        try wrap("delete edit recipe") {
            try writer.write { db in
                try db.execute(sql: "DELETE FROM edit_recipes WHERE media_id = ?", arguments: [mediaID])
            }
        }
    }

    public func updateMediaPathAfterRename(
        id mediaID: Int64,
        newRelativePath: String,
        newCanonicalPath: String,
        newFileName: String,
        newExtension: String
    ) throws {
        let normalizedPath = normalize(newRelativePath)
        try wrap("update media path after rename") {
            try writer.write { db in
                try db.execute(
                    sql: """
                        UPDATE media_items
                        SET relative_path = ?,
                            canonical_path = ?,
                            file_name = ?,
                            extension = ?,
                            missing_at = NULL
                        WHERE id = ?
                    """,
                    arguments: [normalizedPath, newCanonicalPath, newFileName, newExtension, mediaID]
                )
                guard db.changesCount == 1 else {
                    throw AuroraError.operationFailed(reason: "The item is no longer in this catalog.")
                }
                let tagsText = try fetchTagsText(db: db, mediaID: mediaID)
                try db.execute(
                    sql: "UPDATE media_search_docs SET file_name = ?, relative_path = ?, tags_text = ? WHERE media_id = ?",
                    arguments: [newFileName, normalizedPath, tagsText, mediaID]
                )
                try db.execute(sql: "DELETE FROM pending_rename WHERE id=? AND destination=?", arguments: [mediaID, newCanonicalPath])
            }
        }
    }

    // MARK: - Helpers

    private func normalize(_ rawPath: String) -> String {
        rawPath
            .precomposedStringWithCanonicalMapping
            .split(separator: "/", omittingEmptySubsequences: true)
            .joined(separator: "/")
    }

    private func isStrictAncestor(_ ancestor: String, of descendant: String) -> Bool {
        if ancestor.isEmpty {
            return !descendant.isEmpty
        }
        return descendant.hasPrefix(ancestor + "/")
    }

    private func fetchTagsText(db: Database, mediaID: Int64) throws -> String {
        let names = try String.fetchAll(
            db,
            sql: """
                SELECT t.name
                FROM tags t
                JOIN media_tags mt ON mt.tag_id = t.id
                WHERE mt.media_id = ?
                ORDER BY t.name COLLATE NOCASE
            """,
            arguments: [mediaID]
        )
        return names.joined(separator: " ")
    }

    private func decodeMediaItem(_ row: Row) -> MediaItemRecord {
        MediaItemRecord(
            id: row["id"],
            folderID: row["folder_id"],
            volumeUUID: row["volume_uuid"],
            relativePath: row["relative_path"],
            canonicalPath: row["canonical_path"],
            fileResourceIDBlob: row["file_resource_id_blob"],
            fileResourceIDHash: row["file_resource_id_hash"],
            posixInode: row["posix_inode"],
            fileName: row["file_name"],
            fileExtension: row["extension"],
            uti: row["uti"],
            mediaType: row["media_type"],
            fileSize: row["file_size"],
            contentHash: row["content_hash"],
            capturedAt: (row["captured_at"] as Double?).map(Date.init(timeIntervalSince1970:)),
            modifiedAt: (row["modified_at"] as Double?).map(Date.init(timeIntervalSince1970:)),
            addedAt: Date(timeIntervalSince1970: row["added_at"]),
            lastOpenedAt: (row["last_opened_at"] as Double?).map(Date.init(timeIntervalSince1970:)),
            lastSeenScanID: row["last_seen_scan_id"],
            missingAt: (row["missing_at"] as Double?).map(Date.init(timeIntervalSince1970:)),
            width: row["width"],
            height: row["height"],
            durationSec: row["duration_sec"],
            isFavorite: (row["is_favorite"] as Int) == 1,
            rating: row["rating"],
            deletedAt: (row["deleted_at"] as Double?).map(Date.init(timeIntervalSince1970:)),
            hiddenAt: (row["hidden_at"] as Double?).map(Date.init(timeIntervalSince1970:))
        )
    }

    private func wrap<T>(_ action: String, _ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as AuroraError {
            throw error
        } catch {
            AuroraLogger.database.error("Database failed to \(action, privacy: .private): \(error.localizedDescription, privacy: .private)")
            throw AuroraError.operationFailed(reason: "Failed to \(action): \(error.localizedDescription)")
        }
    }
}

extension AuroraDatabase {
    public struct Candidate: Sendable {
        public let id: Int64
        public let path: String
        public let photo: Bool
        let modified: Double?
        let size: Int64
    }

    // Return only paths; a common label can match more rows than SQLite's bind limit.
    public func matchingPaths(_ query: String) throws -> [String] {
        let ids = try searchMediaIDsSafe(query: query)
        return try writer.read { db in
            var paths: [String] = []
            for offset in stride(from: 0, to: ids.count, by: 900) {
                let chunk = Array(ids[offset...].prefix(900))
                let slots = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                paths += try String.fetchAll(db, sql: "SELECT canonical_path FROM media_items WHERE id IN (\(slots))", arguments: StatementArguments(chunk))
            }
            return paths
        }
    }

    public func unprocessedMedia() throws -> [Candidate] {
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, canonical_path, media_type, modified_at, file_size FROM media_items
                WHERE hidden_at IS NULL AND deleted_at IS NULL AND missing_at IS NULL
                AND (media_type='photo' OR lower(extension)='mov') AND id NOT IN (SELECT id FROM discovery)
                """).map { row in
                    Candidate(id: row["id"], path: row["canonical_path"], photo: (row["media_type"] as String) == "photo",
                              modified: row["modified_at"], size: row["file_size"])
                }
        }
    }

    public func storeDiscovery(_ item: Candidate, words: String, labels: String, fingerprint: Int64?, pair: String?) throws {
        try writer.write { db in
            try db.execute(sql: """
                INSERT OR IGNORE INTO discovery(id,fingerprint,pair) SELECT id,?,? FROM media_items
                WHERE id=? AND canonical_path=? AND modified_at IS ? AND file_size=?
                AND hidden_at IS NULL AND deleted_at IS NULL AND missing_at IS NULL
                """, arguments: [fingerprint, pair, item.id, item.path, item.modified, item.size])
            if db.changesCount == 1 && item.photo {
                try db.execute(sql: "INSERT INTO discovery_fts(rowid,words,labels) VALUES(?,?,?)", arguments: [item.id, words, labels])
            }
        }
    }

    public func clearDiscovery() throws {
        try writer.write { db in try db.execute(sql: "DELETE FROM discovery") }
    }

    public func pairedMedia(_ id: Int64) throws -> Int64? {
        try writer.read { db in
            try Int64.fetchOne(db, sql: """
                SELECT b.id FROM discovery a JOIN discovery b ON b.pair=a.pair AND a.id<>b.id
                JOIN media_items x ON x.id=a.id JOIN media_items y ON y.id=b.id
                WHERE a.id=? AND x.media_type<>y.media_type AND x.folder_id=y.folder_id
                AND (SELECT count(*) FROM discovery WHERE pair=a.pair)=2
                """, arguments: [id])
        }
    }

    public func similarPhotos(_ id: Int64) throws -> [Int64] {
        try writer.read { db in
            guard let seed = try Int64.fetchOne(db, sql: "SELECT fingerprint FROM discovery WHERE id=?", arguments: [id]) else { return [] }
            let rows = try Row.fetchCursor(db, sql: "SELECT id,fingerprint FROM discovery WHERE fingerprint IS NOT NULL AND id<>?", arguments: [id])
            var best: [(id: Int64, distance: Int)] = []
            while let row = try rows.next() {
                let hash: Int64 = row["fingerprint"]
                let distance = (seed ^ hash).nonzeroBitCount
                if distance <= 9 {
                    best.append((row["id"], distance))
                    best.sort { $0.distance < $1.distance }
                    if best.count > 3 { best.removeLast() }
                }
            }
            return best.map { $0.id }
        }
    }
}

extension AuroraDatabase {
    public struct RenameIntent: Sendable {
        public let id: Int64
        public let source: String
        public let destination: String
        public let identity: Data
    }

    public func recordIntent(id: Int64, source: String, destination: String, identity: Data) throws {
        try writer.write { db in
            try db.execute(sql: "INSERT INTO pending_rename SELECT id, canonical_path, ?, ? FROM media_items WHERE id=? AND canonical_path=?", arguments: [destination, identity, id, source])
            guard db.changesCount == 1 else { throw AuroraError.operationFailed(reason: "Catalog changed before rename.") }
        }
    }

    public func pendingRenames() throws -> [RenameIntent] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM pending_rename").map {
                RenameIntent(id: $0["id"], source: $0["source"], destination: $0["destination"], identity: $0["identity"])
            }
        }
    }

    public func cancelIntent(id: Int64, path: String) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM pending_rename WHERE id=? AND ? IN (source,destination) AND EXISTS (SELECT 1 FROM media_items WHERE id=? AND canonical_path=?)", arguments: [id, path, id, path])
        }
    }
}
