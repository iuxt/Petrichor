import AppKit
import SwiftUI

@MainActor
final class DesktopLyricsWindowManager: NSObject {
    static let shared = DesktopLyricsWindowManager()
    static let defaultSize = NSSize(width: 560, height: 96)
    nonisolated static let scaleKey = "desktopLyricsWindowScale"
    nonisolated static let scaleRange = 0.6...1.75

    private static let frameKey = "RabbitDesktopLyricsWindowFrame"

    private var window: DesktopLyricsWindow?

    override private init() {}

    nonisolated static func migrateWindowScale(in defaults: UserDefaults) {
        guard defaults.object(forKey: scaleKey) == nil,
              let fontSize = defaults.object(forKey: "desktopLyricsFontSize") as? Double,
              fontSize.isFinite else { return }
        defaults.set(clampScale(fontSize / 28), forKey: scaleKey)
    }

    func show() {
        if let window {
            window.orderFrontRegardless()
            applyCurrentSettings()
            return
        }

        guard let coordinator = AppCoordinator.shared else {
            Logger.warning("Cannot open desktop lyrics: AppCoordinator unavailable")
            return
        }

        let provider = DesktopLyricsLineProvider(
            playbackManager: coordinator.playbackManager,
            libraryManager: coordinator.libraryManager
        )

        let root = DesktopLyricsView(provider: provider)
            .environmentObject(coordinator.playbackManager)
            .environmentObject(coordinator.playbackManager.playbackProgressState)

        let hostingView = DesktopLyricsHostingView(rootView: root)
        hostingView.sizingOptions = []
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor

        let scale = UserDefaults.standard.object(forKey: Self.scaleKey) as? Double ?? 1
        let window = DesktopLyricsWindow(
            contentRect: NSRect(origin: .zero, size: scaledSize(scale)),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.delegate = self

        restoreFrame(into: window)
        self.window = window
        applyCurrentSettings()
        window.orderFrontRegardless()
    }

    func close() {
        guard let window else { return }
        saveFrame()
        window.close()
    }

    func applyCurrentSettings() {
        guard let window else { return }
        window.ignoresMouseEvents = UserDefaults.standard.bool(forKey: "desktopLyricsClickThrough")
        window.level = .floating
    }

    func resize(to scale: Double) {
        guard let window else { return }
        let frame = frameKeepingTopLeft(window.frame, size: scaledSize(scale))
        guard frame != window.frame else { return }
        window.setFrame(frame, display: true)
        saveFrame()
    }

    func saveFrame() {
        guard let window else { return }
        UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: Self.frameKey)
    }

    private func restoreFrame(into window: NSWindow) {
        guard let saved = UserDefaults.standard.string(forKey: Self.frameKey)
            ?? UserDefaults.standard.string(forKey: "PetrichorDesktopLyricsWindowFrame") else {
            window.center()
            return
        }

        let savedFrame = NSRectFromString(saved)
        let frame = frameKeepingTopLeft(savedFrame, size: window.frame.size)
        guard savedFrame.width > 0,
              savedFrame.height > 0,
              NSScreen.screens.contains(where: { $0.frame.intersects(frame) }) else {
            window.center()
            return
        }

        window.setFrame(frame, display: false)
    }

    private func frameKeepingTopLeft(_ frame: NSRect, size: NSSize) -> NSRect {
        NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
    }

    private func scaledSize(_ scale: Double) -> NSSize {
        let scale = Self.clampScale(scale)
        return NSSize(width: Self.defaultSize.width * scale, height: Self.defaultSize.height * scale)
    }

    private nonisolated static func clampScale(_ scale: Double) -> Double {
        guard scale.isFinite else { return 1 }
        return min(max(scale, scaleRange.lowerBound), scaleRange.upperBound)
    }
}

extension DesktopLyricsWindowManager: NSWindowDelegate {
    func windowDidMove(_ notification: Notification) {
        saveFrame()
    }

    func windowWillClose(_ notification: Notification) {
        (notification.object as? NSWindow)?.contentView = nil
        window = nil
    }
}

final class DesktopLyricsWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class DesktopLyricsHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
