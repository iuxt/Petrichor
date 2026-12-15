//
// DatabaseMigration.swift
//
// Database migration entry point for Petrichor using GRDB's migration system.
//
// The schema is fully defined in `DatabaseManager.setupDatabaseSchema` (DMSetup.swift)
// and represents the latest baseline. The single `v1_initial_schema` migration either
// creates that schema on a fresh database or treats an existing database as already
// baseline (every released database has been carried to the current schema by the
// historical v2..v16 migrations, which were squashed here).
//

import Foundation
import GRDB

/// Registers database migrations using GRDB's built-in migration system
enum DatabaseMigrator {
    /// Creates and configures the database migrator with all migrations
    static func setupMigrator() -> GRDB.DatabaseMigrator {
        var migrator = GRDB.DatabaseMigrator()

        // MARK: - Baseline Schema
        migrator.registerMigration("v1_initial_schema") { db in
            // Fresh database — build the current schema from the static setup methods.
            // Existing databases are already at baseline (legacy v2..v16 migrations were
            // applied in prior releases and have been squashed into setupDatabaseSchema).
            let tablesExist = try db.tableExists("tracks")
                || db.tableExists("folders")
                || db.tableExists("artists")

            if !tablesExist {
                try DatabaseManager.setupDatabaseSchema(in: db)
            } else {
                Logger.info("Existing database detected, marking as v1 baseline")
            }
        }

        // MARK: - Future Migrations
        // Add new migrations here as: migrator.registerMigration("v2_description") { db in ... }

        // Repairs databases that predate `shasum_hash` on `folders`. The column was
        // originally added by a legacy v2 migration that was squashed into v1 baseline,
        // but `createFoldersTable` did not declare it, so existing installs (and fresh
        // installs created by the squashed code) lack it while the `Folder` model writes
        // it unconditionally — see `LMFolders.addFolder` INSERT failures.
        migrator.registerMigration("v17_add_folders_shasum_hash") { db in
            let columnExists = try db.columns(in: "folders").contains { $0.name == "shasum_hash" }
            if !columnExists {
                try db.alter(table: "folders") { t in
                    t.add(column: "shasum_hash", .text)
                }
                Logger.info("Added shasum_hash column to folders table")
            }
        }

        // Switches the FTS5 index from the default unicode61 tokenizer to trigram.
        // unicode61 does not segment CJK runs, so "编号89757" is indexed as a single
        // token and substring queries like "89757" or "简单" can never match. trigram
        // indexes all 3-character substrings, so any ≥3-char query matches anywhere
        // in any indexed column. Queries with tokens shorter than 3 characters fall
        // back to LIKE in `DMSearchQueries`.
        migrator.registerMigration("v18_fts_trigram_tokenizer") { db in
            let tableSQL = try String.fetchOne(
                db,
                sql: "SELECT sql FROM sqlite_master WHERE type='table' AND name='tracks_fts'"
            ) ?? ""

            guard !tableSQL.contains("trigram") else { return }

            try db.execute(sql: "DROP TRIGGER IF EXISTS tracks_fts_insert")
            try db.execute(sql: "DROP TRIGGER IF EXISTS tracks_fts_update")
            try db.execute(sql: "DROP TRIGGER IF EXISTS tracks_fts_delete")
            try db.drop(table: "tracks_fts")

            try DatabaseManager.createFTSTable(in: db)
            Logger.info("Rebuilt tracks_fts with trigram tokenizer")
        }

        migrator.registerMigration("v19_cue_segments") { db in
            if try !db.columns(in: "tracks").contains(where: { $0.name == "cue_segment" }) {
                try db.alter(table: "tracks") { t in t.add(column: "cue_segment", .text) }
            }
            // CUE files now participate in scanning and folder hashes.
            try db.execute(sql: "UPDATE folders SET shasum_hash = NULL")
        }

        // Older indexes included display placeholders such as "Unknown Composer",
        // causing ordinary substring searches (e.g. "know") to match unrelated tracks.
        migrator.registerMigration("v20_fts_exclude_unknown_metadata") { db in
            try DatabaseManager.rebuildFTSSearchIndex(in: db)
        }

        migrator.registerMigration("v21_library_lookup_indices") { db in
            // New databases already have the column and the current indices.
            guard try !db.columns(in: "tracks").contains(where: { $0.name == "duplicate_key" }) else { return }
            try db.alter(table: "tracks") { t in t.add(column: "duplicate_key", .text) }
            try db.execute(sql: """
                UPDATE tracks SET duplicate_key = petrichor_duplicate_key(title, artist, album, year, duration);
                INSERT OR IGNORE INTO background_migrations(identifier)
                    SELECT 'v21_repair_hidden_copies'
                    WHERE EXISTS (SELECT 1 FROM tracks WHERE is_duplicate = 1 AND primary_track_id IS NULL);
                """)
            // Replace the old role-first index and the single-column prefix.
            try db.execute(sql: "DROP INDEX IF EXISTS idx_album_artists_primary")
            try db.execute(sql: "DROP INDEX IF EXISTS idx_tracks_folder_id")
            try DatabaseManager.createLibraryLookupIndices(in: db)
        }

        return migrator
    }

    /// Apply all pending migrations to the database
    static func migrate(_ dbQueue: any DatabaseWriter) throws {
        let migrator = setupMigrator()
        try migrator.migrate(dbQueue)

        Logger.info("Database migrations completed")
    }

    /// Check if there are unapplied migrations
    static func hasUnappliedMigrations(_ dbQueue: any DatabaseWriter) -> Bool {
        do {
            let migrator = setupMigrator()
            return try dbQueue.read { db in
                try !migrator.hasCompletedMigrations(db)
            }
        } catch {
            Logger.error("Failed to check migration status: \(error)")
            return false
        }
    }

    /// Get list of applied migrations
    static func appliedMigrations(_ dbQueue: any DatabaseWriter) -> [String] {
        (try? dbQueue.read { try setupMigrator().appliedMigrations($0) }) ?? []
    }
}

// MARK: - Migration Helpers

extension Database {
    /// Helper to create an index if it doesn't exist
    func createIndexIfNotExists(
        name: String,
        table: String,
        columns: [String],
        unique: Bool = false
    ) throws {
        let indexExists = try self.indexes(on: table).contains { $0.name == name }

        if !indexExists {
            try self.create(
                index: name,
                on: table,
                columns: columns,
                unique: unique,
                ifNotExists: true
            )
        }
    }

    /// Helper to create a table only if it doesn't exist
    func createTableIfNotExists(
        _ name: String,
        body: (TableDefinition) throws -> Void
    ) throws {
        try self.create(table: name, ifNotExists: true, body: body)
    }
}
