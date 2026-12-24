#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Reuse the app's built GRDB module; no package downloads or user database access.
derived="${PETRICHOR_DERIVED_DATA:-}"
if [[ -z "$derived" ]]; then
    for candidate in "$HOME"/Library/Developer/Xcode/DerivedData/Petrichor-*; do
        if [[ -f "$candidate/Build/Products/Debug/GRDB.o" ]]; then
            derived="$candidate"
            break
        fi
    done
fi
products="$derived/Build/Products/Debug"
sqlite_module="$derived/SourcePackages/checkouts/GRDB.swift/Sources/GRDBSQLite"
if [[ ! -f "$products/GRDB.o" || ! -d "$sqlite_module" ]]; then
    echo 'Build the Debug app first, or set PETRICHOR_DERIVED_DATA to its DerivedData directory.' >&2
    exit 1
fi
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT
# Compile the production schema, migrations, pool configuration and M3U query.
# Only omit playlist seed data and dependencies unrelated to those operations.
python3 - "$test_dir/Fixture.swift" <<'PY'
import sys
from pathlib import Path
def method(file, name):
    source = Path(file).read_text()
    start = source.index('    ' + name)
    return source[start:source.index('\n    }', start) + 6] + '\n'
db = 'Managers/Database/'
setup = Path(db + 'DMSetup.swift').read_text().split('    // MARK: - Seed Default Playlists')[0]
setup = '\n'.join(line for line in setup.splitlines() if 'try seedDefault' not in line)
Path(sys.argv[1]).write_text(setup + '\n}\n' + '''
enum Logger {
    static func info(_ message: String) {}
    static func error(_ message: String) { fatalError(message) }
}
struct Track {
    let id = UUID()
    let trackId: Int64
    init(row: Row) throws { trackId = row["id"] }
}
enum ArtistParser {
    static func normalizeArtistName(_ name: String) -> String { name.lowercased() }
}
enum HelperUtils {
''' + method('Utilities/HelperUtils.swift', 'static func sanitizedDuration(') + '''
}
enum FullTrack {
''' + method('Models/Core/FullTrack.swift', 'static func makeDuplicateKey(') + '''
}
struct DatabaseManager {
    let dbQueue: DatabasePool
''' + method(db+'DatabaseManager.swift', 'static func makePool(')
    + method(db+'DMSearchQueries.swift', 'static func searchableTrackColumnSQL(')
    + method(db+'DMQueries.swift', 'func canonicalArtistName(')
    + method(db+'DMQueries.swift', 'func matchPlaylistPaths(') + '}\n')
PY
cat > "$test_dir/Test.swift" <<'SWIFT'
import Foundation
import GRDB

func expect(_ test: @autoclosure () throws -> Bool) rethrows {
    let ok = try test()
    precondition(ok)
}

