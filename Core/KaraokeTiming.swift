import Combine
import Foundation

enum KaraokeTiming {
    static func fillFractions(for line: LyricLine, at playbackTime: TimeInterval) -> [Double]? {
        guard let segments = line.timingSegments, !segments.isEmpty else { return nil }
        if let endTime = line.endTime, playbackTime >= endTime {
            return Array(repeating: 1, count: segments.count)
        }

        let localTime = playbackTime - line.startTime
        return segments.map { segment in
            if localTime < segment.startOffset { return 0 }
            if segment.duration == 0 { return 1 }
            return min(1, max(0, (localTime - segment.startOffset) / segment.duration))
        }
    }
}

enum KaraokeWordLift {
    static func maximumOffset(fontSize: CGFloat) -> CGFloat {
        min(9, max(2, fontSize * 0.15))
    }

    /// Ease each word up as it fills, then hold it at the raised baseline.
    /// Deriving the position from progress also freezes on pause and handles seeks.
    static func fraction(for progress: Double) -> Double {
        let value = min(1, max(0, progress))
        return value * value * (3 - 2 * value)
    }
}

enum KaraokeLineBoundaries {
    static func all(in lines: [LyricLine]) -> [TimeInterval] {
        let sorted = lines.flatMap { line -> [TimeInterval] in
            var values = line.startTime.isFinite ? [line.startTime] : []
            if let endTime = line.endTime, endTime.isFinite {
                values.append(endTime)
            }
            return values
        }.sorted()

        return sorted.reduce(into: []) { boundaries, boundary in
            if boundaries.last != boundary {
                boundaries.append(boundary)
            }
        }
    }

    static func next(after playbackTime: TimeInterval, in lines: [LyricLine]) -> TimeInterval? {
        all(in: lines).first { $0 > playbackTime }
    }
}

struct KaraokePlaybackTimeAnchor: Sendable {
    let sampleTime: TimeInterval
    let sampleInstant: ContinuousClock.Instant
    let isPlaying: Bool

    func time(
        at instant: ContinuousClock.Instant,
        upperBound: TimeInterval?
    ) -> TimeInterval {
        let elapsed: TimeInterval
        if isPlaying {
            let components = sampleInstant.duration(to: instant).components
            elapsed = max(0, Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000)
        } else {
            elapsed = 0
        }

        let interpolated = max(0, sampleTime + elapsed)
        return upperBound.map { min(interpolated, $0) } ?? interpolated
    }

    func reanchored(
        at instant: ContinuousClock.Instant,
        isPlaying: Bool,
        upperBound: TimeInterval?
    ) -> KaraokePlaybackTimeAnchor {
        KaraokePlaybackTimeAnchor(
            sampleTime: time(at: instant, upperBound: upperBound),
            sampleInstant: instant,
            isPlaying: isPlaying
        )
    }
}

@MainActor
final class KaraokeLineBoundaryScheduler: ObservableObject {
    // Exact line boundaries are useful for both word-timed karaoke and ordinary
    // synchronized lyrics; the global playback sampler only runs every 0.5s.
    private let clock = ContinuousClock()
    private var anchor: KaraokePlaybackTimeAnchor
    private var task: Task<Void, Never>?
    private var boundaries: [TimeInterval] = []

    /// Rebuild on lyric changes (including timing previews), not on each clock sample.
    func setLines(_ lines: [LyricLine]) {
        cancel()
        boundaries = KaraokeLineBoundaries.all(in: lines)
    }

    init() {
        let now = clock.now
        anchor = KaraokePlaybackTimeAnchor(sampleTime: 0, sampleInstant: now, isPlaying: false)
    }

    deinit {
        task?.cancel()
    }

    func reset(
        sampleTime: TimeInterval,
        isPlaying: Bool,
        onBoundary: @escaping @MainActor (TimeInterval) -> Void
    ) {
        let now = clock.now
        anchor = KaraokePlaybackTimeAnchor(
            sampleTime: sampleTime,
            sampleInstant: now,
            isPlaying: isPlaying
        )
        schedule(onBoundary: onBoundary)
    }

    @discardableResult
    func transition(
        isPlaying: Bool,
        onBoundary: @escaping @MainActor (TimeInterval) -> Void
    ) -> TimeInterval {
        let now = clock.now
        anchor = anchor.reanchored(at: now, isPlaying: isPlaying, upperBound: nil)
        schedule(onBoundary: onBoundary)
        return anchor.sampleTime
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    /// Line selection can only change at a start or end, including on backward seeks.
    func crossesBoundary(from previous: TimeInterval, to time: TimeInterval) -> Bool {
        let next = firstBoundaryIndex(after: min(previous, time))
        return next < boundaries.endIndex && boundaries[next] <= max(previous, time)
    }

    private func firstBoundaryIndex(after time: TimeInterval) -> Int {
        var lower = boundaries.startIndex
        var upper = boundaries.endIndex
        while lower < upper {
            let mid = (lower + upper) / 2
            if boundaries[mid] <= time {
                lower = mid + 1
            } else {
                upper = mid
            }
        }
        return lower
    }

    private func schedule(
        onBoundary: @escaping @MainActor (TimeInterval) -> Void
    ) {
        cancel()
        guard anchor.isPlaying else { return }

        let scheduledAnchor = anchor
        let lower = firstBoundaryIndex(after: anchor.sampleTime)
        guard lower < boundaries.endIndex else { return }
        let upcoming = boundaries[lower...]
        let clock = clock
        task = Task { @MainActor in
            for boundary in upcoming {
                guard !Task.isCancelled else { return }
                let delay = max(0, boundary - scheduledAnchor.sampleTime)
                let deadline = scheduledAnchor.sampleInstant.advanced(by: .seconds(delay))
                do {
                    try await clock.sleep(until: deadline)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                onBoundary(boundary)
            }
        }
    }
}
