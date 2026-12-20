import AppKit
import SwiftUI

@MainActor
enum TrackContextMenu {
    static func createMenuItems(
        for track: Track,
        playlistManager: PlaylistManager,
        currentContext: MenuContext
    ) -> [ContextMenuItem] {
        var items: [ContextMenuItem] = []
        
        // Add playback items
        items.append(contentsOf: createPlaybackItems(
            for: track,
            playlistManager: playlistManager,
            currentContext: currentContext
        ))
        
        // Add info item
        items.append(createShowInfoItem(for: track))
        if track.cueSegment == nil {
            items.append(createEditInfoItem(for: [track]))
        }
        items.append(createSearchLyricsItem(for: track))
        items.append(createSearchArtworkItem(for: track))
        
        items.append(createRevealInFinderItem(for: track))

        if track.cueSegment == nil { items.append(createMoveToTrashItem(for: track)) }
        
        items.append(.divider)
        
        // Add "Go to" submenu
        items.append(createGoToMenu(for: track, database: playlistManager.libraryManager?.databaseManager))
        
        items.append(.divider)
        
        // Add playlist items
        items.append(contentsOf: createPlaylistItems(
            for: track,
            playlistManager: playlistManager
        ))
        
        // Add context-specific items
        items.append(contentsOf: createContextSpecificItems(
            for: track,
            playlistManager: playlistManager,
            currentContext: currentContext
        ))
        
        return items
    }
    
    static func createMenuItems(
        for tracks: [Track],
        playlistManager: PlaylistManager,
        currentContext: MenuContext
    ) -> [ContextMenuItem] {
        guard !tracks.isEmpty else { return [] }

        if tracks.count == 1, let track = tracks.first {
            return createMenuItems(
                for: track,
                playlistManager: playlistManager,
                currentContext: currentContext
            )
        }
        
        var items: [ContextMenuItem] = []

        items.append(contentsOf: createBulkPlaybackItems(
            for: tracks,
            playlistManager: playlistManager
        ))

        items.append(.divider)

        if tracks.allSatisfy({ $0.cueSegment == nil }) { items.append(createEditInfoItem(for: tracks)) }

        items.append(.divider)

        if tracks.allSatisfy({ $0.cueSegment == nil }) { items.append(createBulkMoveToTrashItem(for: tracks)) }

        items.append(.divider)

        items.append(contentsOf: createBulkPlaylistItems(
            for: tracks,
            playlistManager: playlistManager,
            currentContext: currentContext
        ))

        return items
    }
    
    static func createPlayerViewMenuItems(
        for track: Track,
        playlistManager: PlaylistManager
    ) -> [ContextMenuItem] {
        var items: [ContextMenuItem] = []
        
        // Add info item
        items.append(createShowInfoItem(for: track))
        if track.cueSegment == nil {
            items.append(createEditInfoItem(for: [track]))
        }
        items.append(createSearchLyricsItem(for: track))
        items.append(createSearchArtworkItem(for: track))
        
        items.append(createRevealInFinderItem(for: track))

        if track.cueSegment == nil { items.append(createMoveToTrashItem(for: track)) }
        
        items.append(.divider)
        
        // Add "Go to" submenu
        items.append(createGoToMenu(for: track, database: playlistManager.libraryManager?.databaseManager))
        
        items.append(.divider)
        
        // Add playlist items
        items.append(contentsOf: createPlaylistItems(
            for: track,
            playlistManager: playlistManager
        ))
        
        return items
    }
    
    // MARK: - Helper Methods
    
    private static func createPlaybackItems(
        for track: Track,
        playlistManager: PlaylistManager,
        currentContext: MenuContext
    ) -> [ContextMenuItem] {
        var items: [ContextMenuItem] = []
        
        // Play
        items.append(.button(title: String(appLocalized: "Play"), icon: Icons.playFill) {
            switch currentContext {
            case .library:
                playlistManager.playTrack(track, fromTracks: [track])
            case .folder:
                playlistManager.playTrackFromFolder(track, folderTracks: [track])
            case .playlist(let playlist):
                if let index = playlist.tracks.firstIndex(where: { $0.id == track.id }) {
                    playlistManager.playTrackFromPlaylist(playlist, at: index)
                }
            }
        })
        
        // Play Next
        items.append(.button(title: String(appLocalized: "Play Next"), icon: "text.line.first.and.arrowtriangle.forward") {
            playlistManager.playNext(track)
        })
        
        // Add to Queue
        items.append(.button(title: String(appLocalized: "Add to Queue"), icon: "text.append") {
            playlistManager.addToQueue(track)
        })
        
        return items
    }
    
