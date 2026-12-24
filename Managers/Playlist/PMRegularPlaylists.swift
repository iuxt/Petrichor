//
// PlaylistManager class extension
//
// This extension contains methods for doing CRUD operations on regular playlists,
// the methods internally also use DatabaseManager methods to work with database.
//

import Foundation

extension PlaylistManager {
    // MARK: - Editor Presentation

    /// Present the name-only dialog (used by the track context menu's "New Playlist...").
    func showCreatePlaylistModal(with tracks: [Track] = []) {
        tracksToAddToNewPlaylist = tracks
        newPlaylistName = ""
        showingCreatePlaylistModal = true
    }

    /// Present the unified editor (name + song selection) to create a new playlist.
    func showCreateRegularPlaylistModal() {
        regularPlaylistToEdit = nil
        showingRegularPlaylistEditor = true
    }

    /// Present the unified editor pre-filled to edit an existing regular playlist.
    func showEditRegularPlaylistModal(_ playlist: Playlist) {
        guard playlist.type == .regular, playlist.isUserEditable else { return }
        regularPlaylistToEdit = playlist
        showingRegularPlaylistEditor = true
    }

    // MARK: - Create

    /// Create a new playlist with an optional set of tracks and navigate to it. Shared by
    /// both creation flows (the name-only dialog and the unified editor) so they stay in sync.
    @discardableResult
    func createRegularPlaylist(name: String, tracks: [Track] = []) async -> Playlist? {
        guard let newPlaylist = await createPlaylist(name: name, tracks: tracks) else { return nil }

        NotificationCenter.default.post(
            name: .navigateToPlaylists,
            object: nil,
            userInfo: ["playlistID": newPlaylist.id]
        )

        return newPlaylist
    }

    func createPlaylistFromModal() {
        guard !newPlaylistName.isEmpty else { return }

        let name = newPlaylistName, tracks = tracksToAddToNewPlaylist
        Task { await createRegularPlaylist(name: name, tracks: tracks) }

        // Reset modal state
        newPlaylistName = ""
        tracksToAddToNewPlaylist = []
        showingCreatePlaylistModal = false
    }

    /// Create a new basic playlist backed by an M3U file in the first music folder.
    func createPlaylist(name: String, tracks: [Track] = []) async -> Playlist? {
        await acquireFileAccess()
        defer { releaseFileAccess() }
        guard let defaultFolder = libraryManager?.folders.first else {
            Task { @MainActor in
                NotificationManager.shared.addMessage(.error, PlaylistFileStoreError.missingDefaultMusicFolder.localizedDescription)
            }
            return nil
        }

        do {
            invalidateFilePlaylistLoad()
            let newPlaylist = try await Task.detached(priority: .userInitiated) { [playlistFileStore] in
                try playlistFileStore.createPlaylist(named: name, tracks: tracks, in: defaultFolder)
            }.value
            playlists.append(newPlaylist)
            playlists = sortPlaylists(
                smart: playlists.filter { $0.type == .smart },
                regular: playlists.filter { $0.type == .regular }
            )
            return newPlaylist
        } catch {
            Logger.error("Failed to create playlist file: \(error)")
            Task { @MainActor in
                NotificationManager.shared.addMessage(.error, error.localizedDescription)
            }
            return nil
        }
    }
    
    /// Delete a playlist
    func deletePlaylist(_ playlist: Playlist) {
        guard playlist.isUserEditable else {
            Logger.warning("Cannot delete system playlist: \(playlist.name)")
            return
        }

        if playlist.type == .smart {
            guard let database = libraryManager?.databaseManager else { return }
            Task {
                do {
                    try await database.deletePlaylist(playlist.id)
                    playlists.removeAll { $0.id == playlist.id }
                    await handlePlaylistDeletionForPinnedItems(playlist.id)
                } catch {
                    NotificationManager.shared.addMessage(.error, error.localizedDescription)
                }
            }
            return
        }

        Task {
            await acquireFileAccess()
            defer { releaseFileAccess() }
            guard let current = playlists.first(where: { $0.id == playlist.id }) else { return }
            do {
                invalidateFilePlaylistLoad()
                try await Task.detached(priority: .userInitiated) { [playlistFileStore] in
                    try playlistFileStore.delete(current)
                }.value
                playlists.removeAll { $0.id == current.id }
                await handlePlaylistDeletionForPinnedItems(current.id)
            } catch {
                NotificationManager.shared.addMessage(.error, error.localizedDescription)
                reloadFileBackedPlaylists()
            }
        }
    }

