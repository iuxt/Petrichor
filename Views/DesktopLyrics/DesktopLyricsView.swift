import AppKit
import SwiftUI

struct DesktopLyricsView: View {
    @EnvironmentObject private var playbackManager: PlaybackManager
    @EnvironmentObject private var playbackProgressState: PlaybackProgressState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var provider: DesktopLyricsLineProvider

    @AppStorage("desktopLyricsClickThrough")
    private var desktopLyricsClickThrough = false

    @AppStorage("desktopLyricsFontName")
    private var desktopLyricsFontName = LyricsFontSettings.systemFontName

    @State private var window: NSWindow?
    @State private var dragStartOrigin: CGPoint?
    @State private var dragStartMouse: CGPoint?

    private let horizontalPadding: CGFloat = 24
    private let currentLineSize: CGFloat = 28
    private var nextLineSize: CGFloat { currentLineSize * 0.85 }

    init(provider: DesktopLyricsLineProvider) {
        _provider = StateObject(wrappedValue: provider)
    }

    var body: some View {
        scaledContent
            .contentShape(Rectangle())
            .gesture(windowMoveGesture)
            .captureDesktopLyricsWindow { capturedWindow in
                window = capturedWindow
                DesktopLyricsWindowManager.shared.applyCurrentSettings()
            }
            .onAppear {
                provider.appear()
            }
            .onDisappear {
                provider.disappear()
            }
            .onChange(of: desktopLyricsClickThrough) {
                DesktopLyricsWindowManager.shared.applyCurrentSettings()
            }
            .onChange(of: playbackManager.currentTrack?.id) {
                provider.currentTrackChanged()
            }
            .onReceive(NotificationCenter.default.publisher(for: .downloadedLyricsDidChange)) { notification in
                guard let url = notification.object as? URL,
                      url.standardizedFileURL == playbackManager.currentTrack?.url.standardizedFileURL else { return }
                provider.currentTrackChanged()
            }
            .onReceive(NotificationCenter.default.publisher(for: .lyricsScriptPreferenceDidChange)) { _ in
                provider.currentTrackChanged()
            }
            .onChange(of: playbackManager.isPlaying) { _, isPlaying in
                provider.playbackStateChanged(isPlaying: isPlaying)
            }
            .onReceive(playbackProgressState.$currentTime) { currentTime in
                provider.playbackTimeChanged(currentTime)
            }
    }

