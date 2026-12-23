import Combine
import Foundation

@MainActor
final class DesktopLyricsLineProvider: ObservableObject {
    enum Presentation {
        case desktop
        case menuBar
    }

    enum DisplayState: Equatable {
        case idle
        case loading
        case lyrics(DesktopLyricsDisplayLines)
        case empty
        case failed
    }

    @Published private(set) var state: DisplayState = .idle
    @Published private(set) var playbackAnchor = KaraokePlaybackTimeAnchor(
        sampleTime: 0, sampleInstant: .now, isPlaying: false
    )
    var rendererSampleTime: TimeInterval { playbackAnchor.sampleTime }

    private let presentation: Presentation
    private weak var playbackManager: PlaybackManager?
    private weak var libraryManager: LibraryManager?
    private var loadTask: Task<Void, Never>?
    private(set) var loadedTrackId: UUID?
    private var lyricLines: [LyricLine] = []
    private(set) var hasTimedLyrics = false
    private var isSampling = false
    private let boundaryScheduler = KaraokeLineBoundaryScheduler()

    init(playbackManager: PlaybackManager, libraryManager: LibraryManager, presentation: Presentation = .desktop) {
        self.presentation = presentation
        self.playbackManager = playbackManager
        self.libraryManager = libraryManager
    }

    deinit {
        loadTask?.cancel()
        if isSampling {
            // Release the fine-sampling ref the provider held. `setFineProgressSampling`
            // is `@MainActor`; hop asynchronously rather than asserting main, so a
            // deinit off the main thread (rare but possible) can't trap. A slightly
            // delayed decrement is harmless since the consumer is already gone.
            Task { @MainActor [weak playbackManager] in
                playbackManager?.setFineProgressSampling(false)
            }
        }
    }

    func appear() {
        // The menu bar only needs line boundaries and the normal playback samples.
        if presentation == .desktop { setFineProgressSampling(true) }
        loadLyricsForCurrentTrack()
    }

    func disappear() {
        loadTask?.cancel()
        boundaryScheduler.cancel()
        setFineProgressSampling(false)
    }

    func currentTrackChanged() {
        loadLyricsForCurrentTrack(reloading: true)
    }

    private var tracksPlaybackTime: Bool {
        switch state {
        case .loading, .lyrics: return true
        case .idle, .empty, .failed: return hasTimedLyrics
        }
    }

    func playbackTimeChanged(_ time: TimeInterval) {
        guard loadedTrackId == playbackManager?.currentTrack?.id else {
            boundaryScheduler.cancel()
            return
        }
        guard hasTimedLyrics else {
            if tracksPlaybackTime { updateAnchor(at: time) }
            return
        }
        if boundaryScheduler.crossesBoundary(from: rendererSampleTime, to: time) {
            updateTimedDisplay(at: time)
        } else {
            updateAnchor(at: time)
        }
        resetLineBoundarySchedule(at: time)
    }

    func playbackStateChanged(isPlaying: Bool) {
        guard hasTimedLyrics else {
            guard tracksPlaybackTime else { return }
            playbackAnchor = playbackAnchor.reanchored(at: .now, isPlaying: isPlaying, upperBound: nil)
            return
        }
        guard loadedTrackId == playbackManager?.currentTrack?.id else {
            boundaryScheduler.cancel()
            return
        }
        let transitionTime = boundaryScheduler.transition(
            isPlaying: isPlaying
        ) { [weak self] boundaryTime in
            self?.updateTimedDisplay(at: boundaryTime)
        }
        updateTimedDisplay(at: transitionTime)
    }

