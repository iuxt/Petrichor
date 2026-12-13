import Foundation

enum TrackLyricsLineSelection {
    static func currentIndex(
        in lines: [LyricLine],
        at time: TimeInterval,
        holdPreviousLine: Bool
    ) -> Int {
        if let activeIndex = lines.lastIndex(where: { line in
            line.isActive(at: time) && (!holdPreviousLine || hasText(line))
        }) {
            return activeIndex
        }

        // Recompute from the playhead so seeks and track changes cannot retain
        // a stale highlight. Blank interval markers should not steal the focus.
        guard holdPreviousLine else { return -1 }
        return lines.lastIndex { line in
            line.startTime <= time && hasText(line)
        } ?? -1
    }

    private static func hasText(_ line: LyricLine) -> Bool {
        !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Base the animation on the time available before the next lyric change.
/// A short explicit end also matters for overlapping voices and gaps.
struct LyricsScrollTiming {
    let response: Double
    let damping: Double
    let stagger: Double
    let focusDuration: Double
    let compactDuration: Double

    init(lines: [LyricLine], index: Int) {
        let interval: TimeInterval
        if lines.indices.contains(index) {
            let line = lines[index]
            let next = lines.indices.contains(index + 1) ? lines[index + 1].startTime : .infinity
            interval = min(next, line.endTime ?? .infinity) - line.startTime
        } else {
            interval = 0
        }
        let pace = min(1, max(0, (interval - 0.35) / 1.65))
        response = 0.34 + 0.34 * pace
        damping = 0.90 - 0.14 * pace
        stagger = 0.012 + 0.028 * pace
        focusDuration = 0.14 + 0.10 * pace
        compactDuration = 0.16 + 0.14 * pace
    }
}