    /// Rename a playlist
    func renamePlaylist(_ playlist: Playlist, newName: String) {
        guard playlist.isUserEditable else {
            Logger.warning("Cannot rename system playlist: \(playlist.name)")
            return
        }

        if playlist.type == .smart {
            guard let database = libraryManager?.databaseManager else { return }
            var updated = playlist
            updated.name = newName
            updated.dateModified = Date()
            Task {
                do {
                    try await database.updatePlaylistMetadata(updated)
                    applyUpdatedPlaylist(updated)
                    await libraryManager?.loadPinnedItems()
                } catch {
                    NotificationManager.shared.addMessage(.error, error.localizedDescription)
                }
            }
            return
        }
        
        Task {
            await acquireFileAccess()
            defer { releaseFileAccess() }
            guard let current = playlists.first(where: { $0.id == playlist.id }) else { return }
            do {
                invalidateFilePlaylistLoad()
                let updatedPlaylist = try await Task.detached(priority: .userInitiated) { [playlistFileStore] in
                    try playlistFileStore.rename(current, to: newName)
                }.value
                applyUpdatedPlaylist(updatedPlaylist)
                try await libraryManager?.databaseManager.updatePinnedPlaylistName(updatedPlaylist)
                await libraryManager?.loadPinnedItems()
            } catch {
                NotificationManager.shared.addMessage(.error, error.localizedDescription)
                reloadFileBackedPlaylists()
            }
        }
    }

    private func applyUpdatedPlaylist(_ updated: Playlist) {
        if let index = playlists.firstIndex(where: { $0.id == updated.id }) {
            playlists[index] = updated
        }
        if currentPlaylist?.id == updated.id { currentPlaylist = updated }
    }
    
    internal func addTrackToRegularPlaylist(track: Track, playlistID: UUID) async {
        await addTracksToPlaylist(tracks: [track], playlistID: playlistID)
    }
    
    internal func removeTrackFromRegularPlaylist(track: Track, playlistID: UUID) async {
        await removeTracksFromPlaylist(tracks: [track], playlistID: playlistID)
    }

    /// The sheet may stay open across a reload. Its rows belong to the original
    /// M3U snapshot; reject a concurrent edit before writing those rows back.
    func saveEditedTracks(_ tracks: [Track], original: Playlist) async -> Bool {
        await acquireFileAccess()
        defer { releaseFileAccess() }
        guard let current = playlists.first(where: { $0.id == original.id }),
              let backing = current.fileBacking, let previous = original.fileBacking,
              backing.fileURL == previous.fileURL, backing.sourceContent == previous.sourceContent else {
            NotificationManager.shared.addMessage(.error, PlaylistFileStoreError.fileChanged.localizedDescription)
            return false
        }
        return await persistRegularPlaylistTracks(tracks, for: original)
    }

    @discardableResult
    private func persistRegularPlaylistTracks(_ tracks: [Track], for playlist: Playlist) async -> Bool {
        do {
            invalidateFilePlaylistLoad()
            let updated = try await Task.detached(priority: .userInitiated) { [playlistFileStore] in
                try playlistFileStore.write(tracks: tracks, for: playlist)
            }.value
            applyUpdatedPlaylist(updated)
            return true
        } catch {
            Logger.error("Failed to write playlist file: \(error)")
            NotificationManager.shared.addMessage(.error, error.localizedDescription)
            reloadFileBackedPlaylists()
            return false
        }
    }

    /// Add multiple tracks to a playlist
    func addTracksToPlaylist(tracks: [Track], playlistID: UUID) async {
        await acquireFileAccess()
        defer { releaseFileAccess() }
        guard let playlist = playlists.first(where: { $0.id == playlistID && $0.type == .regular && $0.isContentEditable }) else {
            Logger.warning("Cannot add tracks to this playlist")
            return
        }

        var existingIDs = Set(playlist.tracks.compactMap { $0.trackId })
        let now = Date()
        let newTracks = tracks
            .filter { track in track.trackId.map { existingIDs.insert($0).inserted } ?? false }
            .map { track -> Track in
                var copy = track
                copy.dateAdded = now
                return copy
            }

        guard !newTracks.isEmpty else { return }

        await persistRegularPlaylistTracks(playlist.tracks + newTracks, for: playlist)
    }
    
    /// Remove multiple tracks from a playlist efficiently
    func removeTracksFromPlaylist(tracks: [Track], playlistID: UUID) async {
        await acquireFileAccess()
        defer { releaseFileAccess() }
        guard let playlist = playlists.first(where: { $0.id == playlistID && $0.type == .regular && $0.isContentEditable }) else {
            Logger.warning("Cannot remove tracks from this playlist")
            return
        }

        let rowsToRemove = Set(tracks.map(\.id))
        let remaining = playlist.tracks.filter { !rowsToRemove.contains($0.id) }
        guard remaining.count != playlist.tracks.count else { return }
        await persistRegularPlaylistTracks(remaining, for: playlist)
    }
}
