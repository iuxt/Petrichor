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

enum LyricsScrollTiming {
    /// Only compact views adapt to the next boundary. Immersive rows use a fixed duration.
    static func compactDuration(lines: [LyricLine], index: Int) -> TimeInterval {
        guard lines.indices.contains(index) else { return 0.16 }
        let line = lines[index]
        let next = lines.indices.contains(index + 1) ? lines[index + 1].startTime : .infinity
        let interval = min(next, line.endTime ?? .infinity) - line.startTime
        let pace = min(1, max(0, (interval - 0.35) / 1.65))
        return 0.16 + 0.14 * pace
    }
}
