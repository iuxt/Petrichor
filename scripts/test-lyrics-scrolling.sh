#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

# Run the production SwiftUI view and scroll anchors with a synthetic playhead.
cat > "$tmp_dir/main.swift" <<'SWIFT'
import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor final class TestProgress: ObservableObject {
    @Published var currentTime: Double = 0
}

@MainActor final class PlaybackManager: ObservableObject {
    let playbackProgressState = TestProgress()
    @Published var isPlaying = false
    func seekTo(time: Double) {
        playbackProgressState.currentTime = time
        NotificationCenter.default.post(name: Notification.Name("PlayerDidSeek"), object: nil)
    }
}
SWIFT

sed -n '/^private struct TrackLyricsDisplay:/,/^}/p; /^private struct ImmersiveLyricsRowMotion:/,$p' \
    Views/Main/TrackLyricsView.swift >> "$tmp_dir/main.swift"

cat >> "$tmp_dir/main.swift" <<'SWIFT'
@MainActor func pump(_ seconds: Double) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

@MainActor func scrollView(in view: NSView) -> NSScrollView? {
    if let scroll = view as? NSScrollView { return scroll }
    for child in view.subviews {
        if let scroll = scrollView(in: child) { return scroll }
    }
    return nil
}

func checkImmersiveMotion() {
    let motion = ImmersiveLyricsScrollAnimation.timeline
    let samples = (0...240).map { motion.value(time: motion.duration * Double($0) / 240) }
    let peak = samples.firstIndex(of: samples.max()!)!
    let landing = samples[peak...].firstIndex(of: samples[peak...].min()!)!
    precondition(samples[peak] > 1, "The row should pass its target on the way up")
    precondition((0.97..<1).contains(samples[landing]), "The drop should allow a small upward return")
    precondition(samples[landing...].elementsEqual(samples[landing...].sorted()),
                 "The row should settle without another bounce")
    precondition(abs(samples[240] - 1) < 0.00001 && samples[240] - samples[239] < 0.0001,
                 "The row should slow to rest at the target")
}

@MainActor func checkScrolling(immersive: Bool) {
    let player = PlaybackManager()
    let lines = (0..<50).map { index in
        let start = Double(10 + index * 3)
        return LyricLine(text: "第\\(index + 1)行", startTime: start, endTime: start + 2)
    }
    let view = TrackLyricsDisplay(
        lyricLines: lines, lyricsTrackID: UUID(), hasTimedLyrics: true, isKaraokeLyrics: false,
        fontName: nil, fontSize: immersive ? 36 : 18, activeColor: .primary, inactiveColor: .secondary,
        usesSidePanelStyle: !immersive, usesImmersiveStyle: immersive
    ).environmentObject(player)
    let window = NSWindow(contentRect: NSRect(x: -3000, y: 100, width: 480, height: 600),
                          styleMask: .borderless, backing: .buffered, defer: false)
    let host = NSHostingView(rootView: view)
    window.contentView = host
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    pump(0.2)
    guard let scroll = scrollView(in: host) else { fatalError("Missing lyrics scroll view") }
    let clip = scroll.contentView
    func sample(_ time: Double) {
        player.playbackProgressState.currentTime = time
        pump(0.35)
    }
    func notify(_ name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: scroll)
    }

    sample(71)
    precondition(clip.bounds.minY > 500, "Expected the middle of the song")
    sample(72.5)
    precondition(clip.bounds.minY > 500, "An instrumental gap must not reset scrolling")
    sample(0)
    precondition(abs(clip.bounds.minY) < 1, "Seeking into the intro must return to the top")

    sample(71)
    notify(NSScrollView.willStartLiveScrollNotification)
    clip.scroll(to: NSPoint(x: 0, y: 250))
    notify(NSScrollView.didLiveScrollNotification)
    notify(NSScrollView.didEndLiveScrollNotification)
    sample(73)
    precondition(abs(clip.bounds.minY - 250) < 1, "A new line interrupted browsing")
    pump(4.2)
    precondition(clip.bounds.minY > 500, "Idle browsing must return to the current line")

    clip.scroll(to: NSPoint(x: 0, y: 180))
    notify(NSScrollView.didLiveScrollNotification)
    sample(76)
    precondition(abs(clip.bounds.minY - 180) < 1, "Standalone mouse wheel scroll was ignored")
    player.seekTo(time: 0)
    pump(0.35)
    precondition(abs(clip.bounds.minY) < 1, "An explicit seek must resume following immediately")
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    checkImmersiveMotion()
    checkScrolling(immersive: true)
    checkScrolling(immersive: false)
}
print("Lyrics scroll, browsing and seek checks passed")
SWIFT

xcrun swiftc Models/Core/Lyrics.swift Core/KaraokeTiming.swift Core/Lyrics/TrackLyricsLineSelection.swift \
    Views/Components/KaraokeLyricText.swift "$tmp_dir/main.swift" -o "$tmp_dir/scrolling"
"$tmp_dir/scrolling"
