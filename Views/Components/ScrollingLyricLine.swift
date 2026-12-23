import SwiftUI

struct ScrollingLyricLine<Content: View>: View {
    let line: LyricLine
    let width: CGFloat
    let anchor: KaraokePlaybackTimeAnchor
    let isTimed: Bool
    let isPreview: Bool
    let alignment: Alignment
    var fadeEdges = false
    @ViewBuilder let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0

    var body: some View {
        let overflows = textWidth > width
        // The last LRC line may not have an end timestamp. Stop animating at the tail.
        let finished = isTimed && overflows && distance(at: anchor.sampleTime) >= textWidth - width
        let paused = !anchor.isPlaying || !overflows || isPreview || finished
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: paused)) { _ in
            let offset = distance(at: anchor.time(at: .now, upperBound: nil))
            let row = content
                .fixedSize(horizontal: true, vertical: false)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                .offset(x: -offset)
                .frame(width: width, alignment: overflows ? .leading : alignment)
            if fadeEdges && overflows {
                let fade = min(0.15, 9 / max(1, width))
                row.mask(LinearGradient(stops: [
                    .init(color: offset > 0 ? .clear : .black, location: 0),
                    .init(color: .black, location: fade),
                    .init(color: .black, location: 1 - fade),
                    .init(color: offset < textWidth - width ? .clear : .black, location: 1)
                ], startPoint: .leading, endPoint: .trailing))
            } else {
                row
            }
        }
    }

    private func distance(at time: TimeInterval) -> CGFloat {
        guard !isPreview, width > 0, textWidth > width else { return 0 }
        let distance = DesktopLyricsScroll.distance(
            for: line, at: time, isTimed: isTimed,
            textWidth: textWidth, visibleWidth: width
        )
        guard reduceMotion else { return distance }
        // Show overlapping pages without continuous motion.
        let overflow = textWidth - width
        let step = overflow / ceil(overflow / (width * 0.75))
        return (distance / step).rounded() * step
    }
}
