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
    func cachedLyrics(for id: UUID) -> Lyrics? { cached[id] }
    func lyrics(for track: Track, using dbQueue: Int) async throws -> Lyrics {
        try await Task.sleep(for: .milliseconds(30))
        return Lyrics(lines: [LyricLine(text: "stale", startTime: 0)], hasTimed: true)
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
        pump(0.005)
        playback.currentTrack = track
        store.cached[track.id] = .init(lines: [first], hasTimed: true)
        progress.currentTime = 1.5
        pump(0.1)
        precondition(host().rootView.text == first.text)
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