    private static func createBulkPlaybackItems(
        for tracks: [Track],
        playlistManager: PlaylistManager
    ) -> [ContextMenuItem] {
        var items: [ContextMenuItem] = []
        
        // Play
        items.append(.button(title: String(appLocalized: "Play"), icon: Icons.playFill) {
            if let firstTrack = tracks.first {
                playlistManager.playTrack(firstTrack, fromTracks: tracks)
            }
        })
        
        // Play Next
        items.append(.button(title: String(appLocalized: "Play Next"), icon: "text.line.first.and.arrowtriangle.forward") {
            for track in tracks.reversed() {
                playlistManager.playNext(track)
            }
        })
        
        // Add to Queue
        items.append(.button(title: String(appLocalized: "Add to Queue"), icon: "text.append") {
            for track in tracks {
                playlistManager.addToQueue(track)
            }
        })
        
        return items
    }
    
    private static func createShowInfoItem(for track: Track) -> ContextMenuItem {
        .button(title: String(appLocalized: "Show Info"), icon: Icons.infoCircle) {
            NotificationCenter.default.post(
                name: NSNotification.Name("ShowTrackInfo"),
                object: nil,
                userInfo: ["track": track]
            )
        }
    }

    private static func createEditInfoItem(for tracks: [Track]) -> ContextMenuItem {
        .button(
            title: String(appLocalized: "Edit Track Info..."),
            icon: Icons.edit
        ) {
            guard !tracks.isEmpty else { return }
            NotificationCenter.default.post(
                name: .editTrackMetadata,
                object: nil,
                userInfo: ["tracks": tracks]
            )
        }
    }

    private static func createSearchLyricsItem(for track: Track) -> ContextMenuItem {
        .button(title: String(appLocalized: "Search Lyrics Online..."), icon: "text.magnifyingglass") {
            NotificationCenter.default.post(name: .searchLyricsOnline, object: track)
        }
    }

    private static func createSearchArtworkItem(for track: Track) -> ContextMenuItem {
        .button(title: String(appLocalized: "Search Artwork Online..."), icon: "photo.badge.plus") {
            NotificationCenter.default.post(name: .searchArtworkOnline, object: track)
        }
    }
    
    private static func createRevealInFinderItem(for track: Track) -> ContextMenuItem {
        .button(title: String(appLocalized: "Reveal in Finder"), icon: "finder") {
            NSWorkspace.shared.selectFile(track.url.path, inFileViewerRootedAtPath: "")
        }
    }

    private static func createMoveToTrashItem(for track: Track) -> ContextMenuItem {
        .button(title: String(appLocalized: "Move to Trash..."), icon: Icons.trash, role: .destructive) {
            guard confirmMoveToTrash(track) else { return }
            Task {
                await TrackTrashManager.moveTrackToTrash(track)
            }
        }
    }

