#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT

# Use the production merge, Discover, navigation and pin handlers with isolated
# track snapshots. No app database or music folder is opened.
{
    echo 'import Foundation'
    echo 'extension LibraryManager {'
    sed -n '/    func performMerge(/,/^    }/p' Managers/Library/LMMerge.swift
    echo '}'
    echo 'extension DatabaseManager {'
    sed -n '/    func getTracksForPinnedItem(/,/^        case .folder:/p' Managers/Database/DMPinnedItems.swift
    echo '            return []'
    echo '        }'
    echo '    }'
    echo '}'
    echo 'struct Home { let libraryManager: LibraryManager'
    sed -n '/    private func pinnedEntity(/,/^    }/p' Views/Home/HomeView.swift | sed 's/private func/func/'
    echo '}'
    echo '@MainActor enum Menu {'
    sed -n '/    private static var pendingNavigation:/,/^    }/p' Views/Components/TrackContextMenu.swift | sed 's/private static/static/'
    echo '}'
} > "$test_dir/Methods.swift"

cat > "$test_dir/Test.swift" <<'SWIFT'
import Foundation
extension String { init(appLocalized value: String) { self = value } }
extension Notification.Name {
    static let libraryDataDidChange = Self("refresh")
    static let goToLibraryFilter = Self("goTo")
}
enum Logger {
    static func info(_ message: String) {}
    static func error(_ message: String) { fatalError(message) }
}
enum EntityMergeError: Error { case entityNotFound(String) }
struct NotificationManager {
    static let shared = Self()
    enum Kind { case info, error }
    func addMessage(_ kind: Kind, _ message: String) {}
}
enum LibraryFilterType {
    case artists, albums, albumArtists, composers, genres, decades, years
    var usesMultiArtistParsing: Bool { [.artists, .albumArtists, .composers].contains(self) }
    var unknownPlaceholder: String { "Unknown Artist" }
}
struct LibraryFilterRequest {
    let filterType: LibraryFilterType, value: String, albumId: Int64?
}
struct Track: Equatable {
    let trackId: Int64?, albumId: Int64, album: String
    var isDuplicate = false
}
struct PinnedItem {
    enum ItemType { case library, folder }
    var itemType: ItemType = .library
    var filterType: LibraryFilterType? = .albums
    var filterValue: String? = "Live"
    var albumId: Int64?
    var artistId: Int64?
    var displayName = "Live"
}
protocol Entity {}
struct AlbumEntity: Entity { let name: String, trackCount: Int, albumId: Int64? }
struct ArtistEntity: Entity { let name: String, trackCount: Int }
struct FolderEntity: Entity { let path: String, name: String, trackCount: Int }
struct CategoryEntity: Entity { let name: String, trackCount: Int, filterType: LibraryFilterType }

final class DatabaseManager {
    struct EntityMergeResult { let mergedCount: Int, canonicalName: String }
    var visible = [Track(trackId: 1, albumId: 10, album: "Live"), Track(trackId: 2, albumId: 20, album: "Live")]
    func getTracksForAlbumEntity(_ album: AlbumEntity) -> [Track] { visible.filter { $0.albumId == album.albumId } }
    func getTracksByFilterType(_ type: LibraryFilterType, value: String) -> [Track] { visible.filter { $0.album == value } }
    func getTracksByFilterTypeContaining(_ type: LibraryFilterType, value: String) -> [Track] { fatalError() }
    func getTracksForArtistEntity(_ name: String) -> [Track] { fatalError() }
    func canonicalArtistName(forAlias name: String) async -> String? { name == "Alias" ? "Singer" : nil }
    func getAllTracks() -> [Track] { visible }
    func getDiscoverTracks(limit: Int) -> [Track] { Array(visible.prefix(limit)) }
    func getTracks(byIds: [Int64]) -> [Track] { fatalError("Used stale Discover IDs") }
    func mergeAlbums(winnerId: Int64, loserIds: [Int64], newTitle: String?) async throws -> EntityMergeResult {
        visible = [Track(trackId: 2, albumId: winnerId, album: newTitle!)]
        return EntityMergeResult(mergedCount: loserIds.count, canonicalName: newTitle!)
    }
    func mergeArtists(winnerName: String, loserNames: [String], newName: String?) async throws -> EntityMergeResult { fatalError() }
}
final class LibraryManager {
    let databaseManager = DatabaseManager()
    let userDefaults: UserDefaults
    init(_ defaults: UserDefaults) { userDefaults = defaults }
    var tracks: [Track] = [], searchResults: [Track] = [], discoverTracks: [Track] = []
    var discoverLoadTask: Task<Void,Never>?, entityLoadTask: Task<Void,Never>?
    var pendingMergeRequest: MergeRequest?
    var artistEntities: [ArtistEntity] = []
    var albumEntities: [AlbumEntity] = []
    func refreshEntities(notify: Bool) {}
    func refreshLibraryCategories() {}
    func updateSearchResults() { searchResults = databaseManager.getAllTracks().reversed() }
    func loadPinnedItems() async {}
}