@main struct Test {
    static func main() async throws {
        let path = CommandLine.arguments[1]
        let pool = try DatabaseManager.makePool(path: path)
        let manager = DatabaseManager(dbQueue: pool)
        try DatabaseMigrator.setupMigrator().migrate(pool, upTo: "v20_fts_exclude_unknown_metadata")
        // Recreate the old table layout and the same-named, role-first index.
        try await pool.write { db in
            try db.execute(sql: """
                DROP INDEX idx_tracks_duplicate_key;
                ALTER TABLE tracks DROP COLUMN duplicate_key;
                DROP INDEX idx_album_artists_primary;
                CREATE INDEX idx_album_artists_primary ON album_artists(role,position,album_id,artist_id);
                DROP INDEX idx_tracks_path_nocase;
                DROP INDEX idx_playlist_tracks_track_id;
                INSERT INTO folders(name,path,date_added,date_updated) VALUES ('Root','/music',0,0);
                INSERT INTO tracks(folder_id,path,filename,title,artist,album,year,duration,date_added,play_count)
                    VALUES (1,'/music/One','One',' Café ','Singer','Live','2025',179.5,0,7),
                           (1,'/music/ONE','ONE','Other','A','B','2020',22,0,3);
                UPDATE tracks SET is_duplicate=1 WHERE id=2;
                """)
        }
        precondition(DatabaseMigrator.hasUnappliedMigrations(pool))
        try DatabaseMigrator.migrate(pool)
        try DatabaseMigrator.migrate(pool)
        precondition(!DatabaseMigrator.hasUnappliedMigrations(pool))
        try await pool.write { db in
            try db.execute(sql: """
                INSERT INTO artists(id,name,normalized_name,created_at,updated_at) VALUES (5,'Singer','singer',0,0);
                INSERT INTO artist_aliases VALUES ('old name','Old Name',5,0);
                """)
        }
        let alias = await manager.canonicalArtistName(forAlias: "Old NAME")
        let missing = await manager.canonicalArtistName(forAlias: "No match")
        precondition(alias == "Singer" && missing == nil)
        try await pool.read { db in
            try expect(Int.fetchOne(db, sql: "SELECT count(*) FROM background_migrations WHERE identifier='v21_repair_hidden_copies' AND completed_at IS NULL") == 1)
            try expect(String.fetchOne(db, sql: "PRAGMA journal_mode") == "wal")
            try expect(String.fetchOne(db, sql: "PRAGMA integrity_check") == "ok")
            try expect(String.fetchOne(db, sql: "SELECT duplicate_key FROM tracks WHERE id=1") == "café|singer|live|2025|180")
            try expect(Int.fetchOne(db, sql: "SELECT play_count FROM tracks WHERE id=1") == 7)
            try expect(Int.fetchOne(db, sql: "SELECT count(*) FROM tracks_fts WHERE tracks_fts MATCH 'café'") == 1)
            let album = try db.indexes(on: "album_artists").first { $0.name == "idx_album_artists_primary" }
            precondition(album?.columns == ["album_id","role","position","artist_id"])
            for (sql, index) in [
                ("SELECT * FROM tracks WHERE path='x' COLLATE NOCASE", "idx_tracks_path_nocase"),
                ("SELECT id FROM tracks WHERE duplicate_key='x'", "idx_tracks_duplicate_key"),
                ("SELECT track_id FROM playlist_tracks WHERE track_id=1", "idx_playlist_tracks_track_id"),
                ("SELECT * FROM tracks WHERE is_duplicate=0 AND play_count>=5 ORDER BY play_count DESC LIMIT 25", "idx_tracks_duplicate_play_count"),
                ("SELECT * FROM tracks WHERE is_duplicate=0 AND last_played_date>'2025' ORDER BY last_played_date DESC NULLS FIRST LIMIT 25", "idx_tracks_duplicate_last_played")
            ] {
                let plan = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql).map { $0["detail"] as String }.joined()
                precondition(plan.contains(index) && !plan.contains("TEMP B-TREE"), plan)
            }
        }
        let paths = [["/music/ONE"], ["/missing", "/music/one", "/music/ONE"], ["/missing"]]
            + Array(repeating: ["/music/One"], count: 501)
        let rows = await manager.matchPlaylistPaths(paths)
        precondition(rows.count == 503 && rows[0]?.trackId == 2 && rows[1]?.trackId == 1 && rows[2] == nil)
        precondition(Set(rows.values.map(\.id)).count == rows.count)

