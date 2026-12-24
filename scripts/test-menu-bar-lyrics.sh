#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

# Compile the real status item, renderer and provider against an isolated playback fixture.
sed -n '/^enum Icons {/,/^}/p' Utilities/Constants.swift > "$tmp_dir/Icons.swift"
sed 's/private var statusItem:/private(set) var statusItem:/' Managers/MenuBarManager.swift > "$tmp_dir/MenuBarManager.swift"
cat > "$tmp_dir/Test.swift" <<'SWIFT'
import AppKit
import Combine

extension String {
    init(appLocalized value: String) { self = value }
}
extension Notification.Name {
    static let appLanguageDidChange = Self("language")
    static let downloadedLyricsDidChange = Self("reload")
    static let lyricsScriptPreferenceDidChange = Self("script")
}
enum Logger { static func info(_ message: String) {} }
class WindowManager { static let shared = WindowManager(); var mainWindow: NSWindow? }
struct Track {
    let id = UUID()
    let url = URL(fileURLWithPath: "/test/\(UUID()).flac")
    let title: String
    let artist = "演唱者"
    var displayArtist: String { artist }
}
@MainActor final class PlaybackManager {
    @Published var currentTrack: Track?
    let playbackProgressState = PlaybackProgressState()
    var isPlaying = false {
        didSet { NotificationCenter.default.post(name: .init("PlaybackStateChanged"), object: nil) }
    }
    func setFineProgressSampling(_ enabled: Bool) { fatalError("Unexpected sampling change") }
    func requestPlay() -> Bool { true }
    func requestPause() -> Bool { true }
}
class PlaylistManager {
    var isShuffleEnabled = false
    func toggleShuffle() {}
    func playNextTrack() {}
    func playPreviousTrack() {}
}
class LibraryManager {
    var databaseManager: LibraryManager { self }
    var dbQueue: Int { 0 }
}
@MainActor final class LyricsStore {
    struct Lyrics {
        let lines: [LyricLine]
        let hasTimed: Bool
    }
    static let shared = LyricsStore()
    var cached: [UUID: Lyrics] = [:]
    private(set) var pending: CheckedContinuation<Lyrics, Error>?
    func cachedLyrics(for id: UUID) -> Lyrics? { cached[id] }
    func lyrics(for track: Track, using dbQueue: Int) async throws -> Lyrics {
        try await withCheckedThrowingContinuation { pending = $0 }
    }
    func finish(_ lines: [LyricLine]) {
        pending!.resume(returning: Lyrics(lines: lines, hasTimed: !lines.isEmpty))
        pending = nil
    }
}

@main @MainActor struct Tests {
    static func pump(_ seconds: Double = 0.06) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let playback = PlaybackManager()
        let manager = MenuBarManager(
            playbackManager: playback, playlistManager: PlaylistManager(), libraryManager: LibraryManager()
        )
        func configure(enabled: Bool = true, keep: Bool = false, width: Double = 200,
                       scroll: Bool = true, fallback: Bool = true) {
            UserDefaults.standard.setVolatileDomain([
                "closeToMenubar": keep, "menuBarLyricsEnabled": enabled, "menuBarLyricsWidth": width,
                "menuBarLyricsScroll": scroll, "menuBarLyricsShowTrack": fallback
            ], forName: UserDefaults.argumentDomain)
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
            pump()
        }
        let track = Track(title: "测试歌曲")
        let first = LyricLine(text: "第一句", startTime: 1, endTime: 2)
        let blank = LyricLine(text: " ", startTime: 2, endTime: 4)
        let last = LyricLine(text: String(repeating: "歌词", count: 18), startTime: 4, endTime: 8)
        let store = LyricsStore.shared
        store.cached[track.id] = .init(lines: [first, blank, last], hasTimed: true)
        playback.currentTrack = track
        configure(enabled: false)
        precondition(manager.statusItem == nil)
        configure()
        let item = manager.statusItem!
        let button = item.button!
        func host() -> MenuBarLyricsHostingView {
            button.subviews.compactMap { $0 as? MenuBarLyricsHostingView }.first!
        }
        let menu = item.menu
        precondition(menu != nil && host().rootView.text == "测试歌曲 – 演唱者")
        precondition(host().hitTest(.zero) == nil && item.length == 200)
        precondition(host().bounds.width > 0 && host().bounds.height > 0)
        let progress = playback.playbackProgressState
        progress.currentTime = 1
        precondition(host().rootView.text == first.text)
        progress.currentTime = 3
        precondition(host().rootView.text == first.text, "Blank interval must hold the previous line")
        progress.currentTime = 5
        precondition(host().rootView.scrollingLine == last && item.length == 200 && item.menu === menu)
        progress.currentTime = 3.95
        playback.isPlaying = true
        pump(0.15)
        precondition(host().rootView.text == last.text, "Boundary must fire without another sample")
        playback.isPlaying = false
        precondition(!host().rootView.provider.playbackAnchor.isPlaying)
        let pausedTime = host().rootView.provider.rendererSampleTime
        precondition(pausedTime >= 4 && progress.currentTime == 3.95)
        let translated = LyricLine(text: "译文", startTime: 4, endTime: 8)
        store.cached[track.id] = .init(lines: [first, blank, translated], hasTimed: true)
        NotificationCenter.default.post(name: .lyricsScriptPreferenceDidChange, object: nil)
        pump()
        precondition(host().rootView.text == translated.text, "Cached reload must preserve the paused line")
        precondition(host().rootView.provider.rendererSampleTime == pausedTime)

