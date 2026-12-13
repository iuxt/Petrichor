//
// PlaylistManager class extension
//
// This extension contains methods for updating individual tracks based on user
// interaction events like play count and last played date.
// The methods internally also use DatabaseManager methods to work with database.
//

import Foundation
import GRDB

extension PlaylistManager {
    /// Add or remove a track from any playlist (handles both regular and smart playlists)
    func updateTrackInPlaylist(track: Track, playlist: Playlist, add: Bool) {
        Task {
            do {
                guard libraryManager?.databaseManager != nil else { return }

                if playlist.type == .smart {
                    return
                }

                // For regular playlists, add/remove from playlist
                if add {
                    await addTrackToRegularPlaylist(track: track, playlistID: playlist.id)
                } else {
                    await removeTrackFromRegularPlaylist(track: track, playlistID: playlist.id)
                }
            }
        }
    }

    /// Update play count for a track
    func incrementPlayCount(for track: Track) {
        Task { [weak self] in
            guard let self else { return }

            guard let trackId = track.trackId else {
                Logger.error("Cannot update play count - track has no database ID")
                return
            }
            
            guard let dbManager = libraryManager?.databaseManager else {
                Logger.error("Cannot update play count - no database manager")
                return
            }

            do {
                let currentPlayCount = try await dbManager.getTrackPlayCount(trackId: trackId) ?? track.playCount
                let newPlayCount = currentPlayCount + 1
                let lastPlayedDate = Date()

                try await dbManager.updatePlayingTrackMetadata(
                    trackId: trackId,
                    playCount: newPlayCount,
                    lastPlayedDate: lastPlayedDate
                )

                Logger.info("Incremented play count for track: \(track.title) (now: \(newPlayCount))")
                
                updateSmartPlaylistCounts()
                
                // Refresh smart playlists affected by play count/last played changes
                Task.detached(priority: .background) { [weak self] in
                    guard let self = self else { return }

                    // Snapshot the (value-type) playlists array on the main actor before
                    // iterating, since `self.playlists` is main-actor-isolated.
                    let playlists = await MainActor.run { self.playlists }
                    for playlist in playlists where playlist.type == .smart && !playlist.isUserEditable {
                        if playlist.name == DefaultPlaylists.mostPlayed ||
                           playlist.name == DefaultPlaylists.recentlyPlayed {
                            await self.loadSmartPlaylistTracks(playlist)
                        }
                    }
                }
            } catch {
                Logger.error("Failed to update play count: \(error)")
            }
        }
    }

    /// Replace every in-memory copy of a track after its file metadata is reindexed.
    func applyMetadataEditResult(_ track: Track) {
        applyMetadataEditResults([track])
    }

    /// A relocated folder can affect the entire queue. Scan each collection once
    /// and publish it once, keeping the row ID of each playlist occurrence.
    func applyMetadataEditResults(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        var replacements: [Int64?: Int] = [:]
        replacements.reserveCapacity(tracks.count)
        for index in tracks.indices {
            replacements[tracks[index].trackId] = index
        }

        var queue = currentQueue
        var queueChanged = false
        for index in queue.indices {
            guard let replacement = replacements[queue[index].trackId] else { continue }
            let updated = tracks[replacement].withRowID(queue[index].id)
            if updated != queue[index] {
                queue[index] = updated
                queueChanged = true
            }
        }
        if queueChanged { currentQueue = queue }

        var playlists = self.playlists
        var playlistsChanged = false
        for playlistIndex in playlists.indices {
            for trackIndex in playlists[playlistIndex].tracks.indices {
                let id = playlists[playlistIndex].tracks[trackIndex].trackId
                guard let replacement = replacements[id] else { continue }
                let row = playlists[playlistIndex].tracks[trackIndex]
                let updated = tracks[replacement].withRowID(row.id)
                if updated != row {
                    playlists[playlistIndex].tracks[trackIndex] = updated
                    playlistsChanged = true
                }
            }
        }
        if playlistsChanged { self.playlists = playlists }

        for track in tracks {
            audioPlayer?.applyMetadataEditResult(track)
        }
    }

    /// Reevaluate smart-playlist membership once after a metadata-edit batch.
    func finishMetadataEditRefresh() {
        updateSmartPlaylists()
    }

    /// Compatibility wrapper for existing asynchronous update call sites.
    internal func handleTrackPropertyUpdate(_ track: Track) async {
        applyMetadataEditResult(track)
    }
}
