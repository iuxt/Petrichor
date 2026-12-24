//
// AppCoordinator class
//
// This class handles playback initialization & state saving and restoration based on library updates.
//

import SwiftUI

class AppCoordinator: ObservableObject {
    // MARK: - Managers
    private(set) static var shared: AppCoordinator?
    let libraryManager: LibraryManager
    let playlistManager: PlaylistManager
    let playbackManager: PlaybackManager
    let menuBarManager: MenuBarManager
    let automaticLyricsDownloader: AutomaticLyricsDownloader
    let automaticArtworkDownloader: AutomaticArtworkDownloader
    
    private var hadFoldersAtStartup: Bool = false
    private let playbackStateKey = "SavedPlaybackState"
    private let playbackUIStateKey = "SavedPlaybackUIState"
    
    // Track restoration state to prevent race conditions
    private var isRestoringPlayback = false
    private var didRegisterLibraryObserver = false
    
    // MARK: - Initialization
    
    @MainActor
    init() {
        // Initialize managers
        libraryManager = LibraryManager()
        playlistManager = PlaylistManager()
        
        // Create audio player with dependencies
        playbackManager = PlaybackManager(libraryManager: libraryManager, playlistManager: playlistManager)
        let lyricsDatabase = libraryManager.databaseManager.dbQueue
        automaticLyricsDownloader = AutomaticLyricsDownloader(loadLocal: { track in
            let result = try await LyricsLoader.loadLyrics(for: track, using: lyricsDatabase)
            return !result.lyrics.isEmpty
        })
        automaticLyricsDownloader.connect(playbackManager: playbackManager)
        automaticArtworkDownloader = AutomaticArtworkDownloader()
        automaticArtworkDownloader.connect(playbackManager: playbackManager)
        
        // Connect managers
        playlistManager.setAudioPlayer(playbackManager)
        playlistManager.setLibraryManager(libraryManager)
        
        // Setup now playing - PlaybackManager owns the single Now Playing path
        playbackManager.connectRemoteCommandCenter()
        
        // Setup menubar
        menuBarManager = MenuBarManager(
            playbackManager: playbackManager, playlistManager: playlistManager, libraryManager: libraryManager
        )
        
        hadFoldersAtStartup = !libraryManager.folders.isEmpty
        
        Self.shared = self
        NotificationCenter.default.addObserver(self, selector: #selector(saveDuringPlayback),
                                               name: Notification.Name("SavePlaybackState"), object: nil)
        
        // Check if library is empty at startup - if so, clear any saved state
        if !hadFoldersAtStartup {
            clearAllSavedState()
        } else {
            // Only restore if we have folders
            restoreUIStateImmediately()
            
            // Schedule restoration after a minimal delay to ensure UI is ready
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                MainActor.assumeIsolated {
                    self?.restorePlaybackState()
                }
            }
        }
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self, name: Notification.Name("SavePlaybackState"), object: nil)
        // Clean up any remaining observers
        if didRegisterLibraryObserver {
            NotificationCenter.default.removeObserver(
                self,
                name: NSNotification.Name("LibraryDidLoad"),
                object: nil
            )
        }
    }
    
    // MARK: - Playback State Persistence
    
    @MainActor
    private func clearAllSavedState() {
        UserDefaults.standard.removeObject(forKey: playbackStateKey)
        UserDefaults.standard.removeObject(forKey: playbackUIStateKey)
        playbackManager.restoredUITrack = nil
        playbackManager.currentTrack = nil
    }
    
    @MainActor @objc private func saveDuringPlayback() {
        guard !isRestoringPlayback else { return }
        savePlaybackState(for: true)
    }

    @MainActor
    func savePlaybackState(for calledFromStateTimer: Bool = false) {
        // Only save if we have a current track
        guard let currentTrack = playbackManager.currentTrack else {
            clearAllSavedState()
            return
        }
        
        // Determine source identifier
        var sourceIdentifier: String?
        switch playlistManager.currentQueueSource {
        case .folder:
            if let folderId = currentTrack.folderId,
               let folder = libraryManager.folders.first(where: { $0.id == folderId }) {
                sourceIdentifier = folder.url.path
            }
        case .playlist:
            sourceIdentifier = playlistManager.currentPlaylist?.id.uuidString
        default:
            break
        }
        
        let state = PlaybackState(
            currentTrack: currentTrack,
            playbackPosition: playbackManager.actualCurrentTime,
            queue: playlistManager.currentQueue,
            currentQueueIndex: playlistManager.currentQueueIndex,
            queueSource: playlistManager.currentQueueSource,
            sourceIdentifier: sourceIdentifier,
            volume: playbackManager.volume,
            isMuted: playbackManager.volume < 0.01,
            shuffleEnabled: playlistManager.isShuffleEnabled,
            repeatMode: playlistManager.repeatMode
        )
        
        if let uiState = state.createUIState(from: currentTrack) {
            if let uiData = try? JSONEncoder().encode(uiState) {
                UserDefaults.standard.set(uiData, forKey: playbackUIStateKey)
            }
        }
        
        do {
            let encoder = JSONEncoder()
            let data = try encoder.encode(state)
            UserDefaults.standard.set(data, forKey: playbackStateKey)
            Logger.info(calledFromStateTimer ? "Playback state saved during active playback" : "Playback state saved")
        } catch {
            Logger.warning("Failed to save playback state: \(error)")
        }
    }
    
    @MainActor
    func restoreUIStateImmediately() {
        // Try to restore UI state immediately
        guard let uiData = UserDefaults.standard.data(forKey: playbackUIStateKey),
              let uiState = try? JSONDecoder().decode(PlaybackUIState.self, from: uiData) else {
            return
        }
        
        // Restore UI immediately
        playbackManager.restoreUIState(uiState)
    }
    
    @MainActor
    func restorePlaybackState() {
        // Prevent concurrent restorations
        guard !isRestoringPlayback else {
            return
        }
        
        isRestoringPlayback = true
        
        // Don't restore immediately, wait for library to be fully loaded
        if libraryManager.totalTrackCount == 0 || !libraryManager.folderLocationsReady {
            if libraryManager.folders.isEmpty {
                clearAllSavedState()
                isRestoringPlayback = false
                return
            }
            
            // Use a flag to ensure proper cleanup. The selector-based observer
            // avoids capturing `self` in a `@Sendable` block observer
            // (`AppCoordinator` is not `Sendable`). `LibraryDidLoad` is posted on
            // the main thread (by `loadMusicLibrary`), and `libraryDidLoad` is
            // `@MainActor @objc`, so the call lands on the main actor as required.
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(libraryDidLoad),
                name: NSNotification.Name("LibraryDidLoad"),
                object: nil
            )
            didRegisterLibraryObserver = true
            return
        }
        
        // Proceed with restoration
        performActualRestoration()
    }
    
    @MainActor
    @objc
    private func libraryDidLoad() {
        if didRegisterLibraryObserver {
            NotificationCenter.default.removeObserver(
                self,
                name: NSNotification.Name("LibraryDidLoad"),
                object: nil
            )
            didRegisterLibraryObserver = false
        }
        
        // Don't restore if we didn't have folders at startup
        if !hadFoldersAtStartup {
            isRestoringPlayback = false
            return
        }
        
        // Check if library is loaded with content
        if libraryManager.folders.isEmpty || libraryManager.totalTrackCount == 0 {
            clearAllSavedState()
            isRestoringPlayback = false
            return
        }
        
        // Now perform restoration
        performActualRestoration()
    }
    
    @MainActor
    private func performActualRestoration() {
        defer { isRestoringPlayback = false }
        
        guard let data = UserDefaults.standard.data(forKey: playbackStateKey) else {
            return
        }
        
        do {
            let decoder = JSONDecoder()
            let state = try decoder.decode(PlaybackState.self, from: data)
            let stateAge = Date().timeIntervalSince(state.savedDate)
            
            // Clear saved state if older than 7 days
            if stateAge > 7 * 24 * 60 * 60 {
                clearAllSavedState()
                return
            }
            
            // Perform state restoration
            performStateRestoration(state)
        } catch {
            Logger.warning("Failed to restore playback state: \(error)")
            clearAllSavedState()
        }
    }
    
    @MainActor
    private func performStateRestoration(_ state: PlaybackState) {
        // Load only the tracks we need for restoration
        let trackIdsNeeded = Set(state.queueTrackIds + [state.currentTrackId].compactMap { $0 })
        let relevantTracks = libraryManager.databaseManager.getTracks(byIds: Array(trackIdsNeeded))

        // Create a track ID to track map for efficient lookup
        let trackIdMap: [Int64: Track] = Dictionary(
            relevantTracks.compactMap { track in
                guard let trackId = track.trackId else { return nil }
                return (trackId, track)
            }
        ) { first, _ in first }
        
        // Create a path to track map as fallback
        let trackPathMap: [String: Track] = Dictionary(
            relevantTracks.map { track in
                (track.libraryPath, track)
            }
        ) { first, _ in first }
        
        // Restore the play queue
        var restoredQueue: [Track] = []
        restoredQueue.reserveCapacity(state.queueTrackIds.count)
        
        var originalIndices: [Int] = []
        for (index, trackId) in state.queueTrackIds.enumerated() {
            let path = state.queueTrackPaths.indices.contains(index) ? state.queueTrackPaths[index] : nil
            guard let track = trackIdMap[trackId] ?? path.flatMap({ trackPathMap[$0] }) else { continue }
            originalIndices.append(index)
            restoredQueue.append(track.withRowID(UUID()))
        }

        // Check if we restored at least 50% queue (songs may have been removed)
        let restorationRatio = Double(restoredQueue.count) / Double(state.queueTrackPaths.count)
        if restorationRatio < 0.5 {
            clearAllSavedState()
            return
        }
        
        // Only proceed if we found at least some tracks
        guard !restoredQueue.isEmpty else {
            clearAllSavedState()
            return
        }
        
        // Restore playback settings first
        playlistManager.isShuffleEnabled = state.shuffleEnabled
        playlistManager.repeatMode = state.repeatModeEnum
        playbackManager.setVolume(state.isMuted ? 0 : state.volume)
        
        // Set the queue
        playlistManager.currentQueue = restoredQueue
        playlistManager.currentQueueIndex = state.restoredQueueIndex(in: restoredQueue, originalIndices: originalIndices)
        playlistManager.currentQueueSource = state.queueSourceEnum
        
        // Try to restore the source context
        switch state.queueSourceEnum {
        case .playlist:
            if let playlistId = state.sourceIdentifier,
               let uuid = UUID(uuidString: playlistId),
               let playlist = playlistManager.playlists.first(where: { $0.id == uuid }) {
                playlistManager.currentPlaylist = playlist
            }
        default:
            break
        }
        
        // Find and prepare the current track
        let currentTrack = restoredQueue[playlistManager.currentQueueIndex]
        if currentTrack.trackId == state.currentTrackId || currentTrack.libraryPath == state.currentTrackPath {
            // Verify the file exists and is accessible
            let fileManager = FileManager.default
            guard fileManager.fileExists(atPath: currentTrack.url.path) else {
                clearAllSavedState()
                return
            }
            
            // Try to access the file
            guard fileManager.isReadableFile(atPath: currentTrack.url.path) else {
                clearAllSavedState()
                return
            }
            
            // Clear the temporary UI track before setting the real one
            playbackManager.restoredUITrack = nil
            playbackManager.prepareTrackForRestoration(currentTrack, at: state.playbackPosition)
            Logger.info("Playback state restored")
        }
    }
    
    func handleLibraryChanged() {
        // If the library was significantly changed (e.g., folders removed),
        // the saved state might no longer be valid
        if let savedStateData = UserDefaults.standard.data(forKey: playbackStateKey),
           let state = try? JSONDecoder().decode(PlaybackState.self, from: savedStateData) {
            // Check if the current track still exists
            if let trackId = state.currentTrackId {
                let trackExists = libraryManager.databaseManager.trackExists(withId: trackId)
                if !trackExists {
                    UserDefaults.standard.removeObject(forKey: playbackStateKey)
                }
            }
            
            // Also check UI state validity
            if let uiData = UserDefaults.standard.data(forKey: playbackUIStateKey),
               (try? JSONDecoder().decode(PlaybackUIState.self, from: uiData)) != nil {
                // If the main state is invalid, clear UI state too
                if UserDefaults.standard.data(forKey: playbackStateKey) == nil {
                    UserDefaults.standard.removeObject(forKey: playbackUIStateKey)
                }
            }
        }
    }
}
