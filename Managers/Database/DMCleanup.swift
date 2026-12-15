//
// DatabaseManager class extension
//
// This extension contains methods for cleaning up orphaned database entries
// on folder updates when tracks are removed or updated.
//

import Foundation
import GRDB

extension DatabaseManager {
    func removeTrackFromLibrary(_ track: Track) async throws {
        guard let trackId = track.trackId else {
            throw DatabaseError.invalidTrackId
        }

        // Delete the track and clean up the orphans it leaves behind in a single
        // transaction, so a crash between the two can't leave dangling
        // artists/albums/genres pointing at nothing.
        try await dbQueue.write { db in
            try deleteTracksAndCleanupLocked([trackId], in: db)
        }
    }

    /// Clean up all orphaned data in the database
    func cleanupOrphanedData() async throws {
        try await dbQueue.write { db in
            try self.cleanupOrphanedDataLocked(in: db)
        }
    }

    /// Older folder removals could clear the foreign key but leave every survivor hidden.
    func repairHiddenCopies(in db: Database) throws {
        let keys = try String.fetchSet(db, sql: """
            SELECT DISTINCT duplicate_key FROM tracks
            WHERE is_duplicate = 1 AND primary_track_id IS NULL AND duplicate_key IS NOT NULL
            """)
        guard !keys.isEmpty else { return }
        try refreshDuplicateGroups(keys: keys, in: db, returningTracks: false)
        try updateEntityStats(in: db)
    }

    func deleteFolderAndCleanupLocked(_ folderID: Int64, in db: Database) throws {
        let keys = try Track.filter(Track.Columns.folderId == folderID)
            .filter(Column("duplicate_group_id") != nil)
            .select(Column("duplicate_key"), as: String.self).fetchSet(db)
        try db.execute(sql: "DELETE FROM folders WHERE id = ?", arguments: [folderID])
        try refreshDuplicateGroups(keys: keys, in: db, returningTracks: false)
        try cleanupOrphanedDataLocked(in: db)
    }

    func cleanupOrphanedDataLocked(in db: Database) throws {
        // Foreign keys cascade on normal deletes. Also repair dangling links in legacy databases.
        // Prune albums first so their album-only artists are checked against live links.
        try db.execute(sql: """
            DELETE FROM track_artists WHERE track_id NOT IN (SELECT id FROM tracks);
            DELETE FROM track_genres WHERE track_id NOT IN (SELECT id FROM tracks);
            DELETE FROM album_artists WHERE album_id NOT IN (SELECT id FROM albums);
            DELETE FROM playlist_tracks WHERE track_id NOT IN (SELECT id FROM tracks);
            DELETE FROM albums WHERE NOT EXISTS (SELECT 1 FROM tracks WHERE album_id = albums.id);
            DELETE FROM artists
                WHERE NOT EXISTS (SELECT 1 FROM track_artists WHERE artist_id = artists.id)
                  AND NOT EXISTS (SELECT 1 FROM album_artists WHERE artist_id = artists.id);
            DELETE FROM genres WHERE NOT EXISTS (SELECT 1 FROM track_genres WHERE genre_id = genres.id);
            DELETE FROM pinned_items
                WHERE (artist_id IS NOT NULL AND artist_id NOT IN (SELECT id FROM artists))
                   OR (album_id IS NOT NULL AND album_id NOT IN (SELECT id FROM albums));
            """)
        try updateEntityStats(in: db)
    }

    /// Clean up after removing specific tracks.
    ///
    /// Opens its own write transaction. The tracks must still be present (their
    /// junction rows are read to find affected parents before deletion). When you
    /// are deleting the tracks in your own write transaction, call
    /// `deleteTracksAndCleanupLocked(_:in:)` inside it instead so the delete +
    /// cleanup commit atomically.
    func cleanupAfterTrackRemoval(_ trackIds: [Int64]) async throws {
        guard !trackIds.isEmpty else { return }

        Logger.info("Cleaning up after removing \(trackIds.count) tracks...")

        try await dbQueue.write { db in
            try deleteTracksAndCleanupLocked(trackIds, in: db)
        }
    }

