import Combine
import Foundation

/// Runs beside the opt-in automatic lyrics lookup and after an explicit online tag save.
@MainActor
final class AutomaticArtworkDownloader {
    private let settings: LyricsDownloadSettings
    private let search: any OnlineTagSearching
    private let service: any OnlineArtworkServing
    private let writer: any DownloadedArtworkWriting
    private var subscriptions = Set<AnyCancellable>()
    private var task: Task<Void, Never>?
    private var tagTasks: [UUID: Task<Void, Never>] = [:]
    private var activeKey: String?
    private var attempts: [String: Date] = [:]

    init(settings: LyricsDownloadSettings? = nil,
         search: any OnlineTagSearching = OnlineTagLookupService(),
         service: any OnlineArtworkServing = OnlineArtworkService(),
         writer: any DownloadedArtworkWriting = DownloadedArtworkFileStore.shared) {
        self.settings = settings ?? .shared
        self.search = search
        self.service = service
        self.writer = writer
        // Cancel synchronously on opt-out, even if the user turns it back on
        // before the next run-loop delivery or no player is connected.
        self.settings.$automaticallyDownloadArtwork
            .sink { [weak self] enabled in
                guard !enabled, let self else { return }
                self.task?.cancel()
                self.task = nil
                self.activeKey = nil
                for download in self.tagTasks.values { download.cancel() }
                self.tagTasks.removeAll()
            }
            .store(in: &subscriptions)
    }

