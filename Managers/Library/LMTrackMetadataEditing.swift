import Foundation

extension LibraryManager {
    @MainActor
    func applyMetadataEditResult(_ track: Track) {
        tracks = Self.replacingTrack(track, in: tracks)
        discoverTracks = Self.replacingTrack(track, in: discoverTracks)
            .filter { !$0.isDuplicate }
        searchResults = Self.replacingTrack(track, in: searchResults)
    }

    @MainActor
    func reloadTrackCaches() async {
        let databaseManager = databaseManager
        let reloadedTracks = await Task.detached {
            databaseManager.getAllTracks()
        }.value
        tracks = reloadedTracks
        updateSearchResults()
    }

    @MainActor
    func finishMetadataEditRefresh() async {
        await reloadTrackCaches()
        refreshLibraryCategories()
        refreshEntities(notify: false)
        await entityLoadTask?.value
        NotificationCenter.default.post(name: .libraryDataDidChange, object: nil)
    }

    private static func replacingTrack(_ track: Track, in values: [Track]) -> [Track] {
        values.map { value in
            value.trackId == track.trackId ? track : value
        }
    }
}
