import Foundation

extension LibraryManager {
    func removeTrackFromLibrary(_ track: Track) async throws {
        guard track.trackId != nil else { throw DatabaseError.invalidTrackId }
        try await removeTracksFromLibrary([track])
    }

    func removeTracksFromLibrary(_ removed: [Track]) async throws {
        let ids = Set(removed.compactMap(\.trackId))
        guard !ids.isEmpty else { throw DatabaseError.invalidTrackId }
        let paths = Set(removed.map(\.libraryPath))
        try await databaseManager.cleanupAfterTrackRemoval(Array(ids))

        // Deletion can promote a previously hidden duplicate. Reload the visible
        // library so that survivor appears immediately, without a folder rescan.
        let database = databaseManager
        let remainingTracks = await Task.detached {
            database.getAllTracks()
        }.value

        await MainActor.run {
            tracks = remainingTracks
            discoverLoadTask?.cancel()
            discoverLoadTask = nil

            discoverTracks.removeAll { existing in
                if let id = existing.trackId { return ids.contains(id) }
                return paths.contains(existing.libraryPath)
            }

            updateSearchResults()
            refreshLibraryCategories()
            refreshEntities()
        }
    }
}