        // A reader must complete while a write is open, without seeing its uncommitted state.
        let ready = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            try! pool.write { db in
                try db.execute(sql: "UPDATE tracks SET play_count=8 WHERE id=1")
                ready.signal()
                precondition(release.wait(timeout: .now() + 5) == .success)
            }
            done.signal()
        }
        precondition(ready.wait(timeout: .now() + 5) == .success)
        try await pool.read { db in try expect(Int.fetchOne(db, sql: "SELECT play_count FROM tracks WHERE id=1") == 7) }
        release.signal()
        precondition(done.wait(timeout: .now() + 5) == .success)
        try await pool.read { db in try expect(Int.fetchOne(db, sql: "SELECT play_count FROM tracks WHERE id=1") == 8) }
        try await pool.erase()
        try DatabaseMigrator.migrate(pool)
        try await pool.read { db in
            try expect(Int.fetchOne(db, sql: "SELECT count(*) FROM tracks") == 0)
            try expect(db.columns(in: "tracks").contains { $0.name == "duplicate_key" })
        }
        print("Library pool: migration, index plans, batch path matching, WAL snapshots and reset passed")
    }
}
SWIFT
swiftc -parse-as-library -I "$products" -I "$sqlite_module" "$test_dir/Fixture.swift" \
    Managers/Database/DatabaseMigration.swift "$test_dir/Test.swift" "$products/GRDB.o" \
    -lsqlite3 -o "$test_dir/check"
"$test_dir/check" "$test_dir/library.db"

# A foreign-key failure during snapshot replacement must also roll back the
# metadata and deletion of the original members. Use the real schema and writer.
cat > "$test_dir/Snapshot.swift" <<'SWIFT'
import Foundation
import GRDB
enum Logger { static func info(_ message: String) {} }
struct Track: TableRecord {
    static let databaseTableName = "tracks"
    let trackId: Int64?
}
struct PlaylistFileBacking {}
SWIFT
sed -n -e '/^enum PlaylistType:/,/^}/p' -e '/^struct SmartPlaylistCriteria:/,/^}/p' \
    -e '/^struct Playlist: /,/^    \/\/ Associations/p' Models/Core/Playlist.swift >> "$test_dir/Snapshot.swift"
printf '}\nextension Database {\n' >> "$test_dir/Snapshot.swift"
sed -n '/^    func createTableIfNotExists(/,/^    }/p' Managers/Database/DatabaseMigration.swift >> "$test_dir/Snapshot.swift"
printf '}\nstruct DatabaseManager { let dbQueue: DatabasePool\n' >> "$test_dir/Snapshot.swift"
sed -n '/^    static func createPlaylistsTable(/,/^    }/p; /^    static func createPlaylistTracksTable(/,/^    }/p' \
    Managers/Database/DMSetup.swift >> "$test_dir/Snapshot.swift"
sed -n '/^    func saveSmartPlaylist(/,/^    }/p' Managers/Database/DMPlaylists.swift >> "$test_dir/Snapshot.swift"
cat >> "$test_dir/Snapshot.swift" <<'SWIFT'
}
@main struct SnapshotTest {
    static func main() async throws {
        let pool = try DatabasePool(path: CommandLine.arguments[1])
        let manager = DatabaseManager(dbQueue: pool)
        try await pool.write { db in
            try db.execute(sql: "CREATE TABLE tracks(id INTEGER PRIMARY KEY); INSERT INTO tracks VALUES(1)")
            try DatabaseManager.createPlaylistsTable(in: db)
            try DatabaseManager.createPlaylistTracksTable(in: db)
        }
        var list = Playlist(name: "Old", criteria: SmartPlaylistCriteria(autoUpdate: false))
        try await manager.saveSmartPlaylist(list, snapshot: [Track(trackId: 1)])
        list.name = "New"
        do {
            try await manager.saveSmartPlaylist(list, snapshot: [Track(trackId: 2)])
            fatalError("Saving a removed track must fail")
        } catch let error as DatabaseError {
            precondition(error.resultCode == .SQLITE_CONSTRAINT)
        }
        try await pool.read { db in
            let saved = try Playlist.fetchOne(db)
            let members = try PlaylistTrack.fetchAll(db)
            precondition(saved?.name == "Old" && members.map(\.trackId) == [1])
        }
        print("Frozen playlist rollback passed")
    }
}
SWIFT
swiftc -parse-as-library -I "$products" -I "$sqlite_module" "$test_dir/Snapshot.swift" \
    Models/Core/PlaylistTrack.swift "$products/GRDB.o" -lsqlite3 -o "$test_dir/snapshot"
"$test_dir/snapshot" "$test_dir/snapshot.db"