@main struct Test {
    @MainActor static func main() async {
        let suite = "test-merge-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = LibraryManager(defaults)
        let db = library.databaseManager
        let home = Home(libraryManager: library)
        library.albumEntities = db.visible.map { AlbumEntity(name: $0.album, trackCount: 1, albumId: $0.albumId) }
        let exact = PinnedItem(albumId: 20)
        let stale = PinnedItem(albumId: 999)
        let legacy = PinnedItem()
        precondition((home.pinnedEntity(for: exact, count: 1) as? AlbumEntity)?.albumId == 20)
        precondition(db.getTracksForPinnedItem(exact) == [db.visible[1]])
        precondition(home.pinnedEntity(for: stale, count: 0) == nil && db.getTracksForPinnedItem(stale).isEmpty)
        precondition(home.pinnedEntity(for: legacy, count: 2) != nil && db.getTracksForPinnedItem(legacy) == db.visible)
        print("Album pins use exact IDs, missing IDs stay empty, legacy pins retain title lookup")

        library.tracks = db.visible
        library.searchResults = db.visible
        library.discoverTracks = db.visible
        defaults.set([1, 2], forKey: "discoverTrackIds")
        defaults.set(Date(), forKey: "discoverLastUpdated")
        let request = MergeRequest(kind: .album, name: "Live", albumId: 10)
        let loser = MergeCandidate(id: "20", name: "Live", subtitle: nil, trackCount: 1, artistName: nil, albumId: 20)
        await library.performMerge(request, selected: [loser], newName: "Merged", winnerAlbumId: 10)
        precondition(library.tracks == db.visible && library.searchResults == db.visible && library.discoverTracks == db.visible)
        precondition(defaults.array(forKey: "discoverTrackIds") as? [Int64] == [2])
        precondition(db.getTracksForPinnedItem(PinnedItem(albumId: 10)) == db.visible)
        precondition(db.getTracksForPinnedItem(exact).isEmpty)
        print("Merged duplicate removed from All Tracks, search and persisted Discover selection")

        let navigated = DispatchSemaphore(value: 0)
        let observer = NotificationCenter.default.addObserver(forName: .goToLibraryFilter, object: nil, queue: nil) { note in
            let target = note.object as! LibraryFilterRequest
            precondition(target.value == "Singer" && target.filterType == .albumArtists)
            navigated.signal()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        Menu.postGoToNotification(filterType: .artists, filterValue: "Superseded", database: db)
        let superseded = Menu.pendingNavigation
        Menu.postGoToNotification(filterType: .albumArtists, filterValue: "Alias", database: db)
        await superseded?.value
        await Menu.pendingNavigation?.value
        precondition(navigated.wait(timeout: .now()) == .success)
        precondition(navigated.wait(timeout: .now()) == .timedOut)
        print("Go to resolves a merged artist alias and discards superseded navigation")
    }
}
SWIFT
swiftc -parse-as-library Models/Core/MergeRequest.swift Models/Enums/DiscoverUpdateInterval.swift \
    Managers/Library/LMDiscover.swift Managers/Library/LMTrackMetadataEditing.swift \
    "$test_dir"/*.swift -o "$test_dir/test"
"$test_dir/test"
