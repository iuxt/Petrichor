import AppKit
import QuartzCore
import SwiftUI

struct TrackLyricsView: View {
    let onClose: () -> Void
    @EnvironmentObject private var playbackManager: PlaybackManager
    @State private var searchRequest: LyricsSearchRequest?
    @State private var displayedLyricsSource: LyricsSource?

    @AppStorage("sidePanelLyricsFontName")
    private var sidePanelLyricsFontName = LyricsFontSettings.systemFontName

    @AppStorage("sidePanelLyricsFontSize")
    private var sidePanelLyricsFontSize = LyricsFontSettings.sidePanelFontSize

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            TrackLyricsContent(
                fontName: sidePanelLyricsFontName == LyricsFontSettings.systemFontName ? nil : sidePanelLyricsFontName,
                fontSize: CGFloat(sidePanelLyricsFontSize),
                usesSidePanelStyle: true
            )
        }
        .sheet(item: $searchRequest) { LyricsSearchSheet(track: $0.track) }
        .onPreferenceChange(LyricsSourcePreferenceKey.self) { displayedLyricsSource = $0 }
    }

    private var lyricsFormatLabel: String? {
        switch displayedLyricsSource {
        case .some(.ttml): "TTML"
        case .some(.ksc): "KSC"
        case .some(.lrc): "LRC"
        case .some(.srt): "SRT"
        case .some(.embedded): String(appLocalized: "Embedded Lyrics")
        case .some(.none), nil: nil
        }
    }

    // MARK: - Header
    private var header: some View {
        ListHeader(opaque: true) {
            HStack(spacing: 12) {
                Button(action: onClose) {
                    Image(systemName: Icons.xmarkCircleFill)
                        .font(.system(size: 16))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)

                Text("Lyrics")
                    .headerTitleStyle()

                if let lyricsFormatLabel {
                    Text(verbatim: lyricsFormatLabel)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.primary.opacity(0.05), in: Capsule())
                }
            }
            Spacer()
            Button {
                if let track = playbackManager.currentTrack { searchRequest = LyricsSearchRequest(track: track) }
            } label: {
                Image(systemName: "text.magnifyingglass")
            }
            .buttonStyle(.plain)
            .help(String(appLocalized: "Search Lyrics Online..."))
            .accessibilityLabel(String(appLocalized: "Search Lyrics Online..."))
            .disabled(playbackManager.currentTrack == nil)
        }
    }
}

private extension Array where Element == LyricLine {
    func shiftingTiming(by offset: TimeInterval) -> [LyricLine] {
        guard offset != 0 else { return self }
        return map { line in
            var shifted = LyricLine(text: line.text, startTime: line.startTime + offset,
                                    endTime: line.endTime.map { $0 + offset },
                                    timingSegments: line.timingSegments, duetSide: line.duetSide)
            shifted.id = line.id
            return shifted
        }
    }
}

private struct LyricsTimingRequest: Identifiable, Sendable {
    let id = UUID()
    let trackID: UUID
    let audioURL: URL
    let fileURL: URL
    let source: LyricsSource
    let accessURL: URL?
    var isSharedCueLyrics = false
}

