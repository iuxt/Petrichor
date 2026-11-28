import AppKit
import SwiftUI

struct DesktopLyricsView: View {
    @EnvironmentObject private var playbackManager: PlaybackManager
    @EnvironmentObject private var playbackProgressState: PlaybackProgressState

    @StateObject private var provider: DesktopLyricsLineProvider

    @AppStorage("desktopLyricsClickThrough")
    private var desktopLyricsClickThrough = false

    @AppStorage("desktopLyricsFontName")
    private var desktopLyricsFontName = LyricsFontSettings.systemFontName

    @State private var window: NSWindow?
    @State private var dragStartOrigin: CGPoint?
    @State private var dragStartMouse: CGPoint?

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
            VStack(spacing: 8) {
                currentLyricsLine(lines.current)

                nextLyricsLine(lines.next)
            }
            .padding(.horizontal, 24)
            .textShadowForDesktopLyrics()
        }
    }

    @ViewBuilder
    private func currentLyricsLine(_ line: LyricLine) -> some View {
        if line.timingSegments?.isEmpty == false {
            KaraokeLyricText(
                line: line,
                sampleTime: provider.rendererSampleTime,
                isPlaying: playbackManager.isPlaying,
                fontName: desktopLyricsFontName == LyricsFontSettings.systemFontName ? nil : desktopLyricsFontName,
                fontSize: currentLineSize,
                fontWeight: .semibold,
                activeColor: .primary,
                inactiveColor: .secondary,
                lineLimit: 1
            )
            .frame(maxWidth: .infinity, alignment: line.frameAlignment)
        } else {
            Text(line.text)
                .font(currentLineFont)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .multilineTextAlignment(line.swiftUITextAlignment)
                .frame(maxWidth: .infinity, alignment: line.frameAlignment)
        }
    }

    @ViewBuilder
    private func nextLyricsLine(_ line: LyricLine?) -> some View {
        if let line, line.duetSide != nil, line.isActive(at: provider.rendererSampleTime),
           line.timingSegments?.isEmpty == false {
            KaraokeLyricText(
                line: line,
                sampleTime: provider.rendererSampleTime,
                isPlaying: playbackManager.isPlaying,
                fontName: desktopLyricsFontName == LyricsFontSettings.systemFontName ? nil : desktopLyricsFontName,
                fontSize: nextLineSize,
                fontWeight: .regular,
                activeColor: .primary,
                inactiveColor: .secondary,
                lineLimit: 1
            )
            .frame(maxWidth: .infinity, alignment: line.frameAlignment)
        } else {
            Text(line?.text ?? " ")
                .font(nextLineFont)
                .foregroundStyle(line?.duetSide != nil && line?.isActive(at: provider.rendererSampleTime) == true ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .multilineTextAlignment(line?.swiftUITextAlignment ?? .center)
                .frame(maxWidth: .infinity, alignment: line?.frameAlignment ?? .center)
        }
    }

    private func statusText(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(currentLineFont)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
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
