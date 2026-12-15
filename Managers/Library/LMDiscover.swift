import Foundation

extension LibraryManager {
    // MARK: - Constants
    private static let discoverTrackIdsKey = "discoverTrackIds"
    private static let discoverLastUpdatedKey = "discoverLastUpdated"
    private static let discoverUpdateIntervalKey = "discoverUpdateInterval"
    private static let discoverTrackCountKey = "discoverTrackCount"
    
    private var discoverUpdateInterval: DiscoverUpdateInterval {
        let rawValue = userDefaults.string(forKey: Self.discoverUpdateIntervalKey) ?? DiscoverUpdateInterval.weekly.rawValue
        return DiscoverUpdateInterval(rawValue: rawValue) ?? .weekly
    }
    
    private var discoverTrackCount: Int {
        let count = userDefaults.integer(forKey: Self.discoverTrackCountKey)
        return count > 0 ? count : 50
    }
    
    var discoverLastUpdated: Date? {
        userDefaults.object(forKey: Self.discoverLastUpdatedKey) as? Date
    }
    
    // MARK: - Methods
    
    func loadDiscoverTracks() {
        guard discoverLoadTask == nil else { return }
        let database = databaseManager
        let discoverTrackCount = self.discoverTrackCount
        let refresh = shouldRefreshDiscover()
        discoverLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let userDefaults = self.userDefaults
            if !refresh, let savedIds = userDefaults.array(forKey: Self.discoverTrackIdsKey) as? [Int64] {
                let cappedSavedIds = Array(savedIds.prefix(discoverTrackCount))
                let tracks = await Task.detached(priority: .userInitiated) {
                    database.getTracks(byIds: cappedSavedIds)
                }.value
                guard !Task.isCancelled else { return }
                if tracks.count < min(savedIds.count, discoverTrackCount) {
                    Logger.info("Saved Discover tracks are stale, regenerating")
                } else {
                    self.discoverLoadTask = nil
                    self.discoverTracks = tracks
                    return
                }
            }
            let tracks = await Task.detached(priority: .userInitiated) {
                database.getDiscoverTracks(limit: discoverTrackCount)
            }.value
            guard !Task.isCancelled else { return }
            userDefaults.set(tracks.compactMap(\.trackId), forKey: Self.discoverTrackIdsKey)
            userDefaults.set(Date(), forKey: Self.discoverLastUpdatedKey)
            self.discoverLoadTask = nil
            self.discoverTracks = tracks
        }
    }

    func refreshDiscoverTracks() {
        invalidateDiscoverTracks()
        loadDiscoverTracks()
    }

    func invalidateDiscoverTracks() {
        discoverLoadTask?.cancel()
        discoverLoadTask = nil
        userDefaults.removeObject(forKey: Self.discoverTrackIdsKey)
        userDefaults.removeObject(forKey: Self.discoverLastUpdatedKey)
        discoverTracks = []
    }

    /// Check if discover list needs refresh
    private func shouldRefreshDiscover() -> Bool {
        guard let lastUpdated = userDefaults.object(forKey: Self.discoverLastUpdatedKey) as? Date else {
            return true // Never updated
        }
        
        let timeElapsed = Date().timeIntervalSince(lastUpdated)
        return timeElapsed >= discoverUpdateInterval.timeInterval
    }
}