private struct LyricsTimingAdjustmentSheet: View {
    let request: LyricsTimingRequest
    let lyricLines: [LyricLine]
    let isKaraokeLyrics: Bool
    @Binding var previewOffset: TimeInterval
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var playbackManager: PlaybackManager
    @State private var snapshot: LyricsTimingAdjuster.Snapshot?
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var minimumOffset: Double {
        max(-10, -floor((snapshot?.minimumTime ?? 0) * 10) / 10)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Adjust Lyrics Timing")
                .font(.headline)
            Text("Positive values delay the lyrics. Changes are previewed during playback and written to the lyric file only when you save.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if request.isSharedCueLyrics {
                Text(String(appLocalized: "This lyrics file is shared by the CUE album. Changes affect every track using it."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 16) {
                Text("Timing offset")
                Spacer()
                Stepper(value: $previewOffset, in: minimumOffset...10, step: 0.1) {
                    Text(verbatim: String(format: "%+.1f s", previewOffset))
                        .monospacedDigit()
                        .frame(minWidth: 65, alignment: .trailing)
                }
                .disabled(snapshot == nil || isSaving)
            }

            Text("Live Preview")
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 14) {
                Button {
                    _ = playbackManager.isPlaying
                        ? playbackManager.requestPause()
                        : playbackManager.requestPlay()
                } label: {
                    Image(systemName: playbackManager.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(playbackManager.isPlaying ? String(appLocalized: "Pause") : String(appLocalized: "Play"))
                .accessibilityLabel(playbackManager.isPlaying ? String(appLocalized: "Pause") : String(appLocalized: "Play"))

                NowPlayingProgressBar(accent: .accentColor, neutral: .primary, scale: 1.2)
                    .accessibilityLabel(String(appLocalized: "Seek to Position"))
            }
            .disabled(playbackManager.currentTrack?.id != request.trackID)

            TrackLyricsDisplay(
                lyricLines: lyricLines.shiftingTiming(by: previewOffset),
                lyricsTrackID: request.trackID,
                hasTimedLyrics: true,
                isKaraokeLyrics: isKaraokeLyrics,
                fontName: nil,
                fontSize: 16,
                activeColor: .primary,
                inactiveColor: .secondary,
                usesSidePanelStyle: true,
                usesImmersiveStyle: false
            )
            .frame(height: 180)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

            if let errorMessage {
                Text(verbatim: errorMessage)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button(String(appLocalized: "Cancel")) { dismiss() }
                    .disabled(isSaving)
                Button(String(appLocalized: "Save")) { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(snapshot == nil || isSaving || abs(previewOffset) < 0.000_001)
            }
        }
        .padding(22)
        .frame(width: 440)
        .task(id: request.id) {
            do {
                snapshot = try await Task.detached(priority: .userInitiated) {
                    try LyricsTimingAdjuster.load(at: request.fileURL, source: request.source,
                                                  accessURL: request.accessURL)
                }.value
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func save() {
        guard let snapshot else { return }
        isSaving = true
        errorMessage = nil
        let offset = previewOffset
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    try LyricsTimingAdjuster.save(snapshot, at: request.fileURL, source: request.source,
                                                  offset: offset, accessURL: request.accessURL)
                }.value
                onSaved()
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSaving = false
            }
        }
    }
}

// MARK: - Lyrics Content (header-less, reusable)

/// The lyrics display (loading / empty / synced scroll) without any header
/// chrome, so it can be hosted inside a custom shell (e.g. the mini player) as
/// well as the main TrackLyricsView. Self-manages loading and line sync.
struct TrackLyricsContent: View {
    private struct LyricsDeletionRequest {
        let track: Track
        let source: LyricsSource
        let fileURL: URL
        let isShared: Bool
    }

    /// Optional font family for lyric lines. A nil value uses the system font.
    var fontName: String? = nil
    /// Font size for lyric lines. Larger hosts (e.g. immersive mode) pass a bigger
    /// value; defaults preserve the compact main-window / mini-player sizing.
    var fontSize: CGFloat = 14
    /// Color for the active (or, for untimed lyrics, every) line.
    var activeColor: Color = .primary
    /// Color for inactive lines.
    var inactiveColor: Color = .secondary
    /// Roomier typography and a stable highlight for the main-window sidebar.
    var usesSidePanelStyle = false
    /// Large, leading-aligned lines with a soft focus around the current line.
    var usesImmersiveStyle = false

    @EnvironmentObject var libraryManager: LibraryManager
    @EnvironmentObject var playbackManager: PlaybackManager

    @State private var lyricLines: [LyricLine] = []
    @State private var lyricsSource: LyricsSource = .none
    @State private var loadedLyricsFileURL: URL?
    @State private var availableLanguages: [LyricLanguage] = [.original]
    @State private var selectedLanguage: LyricLanguage = .original
    @State private var lyricsTrackID: UUID?
    @State private var isLoading = true
    @State private var fetchFailed = false
    @State private var loadGeneration = UUID()
    @State private var searchRequest: LyricsSearchRequest?
    @State private var deletionRequest: LyricsDeletionRequest?
    @State private var timingRequest: LyricsTimingRequest?
    @State private var timingPreviewOffset: TimeInterval = 0
    @State private var hasTimedLyrics: Bool = false
    @State private var isKaraokeLyrics = false

    private var currentTrack: Track? {
        playbackManager.currentTrack
    }

    private var currentLyricsFileURL: URL? {
        guard let currentTrack, lyricsTrackID == currentTrack.id else { return nil }
        return loadedLyricsFileURL
    }

    private var isSharedCueLyrics: Bool {
        guard let currentTrack, currentTrack.cueSegment != nil, let fileURL = currentLyricsFileURL else { return false }
        return fileURL != lyricsSource.sidecarURL(for: currentTrack.lyricsFileTarget.lookupURL)
    }

    var body: some View {
        Group {
            if isLoading {
                loadingView
            } else if lyricLines.isEmpty {
                emptyLyricsView
            } else {
                TrackLyricsDisplay(
                    lyricLines: lyricLines.shiftingTiming(by: timingPreviewOffset),
                    lyricsTrackID: lyricsTrackID,
                    hasTimedLyrics: hasTimedLyrics,
                    isKaraokeLyrics: isKaraokeLyrics,
                    fontName: fontName,
                    fontSize: fontSize,
                    activeColor: activeColor,
                    inactiveColor: inactiveColor,
                    usesSidePanelStyle: usesSidePanelStyle,
                    usesImmersiveStyle: usesImmersiveStyle
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preference(
            key: LyricsSourcePreferenceKey.self,
            value: !isLoading && !lyricLines.isEmpty && lyricsTrackID == currentTrack?.id
                ? lyricsSource : nil
        )
        .contentShape(Rectangle())
        .contextMenu {
            Button(String(appLocalized: "Download Lyrics..."), systemImage: "text.magnifyingglass") {
                if let track = currentTrack { searchRequest = LyricsSearchRequest(track: track) }
            }
            .disabled(currentTrack == nil)

            Button(String(appLocalized: "Reload Lyrics"), systemImage: "arrow.clockwise") {
                guard let track = currentTrack else { return }
                LyricsStore.shared.reload(for: track.url)
            }
            .disabled(currentTrack == nil)

            LyricsLanguageMenu(
                availableLanguages: availableLanguages,
                selectedLanguage: selectedLanguage
            )

            Button(String(appLocalized: "Copy All Lyrics"), systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(lyricLines.map(\.text).joined(separator: "\n"), forType: .string)
            }
            .disabled(lyricLines.isEmpty || lyricsTrackID != currentTrack?.id)

            Button(String(appLocalized: "Adjust Lyrics Timing..."), systemImage: "clock.arrow.circlepath") {
                guard let track = currentTrack, let fileURL = currentLyricsFileURL else { return }
                timingRequest = LyricsTimingRequest(trackID: track.id, audioURL: track.url,
                                                    fileURL: fileURL, source: lyricsSource,
                                                    accessURL: timingAccessURL(for: fileURL),
                                                    isSharedCueLyrics: isSharedCueLyrics)
            }
            .disabled(lyricLines.isEmpty || currentLyricsFileURL == nil)

            if let currentLyricsFileURL {
                Button(String(appLocalized: "Reveal Lyrics in Finder"), systemImage: "finder") {
                    NSWorkspace.shared.selectFile(currentLyricsFileURL.path, inFileViewerRootedAtPath: "")
                }
            }

            Divider()
            Button(String(appLocalized: "Delete Current Lyrics..."), systemImage: "trash", role: .destructive) {
                guard let track = currentTrack, let fileURL = currentLyricsFileURL else { return }
                deletionRequest = LyricsDeletionRequest(track: track, source: lyricsSource, fileURL: fileURL, isShared: isSharedCueLyrics)
            }
            .disabled(currentLyricsFileURL == nil)
        }
        .onAppear {
            loadLyricsForCurrentTrack()
            // Sample the playhead at 0.5s while lyrics are on screen for tight
            // line highlighting; the rate drops back to 1s when this view closes.
            playbackManager.setFineProgressSampling(true)
        }
        .sheet(item: $searchRequest) { LyricsSearchSheet(track: $0.track) }
        .sheet(item: $timingRequest, onDismiss: { timingPreviewOffset = 0 }) { request in
            LyricsTimingAdjustmentSheet(request: request, lyricLines: lyricLines,
                                        isKaraokeLyrics: isKaraokeLyrics,
                                        previewOffset: $timingPreviewOffset) {
                timingPreviewOffset = 0
                LyricsStore.shared.invalidate(for: request.audioURL)
                NotificationCenter.default.post(name: .downloadedLyricsDidChange, object: request.audioURL)
            }
        }
        .alert(String(appLocalized: "Move current lyrics to Trash?"), isPresented: Binding(
            get: { deletionRequest != nil },
            set: { if !$0 { deletionRequest = nil } }
        )) {
            Button(String(appLocalized: "Move to Trash"), role: .destructive) {
                guard let request = deletionRequest else { return }
                deletionRequest = nil
                Task {
                    do {
                        try await TrackTrashManager.moveLyricsToTrash(for: request.track, source: request.source, fileURL: request.fileURL)
                        LyricsStore.shared.invalidate(for: request.track.url)
                        NotificationCenter.default.post(name: .downloadedLyricsDidChange, object: request.track.url)
                        NotificationManager.shared.addMessage(.info, String(appLocalized: "Lyrics moved to Trash"))
                    } catch {
                        NotificationManager.shared.addMessage(.error, String.localizedStringWithFormat(
                            String(appLocalized: "Could not move lyrics to Trash: %1$@"), error.localizedDescription
                        ))
                    }
                }
            }
            Button(String(appLocalized: "Cancel"), role: .cancel) { deletionRequest = nil }
        } message: {
            Text(verbatim: (deletionRequest?.fileURL.lastPathComponent ?? "") +
                 (deletionRequest?.isShared == true ? "\n" + String(appLocalized: "This lyrics file is shared by the CUE album. Changes affect every track using it.") : ""))
        }
        .onReceive(NotificationCenter.default.publisher(for: .downloadedLyricsDidChange)) { notification in
            guard let url = notification.object as? URL,
                  url.standardizedFileURL == currentTrack?.url.standardizedFileURL else { return }
            loadLyricsForCurrentTrack()
        }
        .onReceive(NotificationCenter.default.publisher(for: .lyricsScriptPreferenceDidChange)) { _ in
            // The store dropped its cache in the same notification pass, so a
            // plain reload reparses in the newly selected script.
            loadLyricsForCurrentTrack()
        }
        .onDisappear {
            playbackManager.setFineProgressSampling(false)
        }
        .onChange(of: playbackManager.currentTrack?.id) { _, _ in
            timingRequest = nil
            timingPreviewOffset = 0
            loadLyricsForCurrentTrack()
        }
    }

    // MARK: - Loading View
    private var loadingView: some View {
        VStack(spacing: 12) {
            ForEach([170.0, 130.0, 190.0, 110.0], id: \.self) { width in
                Capsule()
                    .fill(inactiveColor)
                    .frame(width: width, height: 13)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A gently pulsing skeleton of lyric lines. PhaseAnimator loops on its own
        // while visible (no extra @State) and restarts each time loading reappears.
        .phaseAnimator(
            [0.3, 0.7],
            content: { view, opacity in
                view.opacity(opacity)
            },
            animation: { _ in .easeInOut(duration: 0.85) }
        )
        .accessibilityLabel("Loading lyrics")
    }

    // MARK: - Empty Lyrics View
    private var emptyLyricsView: some View {
        VStack(spacing: 16) {
            Image(Icons.customLyrics)
                .font(.system(size: 48))
                .foregroundColor(activeColor)

            Text("No Lyrics Available")
                .font(.headline)
                .foregroundColor(activeColor)

            Button(String(appLocalized: "Search Lyrics Online...")) {
                if let track = currentTrack { searchRequest = LyricsSearchRequest(track: track) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(currentTrack == nil)

            if fetchFailed {
                Button {
                    guard let track = currentTrack else { return }
                    LyricsStore.shared.reload(for: track.url)
                } label: {
                    Label("Retry", systemImage: Icons.arrowClockwise)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Helper Methods

    private func timingAccessURL(for audioURL: URL) -> URL? {
        let path = audioURL.standardizedFileURL.path
        guard let folder = libraryManager.folders
            .filter({ path.hasPrefix($0.url.standardizedFileURL.path + "/") })
            .max(by: { $0.url.path.count < $1.url.path.count }) else { return nil }
        guard let bookmark = folder.bookmarkData else { return folder.url }
        var stale = false
        return (try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope],
                         relativeTo: nil, bookmarkDataIsStale: &stale)) ?? folder.url
    }

    private func loadLyricsForCurrentTrack() {
        let generation = UUID()
        loadGeneration = generation
        guard let track = currentTrack else {
            lyricLines = []
            lyricsSource = .none
            loadedLyricsFileURL = nil
            availableLanguages = [.original]
            selectedLanguage = .original
            lyricsTrackID = nil
            hasTimedLyrics = false
            isKaraokeLyrics = false
            isLoading = false
            fetchFailed = false
            return
        }

        let loadedTrackId = track.id

        if let cached = LyricsStore.shared.cachedLyrics(for: loadedTrackId) {
            lyricLines = cached.lines
            lyricsSource = cached.source
            loadedLyricsFileURL = cached.fileURL
            availableLanguages = cached.availableLanguages
            selectedLanguage = cached.selectedLanguage
            lyricsTrackID = loadedTrackId
            hasTimedLyrics = cached.hasTimed
            isKaraokeLyrics = cached.isKaraoke
            isLoading = false
            fetchFailed = false
            return
        }

        isLoading = true
        lyricLines = []
        lyricsSource = .none
        loadedLyricsFileURL = nil
        availableLanguages = [.original]
        selectedLanguage = .original
        lyricsTrackID = nil
        fetchFailed = false
        hasTimedLyrics = false   // Reset until we know
        isKaraokeLyrics = false

        Task {
            do {
                // Shared cache + single-flight: concurrent lyrics views (main window,
                // mini player, immersive, desktop) for the same track load only once.
                let result = try await LyricsStore.shared.lyrics(
                    for: track,
                    using: libraryManager.databaseManager.dbQueue
                )

                await MainActor.run {
                    guard currentTrack?.id == loadedTrackId, loadGeneration == generation else { return }
                    lyricLines = result.lines
                    lyricsSource = result.source
                    loadedLyricsFileURL = result.fileURL
                    availableLanguages = result.availableLanguages
                    selectedLanguage = result.selectedLanguage
                    lyricsTrackID = loadedTrackId
                    hasTimedLyrics = result.hasTimed
                    isKaraokeLyrics = result.isKaraoke
                    isLoading = false
                    fetchFailed = false
                }
            } catch {
                await MainActor.run {
                    guard currentTrack?.id == loadedTrackId, loadGeneration == generation else { return }
                    lyricLines = []
                    lyricsSource = .none
                    loadedLyricsFileURL = nil
                    availableLanguages = [.original]
                    selectedLanguage = .original
                    lyricsTrackID = nil
                    hasTimedLyrics = false
                    isKaraokeLyrics = false
                    isLoading = false
                    fetchFailed = true
                }
            }
        }
    }
}

/// Owns playback-driven highlighting and scrolling so progress samples do
/// not rebuild the native context menu attached to TrackLyricsContent.
private struct TrackLyricsDisplay: View {
    let lyricLines: [LyricLine]
    let lyricsTrackID: UUID?
    let hasTimedLyrics: Bool
    let isKaraokeLyrics: Bool
    let fontName: String?
    let fontSize: CGFloat
    let activeColor: Color
    let inactiveColor: Color
    let usesSidePanelStyle: Bool
    let usesImmersiveStyle: Bool

    @EnvironmentObject private var playbackManager: PlaybackManager
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("sidePanelLyricsHighlight") private var sidePanelLyricsHighlight = true
    @State private var currentLineIndex = -1
    @State private var scrollIndex = -1
    @State private var isBrowsing = false
    @State private var updates = RowUpdates()
    @StateObject private var boundaryScheduler = KaraokeLineBoundaryScheduler()

    // Track reads per row so playback samples only refresh active karaoke
    // and duet rows, and scroll compensation only refreshes nearby rows.
    @MainActor @Observable
    final class RowUpdates {
        var sampledPlaybackTime: TimeInterval = 0
        var lastScrolledTrackID: UUID?
        var immersiveScrollDisplacement: CGFloat = 0
    }

    // MARK: - Lyrics Content with Conditional Synced Highlight
    var body: some View {
        GeometryReader { geometry in
            lyricsScrollView(viewportSize: geometry.size)
        }
        .onAppear { refreshPlaybackSample() }
        .onChange(of: lyricLines) { _, _ in refreshPlaybackSample() }
        .onChange(of: lyricsTrackID) { _, _ in
            isBrowsing = false
            refreshPlaybackSample()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("PlayerDidSeek"))) { _ in
            isBrowsing = false
        }
        .onDisappear {
            isBrowsing = false
            boundaryScheduler.cancel()
        }
        .onChange(of: playbackManager.isPlaying) { _, isPlaying in
            transitionLineBoundarySchedule(isPlaying: isPlaying)
        }
        .onReceive(playbackManager.playbackProgressState.$currentTime) { newTime in
            guard hasTimedLyrics else { return }
            let crossed = boundaryScheduler.crossesBoundary(from: updates.sampledPlaybackTime, to: newTime)
            if crossed || isKaraokeLyrics {
                updates.sampledPlaybackTime = newTime
            }
            if crossed { updateCurrentLine(for: newTime) }
            resetLineBoundarySchedule(at: newTime)
        }
    }

    private func lyricsScrollView(viewportSize: CGSize) -> some View {
        let horizontalPadding: CGFloat = usesImmersiveStyle ? 8 : (usesSidePanelStyle ? 16 : 20)
        let contentWidth = max(1, viewportSize.width - horizontalPadding * 2)

        // Keep the full layout for accurate long-distance seeks, but limit the
        // motion and focus effects to rows near the visible area.
        let motionRange = Int(viewportSize.height / max(1, fontSize * 2)) + 2
        return ScrollView {
            VStack(spacing: usesImmersiveStyle ? fontSize * 0.85 : (usesSidePanelStyle ? 6 : fontSize * 0.7)) {
                ForEach(lyricLines.indices, id: \.self) { index in
                    let distance = abs(index - max(0, scrollIndex))
                    let appliesMotion = usesImmersiveStyle && hasTimedLyrics && !isBrowsing && distance <= motionRange
                    let displacement = appliesMotion ? updates.immersiveScrollDisplacement : 0
                    lyricRow(line: lyricLines[index], index: index, contentWidth: contentWidth,
                             appliesMotion: appliesMotion)
                        // Compensate for the native scroll immediately, then let
                        // each row catch up and settle into place.
                        // The anchor stays outside these transforms so wrapping
                        // and duet rows are measured at their layout positions.
                        // Keep the motion transaction out of text highlighting
                        // and karaoke timing.
                        .transaction { $0.animation = nil }
                        .modifier(ImmersiveLyricsRowMotion(displacement: displacement))
                        // Entering the motion range must not animate from the start of the song.
                        .animation(nil, value: appliesMotion)
                        .animation(appliesMotion && !reduceMotion
                            ? Animation(ImmersiveLyricsScrollAnimation())
                                .delay(Double(min(4, distance)) * 0.06)
                            : nil, value: displacement)
                        .background {
                            if hasTimedLyrics, !isBrowsing, max(0, scrollIndex) == index, let lyricsTrackID {
                                LyricsScrollAnchor(
                                    trackID: lyricsTrackID,
                                    lineIndex: scrollIndex,
                                    animated: scrollIndex >= 0 && !reduceMotion && updates.lastScrolledTrackID == lyricsTrackID,
                                    duration: LyricsScrollTiming.compactDuration(lines: lyricLines, index: scrollIndex),
                                    viewportAnchor: usesImmersiveStyle ? 0.4 : 0.5,
                                    usesRowMotion: usesImmersiveStyle
                                ) { displacement, animatesRows in
                                    var transaction = Transaction(animation: nil)
                                    transaction.disablesAnimations = !animatesRows
                                    withTransaction(transaction) {
                                        updates.immersiveScrollDisplacement += displacement
                                    }
                                    updates.lastScrolledTrackID = lyricsTrackID
                                }
                            }
                        }
                }
            }
            .padding(.horizontal, horizontalPadding)
            // Allow the first and last lines to reach the same focus position.
            .padding(.top, usesImmersiveStyle ? viewportSize.height * 0.4 : (usesSidePanelStyle ? 28 : 20))
            .padding(.bottom, usesImmersiveStyle ? viewportSize.height * 0.6 : (usesSidePanelStyle ? 28 : 20))
            .frame(maxWidth: .infinity)
            .textSelection(.disabled)
            .background {
                if hasTimedLyrics {
                    LyricsScrollObserver(isBrowsing: $isBrowsing)
                }
            }
        }
        .scrollIndicators(usesImmersiveStyle ? .hidden : .automatic)
        .mask {
            if usesImmersiveStyle {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.25), location: 0.06),
                    .init(color: .black.opacity(0.75), location: 0.14),
                    .init(color: .black, location: 0.24),
                    .init(color: .black, location: 0.72),
                    .init(color: .black.opacity(0.65), location: 0.86),
                    .init(color: .black.opacity(0.2), location: 0.95),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            } else if usesSidePanelStyle && !reduceTransparency {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.045),
                    .init(color: .black, location: 0.955),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            } else {
                Rectangle()
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if hasTimedLyrics && isBrowsing {
                Button {
                    isBrowsing = false
                } label: {
                    Image(systemName: "scope")
                        .frame(width: 30, height: 30)
                        .background(.regularMaterial, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Return to current lyric")
                .accessibilityLabel("Return to current lyric")
                .padding(12)
            }
        }
    }

    @ViewBuilder
    private func lyricRow(line: LyricLine, index: Int, contentWidth: CGFloat, appliesMotion: Bool) -> some View {
        let row = lyricRowContent(line: line, index: index, contentWidth: contentWidth, appliesMotion: appliesMotion)
        if (usesImmersiveStyle || usesSidePanelStyle) && hasTimedLyrics && !line.text.isEmpty {
            Button {
                isBrowsing = false
                playbackManager.seekTo(time: max(0, line.startTime))
            } label: {
                row.contentShape(Rectangle())
            }
            .buttonStyle(LyricsRowButtonStyle(tint: activeColor))
        } else {
            row
        }
    }

    private func lyricRowContent(line: LyricLine, index: Int, contentWidth: CGFloat, appliesMotion: Bool) -> some View {
        let isCurrent = hasTimedLyrics && (currentLineIndex == index ||
            (line.duetSide != nil && line.isActive(at: updates.sampledPlaybackTime)))
        let alignment: Alignment = usesImmersiveStyle && line.duetSide == nil ? .leading : line.frameAlignment
        let textAlignment: TextAlignment = usesImmersiveStyle && line.duetSide == nil ? .leading : line.swiftUITextAlignment
        let horizontalPadding: CGFloat = usesSidePanelStyle ? 12 : 0
        // Reserve space on the opposite side so long duet lines wrap within their voice's area.
        let maximumTextWidth = (usesImmersiveStyle || usesSidePanelStyle) && line.duetSide != nil
            ? max(1, contentWidth - horizontalPadding * 2) * 0.75 : .infinity

        return Group {
            if isCurrent, line.timingSegments?.isEmpty == false {
                KaraokeLyricText(
                    line: line,
                    sampleTime: updates.sampledPlaybackTime,
                    isPlaying: playbackManager.isPlaying,
                    fontName: fontName,
                    fontSize: fontSize,
                    fontWeight: usesSidePanelStyle ? .semibold : .bold,
                    activeColor: activeColor,
                    inactiveColor: inactiveColor,
                    lineSpacing: lyricLineSpacing,
                    textAlignment: usesImmersiveStyle && line.duetSide == nil ? .left : nil,
                    usesWordLift: usesImmersiveStyle
                )
                .frame(maxWidth: .infinity, alignment: alignment)
                .scaleEffect(usesSidePanelStyle || usesImmersiveStyle ? 1 : 1.1)
                .multilineTextAlignment(textAlignment)
            } else {
                Text(line.text.isEmpty ? " " : line.text)
                    .font(lyricsFont(weight: usesImmersiveStyle ? .bold : (usesSidePanelStyle
                        ? (isCurrent ? .semibold : .medium)
                        : (isCurrent ? .bold : .regular))))
                    .scaleEffect(isCurrent && !usesSidePanelStyle && !usesImmersiveStyle ? 1.1 : 1.0)
                    .foregroundColor(isCurrent || ((usesSidePanelStyle || usesImmersiveStyle) && !hasTimedLyrics)
                        ? activeColor : inactiveColor)
                    .multilineTextAlignment(textAlignment)
                    .lineSpacing(lyricLineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: alignment)
                    .padding(.vertical, usesImmersiveStyle ? KaraokeWordLift.maximumOffset(fontSize: fontSize) : 0)
            }
        }
        .frame(maxWidth: maximumTextWidth, alignment: alignment)
        .frame(maxWidth: .infinity, alignment: alignment)
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, usesImmersiveStyle ? fontSize * 0.4 : (usesSidePanelStyle ? 10 : 0))
        .background {
            if usesSidePanelStyle && sidePanelLyricsHighlight && isCurrent && !line.text.isEmpty {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08))
            }
        }
        // Scope the transition to visual focus; lyric timing, word fill and
        // native scrolling continue to update independently.
        .animation(appliesMotion && !reduceMotion ? .easeInOut(duration: 0.3) : nil) { content in
            content
                .blur(radius: appliesMotion ? immersiveBlurRadius(index: index, isCurrent: isCurrent) : 0)
                .opacity(immersiveOpacity(index: index, isCurrent: isCurrent))
        }
    }

    private func immersiveBlurRadius(index: Int, isCurrent: Bool) -> CGFloat {
        guard usesImmersiveStyle, hasTimedLyrics, !isCurrent, !reduceTransparency else { return 0 }
        let distance = min(5, max(1, CGFloat(abs(index - max(0, currentLineIndex)))))
        // A restrained radius preserves the shape of the letters. Use opacity
        // for depth rather than smearing distant lines into large bright blobs.
        let fontScale = min(1.3, max(0.85, fontSize / 36))
        return (0.8 + (distance - 1) * 0.45) * fontScale
    }

    private func immersiveOpacity(index: Int, isCurrent: Bool) -> Double {
        guard usesImmersiveStyle, hasTimedLyrics, !isCurrent, !isBrowsing, !reduceTransparency else { return 1 }
        let distance = min(5, max(1, abs(index - max(0, currentLineIndex))))
        let nearestOpacity = index < currentLineIndex ? 0.7 : 0.88
        return max(0.18, nearestOpacity - Double(distance - 1) * 0.14)
    }

    private var lyricLineSpacing: CGFloat {
        usesImmersiveStyle ? fontSize * 0.18 : (usesSidePanelStyle ? max(6, fontSize * 0.4) : 6)
    }

    private func lyricsFont(weight: Font.Weight) -> Font {
        if let fontName {
            return .custom(fontName, size: fontSize).weight(weight)
        }
        return .system(size: fontSize, weight: weight)
    }

    private func refreshPlaybackSample() {
        boundaryScheduler.setLines(hasTimedLyrics ? lyricLines : [])
        updates.sampledPlaybackTime = playbackManager.playbackProgressState.currentTime
        updateCurrentLine(for: updates.sampledPlaybackTime)
        resetLineBoundarySchedule(at: updates.sampledPlaybackTime)
    }

    /// Determine the current lyric line based on playback time.
    /// Only executed for timed lyrics; for untimed lyrics this does nothing.
    private func updateCurrentLine(for time: TimeInterval) {
        guard hasTimedLyrics, !lyricLines.isEmpty else { return }

        let newIndex = TrackLyricsLineSelection.currentIndex(
            in: lyricLines,
            at: time,
            holdPreviousLine: usesImmersiveStyle
        )

        // Compact views clear their highlight during gaps. Keep a separate
        // scroll target so returning to the intro always restores the top.
        let target = newIndex >= 0 ? newIndex : (lyricLines.lastIndex { $0.startTime <= time } ?? -1)
        if scrollIndex != target {
            scrollIndex = target
        }
        if newIndex != currentLineIndex {
            currentLineIndex = newIndex
        }
    }

    private func resetLineBoundarySchedule(at sampleTime: TimeInterval) {
        guard hasTimedLyrics else {
            boundaryScheduler.cancel()
            return
        }
        boundaryScheduler.reset(
            sampleTime: sampleTime,
            isPlaying: playbackManager.isPlaying
        ) { boundaryTime in
            updates.sampledPlaybackTime = boundaryTime
            updateCurrentLine(for: boundaryTime)
        }
    }

    private func transitionLineBoundarySchedule(isPlaying: Bool) {
        guard hasTimedLyrics else {
            boundaryScheduler.cancel()
            return
        }
        let transitionTime = boundaryScheduler.transition(
            isPlaying: isPlaying
        ) { boundaryTime in
            updates.sampledPlaybackTime = boundaryTime
            updateCurrentLine(for: boundaryTime)
        }
        updates.sampledPlaybackTime = transitionTime
        updateCurrentLine(for: transitionTime)
    }
}

private struct LyricsLanguageMenu: View {
    let availableLanguages: [LyricLanguage]
    let selectedLanguage: LyricLanguage
    @Environment(\.locale) private var locale

    var body: some View {
        Menu {
            ForEach(availableLanguages) { language in
                Toggle(isOn: Binding(
                    get: { selectedLanguage == language },
                    set: { isSelected in
                        if isSelected { LyricsScriptSettings.shared.selectLanguage(language) }
                    }
                )) {
                    languageTitle(language)
                }
            }
        } label: {
            Label(String(appLocalized: "Lyrics Language"), systemImage: "character.textbox")
        }
    }

    @ViewBuilder
    private func languageTitle(_ language: LyricLanguage) -> some View {
        if let tag = language.languageTag {
            switch tag {
            case "zh-hans": Text("Simplified Chinese")
            case "zh-hant": Text("Traditional Chinese")
            default: Text(verbatim: locale.localizedString(forIdentifier: tag) ?? tag)
            }
        } else {
            Text("Original Script")
        }
    }
}

private struct LyricsSourcePreferenceKey: PreferenceKey {
    static var defaultValue: LyricsSource? = nil

    static func reduce(value: inout LyricsSource?, nextValue: () -> LyricsSource?) {
        value = nextValue()
    }
}

/// Keep the immediate layout compensation separate from the interpolated
/// displacement. Two opposing offset modifiers can collapse to zero before
/// SwiftUI animates them; this modifier preserves the row's motion.
private struct ImmersiveLyricsRowMotion: AnimatableModifier {
    let displacement: CGFloat
    private var animatedDisplacement: CGFloat

    init(displacement: CGFloat) {
        self.displacement = displacement
        animatedDisplacement = displacement
    }

    var animatableData: CGFloat {
        get { animatedDisplacement }
        set { animatedDisplacement = newValue }
    }

    func body(content: Content) -> some View {
        content.offset(y: displacement - animatedDisplacement)
    }
}

private struct ImmersiveLyricsScrollAnimation: CustomAnimation {
    // Ease into each change of direction and finish the small upward return at rest.
    static let timeline = KeyframeTimeline(initialValue: 0.0) {
        CubicKeyframe(0.60, duration: 0.20, startVelocity: 0, endVelocity: 3.5)
        CubicKeyframe(1.084, duration: 0.34, startVelocity: 3.5, endVelocity: 0)
        CubicKeyframe(0.986, duration: 0.31, startVelocity: 0, endVelocity: 0)
        CubicKeyframe(1.0, duration: 0.23, startVelocity: 0, endVelocity: 0)
    }

    func animate<V: VectorArithmetic>(
        value: V, time: TimeInterval, context: inout AnimationContext<V>
    ) -> V? {
        guard time < Self.timeline.duration else { return nil }
        return value.scaled(by: Self.timeline.value(time: time))
    }
}

/// SwiftUI's ScrollViewReader can jump immediately on macOS even inside
/// withAnimation. Center the active row through the underlying clip view instead.
private struct LyricsScrollAnchor: NSViewRepresentable {
    let trackID: UUID
    let lineIndex: Int
    let animated: Bool
    let duration: Double
    var viewportAnchor: CGFloat = 0.5
    var usesRowMotion = false
    let onScroll: (_ displacement: CGFloat, _ animatesRows: Bool) -> Void

    func makeNSView(context: Context) -> LyricsScrollAnchorView {
        LyricsScrollAnchorView()
    }

    func updateNSView(_ view: LyricsScrollAnchorView, context: Context) {
        view.configure(self)
    }
}

@MainActor
private final class LyricsScrollAnchorView: NSView {
    private var target: LyricsScrollAnchor?
    private var scrollScheduled = false
    private var hasScrolled = false
    private var lastViewportSize: NSSize?

    func configure(_ anchor: LyricsScrollAnchor) {
        if target?.trackID != anchor.trackID || target?.lineIndex != anchor.lineIndex
            || target?.viewportAnchor != anchor.viewportAnchor {
            hasScrolled = false
        }
        target = anchor
        scheduleScroll()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        scheduleScroll()
    }

    override func layout() {
        super.layout()
        scheduleScroll()
    }

    private func scheduleScroll() {
        if hasScrolled, let scrollView = enclosingScrollView,
           scrollView.contentView.bounds.size != lastViewportSize {
            hasScrolled = false
        }
        guard !hasScrolled, !scrollScheduled, window != nil else { return }
        scrollScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scrollScheduled = false
            self?.scrollToCenter()
        }
    }

    private func scrollToCenter() {
        guard !hasScrolled, window != nil, let target, bounds.height > 0,
              let scrollView = enclosingScrollView,
              let documentView = scrollView.documentView else { return }

        let clipView = scrollView.contentView
        let viewportChanged = lastViewportSize != nil && lastViewportSize != clipView.bounds.size
        lastViewportSize = clipView.bounds.size
        let row = convert(bounds, to: documentView)
        let proposedOrigin = NSPoint(
            x: clipView.bounds.origin.x,
            y: target.lineIndex < 0 ? 0 : row.midY - clipView.bounds.height * target.viewportAnchor
        )
        let origin = clipView.constrainBoundsRect(NSRect(
            origin: proposedOrigin,
            size: clipView.bounds.size
        )).origin
        hasScrolled = true

        let displacement = origin.y - clipView.bounds.origin.y
        let shouldAnimate = target.animated && !viewportChanged
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && abs(displacement) < clipView.bounds.height * 0.75
        if target.usesRowMotion {
            target.onScroll(displacement, shouldAnimate)
        }
        if !target.usesRowMotion && shouldAnimate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = target.duration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                clipView.animator().setBoundsOrigin(origin)
            }
        } else {
            clipView.scroll(to: origin)
            scrollView.reflectScrolledClipView(clipView)
        }
        if !target.usesRowMotion { target.onScroll(0, false) }
    }
}

private struct LyricsRowButtonStyle: ButtonStyle {
    let tint: Color
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(configuration.isPressed ? 0.10 : (hovered ? 0.055 : 0)))
            }
            .onHover { hovered = $0 }
    }
}

/// AppKit's live scroll notifications distinguish user input from our own
/// clip-view positioning, including mouse wheels without gesture phases.
private struct LyricsScrollObserver: NSViewRepresentable {
    @Binding var isBrowsing: Bool

    func makeNSView(context: Context) -> ObserverView {
        ObserverView()
    }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.setBrowsing = { browsing in
            if isBrowsing != browsing { isBrowsing = browsing }
        }
    }

    @MainActor
    final class ObserverView: NSView {
        var setBrowsing: ((Bool) -> Void)?
        private var trackingScroll = false
        private var resumeTask: Task<Void, Never>?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            resumeTask?.cancel()
            trackingScroll = false
            guard window != nil, let scroll = enclosingScrollView else { return }
            for name in [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification,
                         NSScrollView.didEndLiveScrollNotification] {
                center.addObserver(self, selector: #selector(handleScroll), name: name, object: scroll)
            }
        }

        @objc private func handleScroll(_ notification: Notification) {
            resumeTask?.cancel()
            if notification.name == NSScrollView.willStartLiveScrollNotification {
                trackingScroll = true
            } else if notification.name == NSScrollView.didEndLiveScrollNotification {
                trackingScroll = false
            }
            setBrowsing?(true)
            guard !trackingScroll else { return }
            resumeTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                self?.setBrowsing?(false)
            }
        }
    }
}