        configure(fallback: false)
        let expandedWidth = button.bounds.width
        func beginReload() {
            store.cached[track.id] = nil
            NotificationCenter.default.post(name: .downloadedLyricsDidChange, object: track.url)
            // Wait for the queued reload itself, even under concurrent build load.
            let deadline = Date().addingTimeInterval(1)
            while store.pending == nil && Date() < deadline { pump(0.01) }
            precondition(store.pending != nil)
            precondition(item.length == 200 && button.bounds.width == expandedWidth,
                         "Loading must keep the expanded status item width")
            precondition(host().rootView.text == nil && button.toolTip == nil,
                         "Loading must clear the outgoing lyrics and tooltip")
        }
        beginReload()
        store.finish([first, blank, last])
        pump()
        precondition(button.bounds.width == expandedWidth && host().rootView.text == last.text)
        precondition(host().rootView.provider.rendererSampleTime == pausedTime)

        beginReload()
        progress.currentTime = 1.5
        store.finish([first, blank, last])
        pump()
        precondition(host().rootView.text == first.text, "A seek during reload must override the old anchor")
        precondition(host().rootView.provider.rendererSampleTime == 1.5)

        beginReload()
        progress.currentTime = 3.95
        playback.isPlaying = true
        pump(0.15)
        playback.isPlaying = false
        store.finish([first, blank, last])
        pump()
        precondition(host().rootView.text == last.text, "Playback must advance and pause during reload")

        beginReload()
        progress.currentTime = 3.95
        playback.isPlaying = true
        pump(0.15)
        store.finish([first, blank, last])
        pump()
        precondition(host().rootView.provider.rendererSampleTime > 4,
                     "A running reload must use the elapsed time at completion")
        playback.isPlaying = false
        configure(width: 500, scroll: false)
        precondition(item.length == 360 && host().rootView.scrollingLine == nil)
        progress.currentTime = 0
        configure(width: 100)
        precondition(item.length == 120 && host().rootView.text == "测试歌曲 – 演唱者")
        store.cached[track.id] = .init(lines: [LyricLine(text: "新歌词", startTime: 0)], hasTimed: true)
        NotificationCenter.default.post(name: .downloadedLyricsDidChange, object: track.url)
        pump()
        precondition(host().rootView.text == "新歌词")
        store.cached[track.id] = .init(lines: [first], hasTimed: false)
        NotificationCenter.default.post(name: .lyricsScriptPreferenceDidChange, object: nil)
        pump()
        precondition(host().rootView.text == "测试歌曲 – 演唱者")
        configure(fallback: false)
        precondition(item.length == NSStatusItem.variableLength && button.image != nil)
        playback.currentTrack = Track(title: "slow load")
        pump()
        precondition(store.pending != nil && item.length == NSStatusItem.variableLength)
        playback.currentTrack = track
        store.cached[track.id] = .init(lines: [first], hasTimed: true)
        progress.currentTime = 1.5
        pump()
        store.finish([LyricLine(text: "stale", startTime: 0)])
        pump()
        precondition(host().rootView.text == first.text)

        playback.currentTrack = Track(title: "next song")
        progress.currentTime = 0
        playback.isPlaying = false // Notification precedes the queued track subscription.
        precondition(item.length == 200 && host().rootView.text == nil && button.toolTip == nil)
        pump()
        precondition(store.pending != nil && button.bounds.width == expandedWidth)
        let opening = LyricLine(text: "开头", startTime: 0, endTime: 1)
        store.finish([opening, first])
        pump()
        precondition(host().rootView.text == opening.text, "A different song must reset the anchor")
        playback.currentTrack = track
        progress.currentTime = 1.5
        pump()
        beginReload()
        store.finish([])
        pump()
        precondition(item.length == NSStatusItem.variableLength && button.toolTip == nil,
                     "Only a completed empty load should collapse the status item")
        playback.currentTrack = nil
        pump()
        precondition(item.length == NSStatusItem.variableLength && button.toolTip == nil)
        configure(enabled: false, keep: true)
        playback.currentTrack = track
        pump()
        precondition(manager.statusItem === item && button.image != nil && button.toolTip == nil)
        configure(enabled: false)
        precondition(manager.statusItem == nil)
        print("Menu bar lyrics status item, timing, reload and lifecycle checks passed")
    }
}
SWIFT
xcrun swiftc Models/Core/{Lyrics,PlaybackProgressState}.swift Core/{DesktopLyricsLineSelection,KaraokeTiming}.swift \
    Core/Lyrics/TrackLyricsLineSelection.swift Views/DesktopLyrics/DesktopLyricsLineProvider.swift \
    Views/Components/{ScrollingLyricLine,MenuBarLyricsView}.swift "$tmp_dir"/*.swift -o "$tmp_dir/Test"
"$tmp_dir/Test"