    private var scaledContent: some View {
        GeometryReader { geometry in
            let defaultSize = DesktopLyricsWindowManager.defaultSize
            let scale = min(geometry.size.width / defaultSize.width, geometry.size.height / defaultSize.height)
            content
                .frame(width: defaultSize.width, height: defaultSize.height)
                .background(background)
                .scaleEffect(scale)
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch provider.state {
        case .idle:
            statusText("Not Playing")
        case .loading:
            statusText("Loading lyrics")
        case .empty:
            statusText("No Lyrics Available")
        case .failed:
            statusText("Lyrics Failed to Load")
        case .lyrics(let lines):
            let rows = [lines.current, lines.next].compactMap { $0 }
            VStack(spacing: 8) {
                ForEach(rows) { line in
                    lyricsRow(line, isCurrent: line.id == lines.current.id)
                        .transition(rowTransition)
                }
                if lines.next == nil {
                    Text(" ").font(nextLineFont).hidden()
                }
            }
            .id(reduceMotion ? lines.current.id : nil)
            .transition(.opacity)
            .clipped()
            .animation(.easeInOut(duration: 0.28), value: rows.map(\.id))
            .textShadowForDesktopLyrics()
        }
    }

    private var rowTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .offset(y: 38).combined(with: .opacity),
            removal: .offset(y: -38).combined(with: .opacity)
        )
    }

    private func lyricsRow(_ line: LyricLine, isCurrent: Bool) -> some View {
        let active = isCurrent || (line.duetSide != nil && line.isActive(at: provider.rendererSampleTime))
        return DesktopLyricsScrollingRow(
            line: line,
            width: DesktopLyricsWindowManager.defaultSize.width - 2 * horizontalPadding,
            anchor: provider.playbackAnchor,
            isTimed: provider.hasTimedLyrics,
            isPreview: !active && provider.hasTimedLyrics
        ) {
            if line.timingSegments?.isEmpty == false {
                KaraokeLyricText(
                    line: line,
                    sampleTime: provider.rendererSampleTime,
                    isPlaying: active && playbackManager.isPlaying,
                    fontName: desktopLyricsFontName == LyricsFontSettings.systemFontName ? nil : desktopLyricsFontName,
                    fontSize: isCurrent ? currentLineSize : nextLineSize,
                    fontWeight: isCurrent ? .semibold : .regular,
                    activeColor: active ? .primary : .secondary,
                    inactiveColor: .secondary,
                    lineLimit: 1
                )
            } else {
                Text(line.text)
                    .font(isCurrent ? currentLineFont : nextLineFont)
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func statusText(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(currentLineFont)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, horizontalPadding)
            .textShadowForDesktopLyrics()
    }

    private var background: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.black.opacity(0.10))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 1)
    }

    private var currentLineFont: Font {
        desktopFont(size: currentLineSize, weight: .semibold)
    }

    private var nextLineFont: Font {
        desktopFont(size: nextLineSize, weight: .regular)
    }

    private func desktopFont(size: CGFloat, weight: Font.Weight) -> Font {
        if desktopLyricsFontName == LyricsFontSettings.systemFontName {
            return .system(size: size, weight: weight)
        }
        return .custom(desktopLyricsFontName, size: size).weight(weight)
    }

    private var windowMoveGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { _ in
                guard let window else { return }
                if dragStartOrigin == nil {
                    dragStartOrigin = window.frame.origin
                    dragStartMouse = NSEvent.mouseLocation
                }
                guard let startOrigin = dragStartOrigin, let startMouse = dragStartMouse else { return }
                let current = NSEvent.mouseLocation
                window.setFrameOrigin(NSPoint(
                    x: startOrigin.x + (current.x - startMouse.x),
                    y: startOrigin.y + (current.y - startMouse.y)
                ))
            }
            .onEnded { _ in
                dragStartOrigin = nil
                dragStartMouse = nil
                DesktopLyricsWindowManager.shared.saveFrame()
            }
    }
}

private struct DesktopLyricsScrollingRow<Content: View>: View {
    let line: LyricLine
    let width: CGFloat
    let anchor: KaraokePlaybackTimeAnchor
    let isTimed: Bool
    let isPreview: Bool
    @ViewBuilder let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0

    var body: some View {
        let overflows = textWidth > width
        let finished = isTimed && line.endTime.map { anchor.sampleTime >= $0 } == true
        let paused = !anchor.isPlaying || !overflows || isPreview || finished
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: paused)) { _ in
            content
                .fixedSize(horizontal: true, vertical: false)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                .offset(x: -scrollDistance)
                .frame(width: width, alignment: overflows ? .leading : line.frameAlignment)
        }
    }

    private var scrollDistance: CGFloat {
        guard !isPreview, textWidth > width else { return 0 }
        let distance = DesktopLyricsScroll.distance(
            for: line, at: anchor.time(at: .now, upperBound: nil), isTimed: isTimed,
            textWidth: textWidth, visibleWidth: width
        )
        guard reduceMotion else { return distance }
        // Show overlapping pages without continuous motion.
        let overflow = textWidth - width
        let step = overflow / ceil(overflow / (width * 0.75))
        return (distance / step).rounded() * step
    }
}

extension View {
    func captureDesktopLyricsWindow(_ onWindow: @escaping (NSWindow) -> Void) -> some View {
        background(DesktopLyricsWindowAccessor(onWindow: onWindow))
    }

    fileprivate func textShadowForDesktopLyrics() -> some View {
        shadow(color: .black.opacity(0.45), radius: 2, x: 0, y: 1)
    }
}

private struct DesktopLyricsWindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                onWindow(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
