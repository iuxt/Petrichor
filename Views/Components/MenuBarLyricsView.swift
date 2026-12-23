import AppKit
import SwiftUI

/// Keep the status button responsible for clicks, highlighting and its existing menu.
final class MenuBarLyricsHostingView: NSHostingView<MenuBarLyricsView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct MenuBarLyricsView: View {
    let icon: String
    let text: String?
    let scrollingLine: LyricLine?
    let provider: DesktopLyricsLineProvider

    init?(
        icon: String, track: Track, provider: DesktopLyricsLineProvider,
        state: DesktopLyricsLineProvider.DisplayState, settings: MenuBarLyricsSettings,
        keepWidthWhileLoading: Bool
    ) {
        self.icon = icon
        self.provider = provider
        let rawText: String
        if provider.loadedTrackId == track.id, case .lyrics(let lines) = state {
            rawText = lines.current.text
            scrollingLine = settings.scroll ? lines.current : nil
        } else if settings.showTrack {
            rawText = [track.title, track.displayArtist].filter { !$0.isEmpty }.joined(separator: " – ")
            scrollingLine = nil
        } else {
            // Playback notifications can precede the queued track change. Keep the
            // icon in place without showing the outgoing lyrics during either phase.
            guard keepWidthWhileLoading, provider.loadedTrackId != track.id || state == .loading else { return nil }
            text = nil
            scrollingLine = nil
            return
        }
        let singleLine = rawText.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard !singleLine.isEmpty else { return nil }
        text = singleLine
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .resizable()
                .frame(width: 16, height: 16)
            GeometryReader { geometry in
                Group {
                    if let scrollingLine, let text {
                        ScrollingText(provider: provider, line: scrollingLine, text: text, width: geometry.size.width)
                    } else if let text {
                        Text(verbatim: text)
                            .truncationMode(.tail)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
                .clipped()
            }
        }
        .padding(.horizontal, 6)
        .font(.system(size: NSFont.systemFontSize))
        .lineLimit(1)
        .accessibilityHidden(true)
    }

    private struct ScrollingText: View {
        @ObservedObject var provider: DesktopLyricsLineProvider
        let line: LyricLine
        let text: String
        let width: CGFloat

        var body: some View {
            ScrollingLyricLine(
                line: line, width: width, anchor: provider.playbackAnchor,
                isTimed: true, isPreview: false, alignment: .leading, fadeEdges: true
            ) {
                Text(verbatim: text)
            }
        }
    }
}