    func connect(playbackManager: PlaybackManager) {
        playbackManager.$currentTrack.combineLatest(playbackManager.$isPlaying, playbackManager.$wantsPlaybackActive)
            .receive(on: RunLoop.main)
            .sink { [weak self, weak playbackManager] track, playing, requested in
                guard let playbackManager else { return }
                self?.update(track: track, isPlaying: playing, playbackRequested: requested, playbackManager: playbackManager)
            }
            .store(in: &subscriptions)
        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self, weak playbackManager] _ in
                Task { @MainActor [weak self, weak playbackManager] in
                    guard let playbackManager else { return }
                    self?.update(track: playbackManager.currentTrack,
                                 isPlaying: playbackManager.isPlaying,
                                 playbackRequested: playbackManager.wantsPlaybackActive, playbackManager: playbackManager)
                }
            }
            .store(in: &subscriptions)
    }

    deinit {
        task?.cancel()
        for download in tagTasks.values { download.cancel() }
    }

    private func update(track: Track?, isPlaying: Bool, playbackRequested: Bool, playbackManager: PlaybackManager) {
        guard settings.automaticallyDownloadArtwork, playbackRequested, let track else {
            task?.cancel()
            task = nil
            activeKey = nil
            return
        }
        let provider = settings.artworkSource
        let query = LyricsMatchQuery(title: track.title, artist: track.artist,
                                     album: track.album, duration: track.duration)
        let keyParts = track.cueSegment.map { [$0.sheetPath, track.album, track.albumArtist ?? "", provider.rawValue] }
            ?? [track.url.path, track.title, track.artist, track.album, String(track.duration), provider.rawValue]
        let key = keyParts.joined(separator: "\u{0}")
        // Keep an existing album request across CUE loading/paused transitions.
        // Explicit pause/stop intent cancels above, even if isPlaying was already false.
        if key == activeKey, isPlaying || track.cueSegment != nil { return }
        task?.cancel()
        task = nil
        guard isPlaying, query.isComplete else { activeKey = nil; return }
        activeKey = key
        if let last = attempts[key], Date().timeIntervalSince(last) < 300 { return }

        let search = search
        task = Task { [weak self, weak playbackManager] in
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
                let request = ArtworkRequest.album(albumId: track.albumId,
                                                   representativeTrackURL: track.artworkSourceURL,
                                                   albumTitle: track.album, cueSheetURL: track.cueSegment?.sheetURL)
                if await ArtworkResolver.shared.artworkData(for: request) != nil { return }
                try Task.checkCancellation()
                guard self?.settings.automaticallyDownloadArtwork == true else { return }
                let candidates = try await search.search(provider: provider, title: track.title, artist: track.artist)
                try Task.checkCancellation()
                guard let candidate = query.automaticMatch(in: candidates, requireAlbum: track.cueSegment != nil) else {
                    self?.recordAttempt(key)
                    self?.notifyFailure(for: track.url, reason: String(appLocalized: "No confident song match was found."))
                    return
                }
                let savedURL = try await self?.saveIfMissing(candidate, audioURL: track.artworkSourceURL,
                                                              album: track.album, playbackManager: playbackManager,
                                                              cueSheetURL: track.cueSegment?.sheetURL)
                guard let self, !Task.isCancelled, self.activeKey == key else { return }
                self.recordAttempt(key)
                if let savedURL { self.notifySaved(savedURL, for: track.url) }
            } catch {
                guard let self, !Task.isCancelled, self.activeKey == key else { return }
                self.recordAttempt(key)
                if case ArtworkDownloadError.existingArtwork = error { return }
                self.notifyFailure(for: track.url, reason: self.failureReason(for: error))
            }
        }
    }

    /// The user chose this provider result and then saved its tags to the audio file.
    /// Requires the independent artwork opt-in, but does not depend on playback.
    func downloadAfterTagSave(_ candidate: OnlineTagCandidate, audioURL: URL,
                              album: String, playbackManager: PlaybackManager) {
        guard settings.automaticallyDownloadArtwork else { return }
        let id = UUID()
        tagTasks[id] = Task { [weak self, weak playbackManager] in
            guard let self else { return }
            defer { self.tagTasks[id] = nil }
            do {
                if let savedURL = try await self.saveIfMissing(candidate, audioURL: audioURL,
                                                                album: album, playbackManager: playbackManager) {
                    self.notifySaved(savedURL, for: audioURL)
                }
            } catch {
                guard !Task.isCancelled else { return }
                if case ArtworkDownloadError.existingArtwork = error { return }
                self.notifyFailure(for: audioURL, reason: self.failureReason(for: error))
            }
        }
    }

    private func saveIfMissing(_ candidate: OnlineTagCandidate, audioURL: URL,
                               album: String, playbackManager: PlaybackManager?, cueSheetURL: URL? = nil) async throws -> URL? {
        let request = ArtworkRequest.album(albumId: nil, representativeTrackURL: audioURL, albumTitle: album, cueSheetURL: cueSheetURL)
        if await ArtworkResolver.shared.artworkData(for: request) != nil { return nil }
        try Task.checkCancellation()
        guard settings.automaticallyDownloadArtwork else { return nil }
        let image = try await service.download(for: candidate)
        try Task.checkCancellation()
        if await ArtworkResolver.shared.artworkData(for: request) != nil { return nil }
        try Task.checkCancellation()
        guard settings.automaticallyDownloadArtwork else { return nil }
        let savedURL: URL
        if let cueSheetURL {
            savedURL = try await writer.saveCue(image, sheetURL: cueSheetURL, audioURL: audioURL,
                                                album: album, overwrite: false, automatic: true)
        } else {
            savedURL = try await writer.save(image, for: audioURL, album: album, matchedAlbum: candidate.album)
        }
        ArtworkResolver.shared.invalidateMemoryCache()
        await TrackThumbnailCache.shared.removeAll()
        playbackManager?.refreshCurrentTrackArtworkAfterDownload(for: cueSheetURL ?? audioURL)
        NotificationCenter.default.post(name: .downloadedArtworkDidChange, object: cueSheetURL ?? audioURL)
        return savedURL
    }

    private func notifySaved(_ savedURL: URL, for audioURL: URL) {
        NotificationManager.shared.addMessage(.info, String.localizedStringWithFormat(
            String(appLocalized: "Artwork downloaded for %1$@: %2$@"),
            audioURL.lastPathComponent, savedURL.lastPathComponent
        ))
    }

    private func notifyFailure(for audioURL: URL, reason: String) {
        NotificationManager.shared.addMessage(.error, String.localizedStringWithFormat(
            String(appLocalized: "Could not download artwork for %1$@: %2$@"),
            audioURL.lastPathComponent, reason
        ))
    }

    private func failureReason(for error: Error) -> String {
        switch error {
        case ArtworkDownloadError.invalidResponse:
            return String(appLocalized: "The artwork source returned no usable image.")
        case ArtworkDownloadError.unavailable:
            return String(appLocalized: "The artwork source is unavailable.")
        case ArtworkDownloadError.unsafeDestination:
            return String(appLocalized: "The artwork could not be saved beside the song.")
        default:
            if error is URLError { return String(appLocalized: "Check your connection and try again.") }
            return String(appLocalized: "Check the song folder's write access and try again.")
        }
    }

    private func recordAttempt(_ key: String) {
        if attempts.count >= 256 { attempts = attempts.filter { Date().timeIntervalSince($0.value) < 300 } }
        if attempts.count >= 256 { attempts.removeAll() }
        attempts[key] = Date()
    }
}

extension Notification.Name {
    static let downloadedArtworkDidChange = Notification.Name("DownloadedArtworkDidChange")
    static let searchArtworkOnline = Notification.Name("SearchArtworkOnline")
}