    /// Delete and prune in bounded batches inside one transaction. During a rescan
    /// the caller updates library-wide stats after all folders have completed.
    func deleteTracksAndCleanupLocked(_ trackIds: [Int64], in db: Database, deferStats: Bool = false) throws {
        guard !trackIds.isEmpty else { return }
        let keys = try duplicateKeys(for: trackIds, in: db)
        for batch in trackIds.chunked(into: 500) {
            try deleteTrackBatch(batch, in: db)
        }
        try refreshDuplicateGroups(keys: keys, in: db, returningTracks: false)
        if !deferStats { try updateEntityStats(in: db) }
    }

    private func deleteTrackBatch(_ trackIds: [Int64], in db: Database) throws {
        // Capture affected parent IDs before the cascade clears the junction rows.
        let affectedArtistIds = try TrackArtist
            .filter(trackIds.contains(TrackArtist.Columns.trackId))
            .select(TrackArtist.Columns.artistId, as: Int64.self)
            .distinct()
            .fetchSet(db)

        let affectedAlbumIds = try Track
            .filter(trackIds.contains(Track.Columns.trackId))
            .filter(Track.Columns.albumId != nil)
            .select(Track.Columns.albumId, as: Int64?.self)
            .fetchSet(db)
            .compactMap { $0 }

        let affectedAlbumArtistIds = try AlbumArtist
            .filter(affectedAlbumIds.contains(AlbumArtist.Columns.albumId))
            .select(AlbumArtist.Columns.artistId, as: Int64.self)
            .fetchSet(db)
        let candidateArtistIds = affectedArtistIds.union(affectedAlbumArtistIds)

        let affectedGenreIds = try TrackGenre
            .filter(trackIds.contains(TrackGenre.Columns.trackId))
            .select(TrackGenre.Columns.genreId, as: Int64.self)
            .distinct()
            .fetchSet(db)

        // Delete the tracks (cascades their junction rows).
        let deletedCount = try Track
            .filter(trackIds.contains(Track.Columns.trackId))
            .deleteAll(db)
        Logger.info("Deleted \(deletedCount) tracks and their junction rows")

        let albumsWithTracks = try Track
            .filter(affectedAlbumIds.contains(Track.Columns.albumId))
            .select(Track.Columns.albumId, as: Int64?.self)
            .distinct()
            .fetchSet(db)
            .compactMap { $0 }
        let albumsToDelete = Set(affectedAlbumIds).subtracting(albumsWithTracks)
        if !albumsToDelete.isEmpty {
            let count = try Album
                .filter(albumsToDelete.contains(Album.Columns.id))
                .deleteAll(db)
            Logger.info("Removed \(count) orphaned albums")
        }

        // Albums must be pruned first so their cascading junction deletions do
        // not leave album-only artists behind. Keep either kind of live reference.
        let artistsWithTracks = try TrackArtist
            .filter(candidateArtistIds.contains(TrackArtist.Columns.artistId))
            .select(TrackArtist.Columns.artistId, as: Int64.self)
            .distinct()
            .fetchSet(db)
        let artistsWithAlbums = try AlbumArtist
            .filter(candidateArtistIds.contains(AlbumArtist.Columns.artistId))
            .select(AlbumArtist.Columns.artistId, as: Int64.self)
            .fetchSet(db)
        let artistsToDelete = candidateArtistIds.subtracting(artistsWithTracks.union(artistsWithAlbums))
        if !artistsToDelete.isEmpty {
            let count = try Artist
                .filter(artistsToDelete.contains(Artist.Columns.id))
                .deleteAll(db)
            Logger.info("Removed \(count) orphaned artists")
        }

        let genresWithTracks = try TrackGenre
            .filter(affectedGenreIds.contains(TrackGenre.Columns.genreId))
            .select(TrackGenre.Columns.genreId, as: Int64.self)
            .distinct()
            .fetchSet(db)
        let genresToDelete = Set(affectedGenreIds).subtracting(genresWithTracks)
        if !genresToDelete.isEmpty {
            let count = try Genre
                .filter(genresToDelete.contains(Genre.Columns.id))
                .deleteAll(db)
            Logger.info("Removed \(count) orphaned genres")
        }
    }
}