    private func loadLyricsForCurrentTrack(reloading: Bool = false) {
        loadTask?.cancel()
        boundaryScheduler.cancel()
        guard let playbackManager, let libraryManager else {
            state = .failed
            return
        }

        guard let track = playbackManager.currentTrack else {
            loadedTrackId = nil
            lyricLines = []
            hasTimedLyrics = false
            state = .idle
            return
        }

        if !reloading, loadedTrackId == track.id, !lyricLines.isEmpty {
            publishLoadedLines(for: playbackManager.playbackProgressState.currentTime)
            return
        }

        // A boundary can advance past the last progress sample before a pause.
        // Keep that precise playhead through same-track reloads, including the async read.
        if !reloading || loadedTrackId != track.id || !tracksPlaybackTime {
            updateAnchor(at: playbackManager.playbackProgressState.currentTime)
        }
        loadedTrackId = track.id

        if let cached = LyricsStore.shared.cachedLyrics(for: track.id) {
            lyricLines = cached.lines
            hasTimedLyrics = cached.hasTimed
            publishLoadedLines(for: playbackAnchor.time(at: .now, upperBound: nil))
            return
        }

        lyricLines = []
        hasTimedLyrics = false
        state = .loading

        loadTask = Task { [weak self, weak libraryManager, weak playbackManager] in
            guard let self, let libraryManager, let playbackManager else { return }
            do {
                let result = try await LyricsStore.shared.lyrics(
                    for: track,
                    using: libraryManager.databaseManager.dbQueue
                )

                guard !Task.isCancelled else { return }
                guard playbackManager.currentTrack?.id == track.id else { return }

                self.lyricLines = result.lines
                self.hasTimedLyrics = result.hasTimed
                self.publishLoadedLines(for: self.playbackAnchor.time(at: .now, upperBound: nil))
            } catch {
                guard !Task.isCancelled else { return }
                guard playbackManager.currentTrack?.id == track.id else { return }
                self.lyricLines = []
                self.hasTimedLyrics = false
                self.boundaryScheduler.cancel()
                self.state = .failed
            }
        }
    }

    private func publishLoadedLines(for time: TimeInterval) {
        boundaryScheduler.setLines(hasTimedLyrics ? lyricLines : [])
        if hasTimedLyrics {
            updateTimedDisplay(at: time)
        } else if presentation == .desktop, let lines = DesktopLyricsLineSelection.plainDisplayLines(lines: lyricLines) {
            updateAnchor(at: time)
            state = .lyrics(lines)
        } else {
            state = .empty
        }
        resetLineBoundarySchedule(at: time)
    }

    private func updateAnchor(at time: TimeInterval) {
        playbackAnchor = KaraokePlaybackTimeAnchor(
            sampleTime: time, sampleInstant: .now, isPlaying: playbackManager?.isPlaying == true
        )
    }

    private func updateTimedDisplay(at time: TimeInterval) {
        guard loadedTrackId == playbackManager?.currentTrack?.id else {
            boundaryScheduler.cancel()
            return
        }
        updateAnchor(at: time)
        if presentation == .menuBar {
            // Never preview a future line during the intro or a blank interval.
            let index = TrackLyricsLineSelection.currentIndex(in: lyricLines, at: time, holdPreviousLine: true)
            state = lyricLines.indices.contains(index)
                ? .lyrics(DesktopLyricsDisplayLines(current: lyricLines[index], next: nil))
                : .empty
        } else if let lines = DesktopLyricsLineSelection.syncedDisplayLines(
            lines: lyricLines,
            at: time,
            gapBehavior: .holdPreviousLine
        ) {
            state = .lyrics(lines)
        } else {
            state = .empty
        }
    }

    private func resetLineBoundarySchedule(at sampleTime: TimeInterval) {
        guard hasTimedLyrics, let playbackManager else {
            boundaryScheduler.cancel()
            return
        }
        boundaryScheduler.reset(
            sampleTime: sampleTime,
            isPlaying: playbackManager.isPlaying
        ) { [weak self] boundaryTime in
            self?.updateTimedDisplay(at: boundaryTime)
        }
    }

    private func setFineProgressSampling(_ enabled: Bool) {
        guard enabled != isSampling else { return }
        playbackManager?.setFineProgressSampling(enabled)
        isSampling = enabled
    }
}