    private static func confirmMoveToTrash(_ track: Track) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(appLocalized: "Move '\(track.title)' to Trash?")
        alert.informativeText = String(appLocalized: """
        The audio file will be moved to the Trash. Orphaned lyrics and cover artwork sidecar files may also be moved to the Trash.
        """)
        alert.addButton(withTitle: String(appLocalized: "Move to Trash"))
        alert.addButton(withTitle: String(appLocalized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func createBulkMoveToTrashItem(for tracks: [Track]) -> ContextMenuItem {
        .button(title: String(appLocalized: "Move to Trash..."), icon: Icons.trash, role: .destructive) {
            guard confirmBulkMoveToTrash(tracks) else { return }
            Task {
                await TrackTrashManager.moveTracksToTrash(tracks)
            }
        }
    }

    private static func confirmBulkMoveToTrash(_ tracks: [Track]) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(appLocalized: "Move \(tracks.count) items to Trash?")
        alert.informativeText = String(appLocalized: """
        The audio files will be moved to the Trash. Orphaned lyrics and cover artwork sidecar files may also be moved to the Trash.
        """)
        alert.addButton(withTitle: String(appLocalized: "Move to Trash"))
        alert.addButton(withTitle: String(appLocalized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
    
    private static func createGoToMenu(for track: Track, database: DatabaseManager?) -> ContextMenuItem {
        var goToItems: [ContextMenuItem] = []
        
        for filterType in LibraryFilterType.allCases {
            if filterType.usesMultiArtistParsing {
                goToItems.append(contentsOf: createMultiValueFilterItems(
                    for: track,
                    filterType: filterType,
                    database: database
                ))
            } else {
                goToItems.append(createSingleValueFilterItem(
                    for: track,
                    filterType: filterType
                ))
            }
        }
        
        return .menu(title: String(appLocalized: "Go to"), icon: "arrow.up.right.square", items: goToItems)
    }
    
    private static func createMultiValueFilterItems(
        for track: Track,
        filterType: LibraryFilterType,
        database: DatabaseManager?
    ) -> [ContextMenuItem] {
        let value = filterType.getValue(from: track)
        let parsedValues = ArtistParser.parse(value, unknownPlaceholder: filterType.unknownPlaceholder)
        
        if parsedValues.count > 1 {
            var subItems: [ContextMenuItem] = []
            for parsedValue in parsedValues {
                subItems.append(.button(title: parsedValue) {
                    postGoToNotification(filterType: filterType, filterValue: parsedValue, database: database)
                })
            }
            return [
                .menu(title: filterType.pluralDisplayName, items: subItems)
            ]
        } else {
            let displayValue = parsedValues.first ?? filterType.unknownPlaceholder
            return [
                // swiftlint:disable:next localized_context_menu_title - dynamic filter category and value
                .button(title: "\(filterType.pluralDisplayName): \(filterType.localizedDisplay(displayValue))") {
                    postGoToNotification(filterType: filterType, filterValue: displayValue, database: database)
                }
            ]
        }
    }
    
    private static func createSingleValueFilterItem(
        for track: Track,
        filterType: LibraryFilterType
    ) -> ContextMenuItem {
        let value = filterType.getValue(from: track)
        let displayValue = value.isEmpty ? filterType.unknownPlaceholder : value

        // swiftlint:disable:next localized_context_menu_title - dynamic filter category and value
        return .button(title: "\(filterType.pluralDisplayName): \(filterType.localizedDisplay(displayValue))") {
            postGoToNotification(filterType: filterType, filterValue: displayValue,
                                 albumId: filterType == .albums ? track.albumId : nil)
        }
    }
    
    private static var pendingNavigation: Task<Void, Never>?

    private static func postGoToNotification(
        filterType: LibraryFilterType, filterValue: String, albumId: Int64? = nil, database: DatabaseManager? = nil
    ) {
        pendingNavigation?.cancel()
        pendingNavigation = Task {
            let alias = filterValue == filterType.unknownPlaceholder
                ? nil : await database?.canonicalArtistName(forAlias: filterValue)
            guard !Task.isCancelled else { return }
            NotificationCenter.default.post(
                name: .goToLibraryFilter,
                object: LibraryFilterRequest(filterType: filterType, value: alias ?? filterValue, albumId: albumId)
            )
        }
    }
    
    private static func createPlaylistItems(
        for track: Track,
        playlistManager: PlaylistManager
    ) -> [ContextMenuItem] {
        var items: [ContextMenuItem] = []
        
        // Cache playlists to avoid repeated access
        let playlists = playlistManager.playlists.filter { $0.type == .regular }
        
        // Create playlist items more efficiently
        var playlistItems: [ContextMenuItem] = []
        
        // Create new playlist item
        playlistItems.append(.button(title: String(appLocalized: "New Playlist...")) {
            playlistManager.showCreatePlaylistModal(with: [track])
        })
        
        // Add to existing playlists - optimize the containment check
        if !playlists.isEmpty {
            playlistItems.append(.divider)
            
            // Pre-compute track ID for efficiency
            let trackId = track.trackId
            
            for playlist in playlists {
                // More efficient containment check
                let isInPlaylist = trackId != nil && playlist.tracks.contains { $0.trackId == trackId }
                let playlistName = DefaultPlaylists.displayName(for: playlist)
                let title = isInPlaylist ? "✓ \(playlistName)" : playlistName
                
                playlistItems.append(.button(title: title) {
                    if isInPlaylist {
                        Task {
                            guard let current = playlistManager.playlists.first(where: { $0.id == playlist.id }) else { return }
                            let members = current.tracks.filter { $0.trackId == trackId }
                            await playlistManager.removeTracksFromPlaylist(tracks: members, playlistID: playlist.id)
                        }
                    } else {
                        playlistManager.updateTrackInPlaylist(track: track, playlist: playlist, add: true)
                    }
                })
            }
        }
        
        items.append(.menu(title: String(appLocalized: "Add to Playlist"), icon: "text.badge.plus", items: playlistItems))
        
        return items
    }
    
    private static func createBulkPlaylistItems(
        for tracks: [Track],
        playlistManager: PlaylistManager,
        currentContext: MenuContext
    ) -> [ContextMenuItem] {
        var items: [ContextMenuItem] = []
        
        let playlists = playlistManager.playlists.filter { $0.type == .regular }
        var playlistItems: [ContextMenuItem] = []
        
        playlistItems.append(.button(title: String(appLocalized: "New Playlist...")) {
            playlistManager.showCreatePlaylistModal(with: tracks)
        })
        
        if !playlists.isEmpty {
            playlistItems.append(.divider)
            
            for playlist in playlists {
                playlistItems.append(.button(title: DefaultPlaylists.displayName(for: playlist)) {
                    Task {
                        await playlistManager.addTracksToPlaylist(tracks: tracks, playlistID: playlist.id)
                    }
                })
            }
        }
        
        items.append(.menu(title: String(appLocalized: "Add to Playlist"), icon: "text.badge.plus", items: playlistItems))
        
        if case .playlist(let playlist) = currentContext, playlist.type == .regular {
            items.append(.button(title: String(appLocalized: "Remove from Playlist"), icon: Icons.trash, role: .destructive) {
                Task {
                    await playlistManager.removeTracksFromPlaylist(tracks: tracks, playlistID: playlist.id)
                }
            })
        }
        
        return items
    }

    private static func createContextSpecificItems(
        for track: Track,
        playlistManager: PlaylistManager,
        currentContext: MenuContext
    ) -> [ContextMenuItem] {
        var items: [ContextMenuItem] = []
        
        switch currentContext {
        case .folder:
            items.append(.divider)
            items.append(.button(title: String(appLocalized: "Show in Finder"), icon: "finder") {
                NSWorkspace.shared.selectFile(
                    track.url.path,
                    inFileViewerRootedAtPath: track.url.deletingLastPathComponent().path
                )
            })
            
        case .playlist(let playlist):
            if playlist.type == .regular {
                items.append(.button(title: String(appLocalized: "Remove from Playlist"), icon: Icons.trash, role: .destructive) {
                    playlistManager.removeTrackFromPlaylist(
                        track: track,
                        playlistID: playlist.id
                    )
                })
            }
            
        case .library:
            break
        }
        
        return items
    }
    
    enum MenuContext {
        case library
        case folder(Folder)
        case playlist(Playlist)
    }
}

struct ContextMenuItemView: View {
    let item: ContextMenuItem
    
    var body: some View {
        switch item {
        case .button(_, _, let role, let action):
            Button(role: role, action: action) {
                HStack {
                    if let icon = item.icon {
                        Image(systemName: icon)
                            .frame(width: 16)
                    }
                    Text(item.title)
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            
        case .menu(_, _, let items):
            Menu {
                ForEach(items, id: \.id) { subItem in
                    ContextMenuItemView(item: subItem)
                }
            } label: {
                HStack {
                    if let icon = item.icon {
                        Image(systemName: icon)
                            .frame(width: 16)
                    }
                    Text(item.title)
                    Spacer()
                }
            }
            
        case .divider:
            Divider()
        }
    }
}
