//
// MenuBarManager class
//
// This class handles the menu bar options and interactions for the app.
//


import AppKit
import Combine

struct MenuBarLyricsSettings: Equatable {
    static let widthRange = 120.0...360.0

    let keepRunning: Bool
    let enabled: Bool
    let width: Double
    let scroll: Bool
    let showTrack: Bool

    init(defaults: UserDefaults = .standard) {
        keepRunning = defaults.bool(forKey: "closeToMenubar")
        enabled = defaults.bool(forKey: "menuBarLyricsEnabled")
        let value = defaults.double(forKey: "menuBarLyricsWidth")
        width = min(Self.widthRange.upperBound, max(Self.widthRange.lowerBound, value))
        scroll = defaults.bool(forKey: "menuBarLyricsScroll")
        showTrack = defaults.bool(forKey: "menuBarLyricsShowTrack")
    }
}

@MainActor
class MenuBarManager: NSObject {
    private var statusItem: NSStatusItem?
    private let playbackManager: PlaybackManager
    private let playlistManager: PlaylistManager
    private let libraryManager: LibraryManager
    private var settings: MenuBarLyricsSettings?
    private var lyricsProvider: DesktopLyricsLineProvider?
    private var lyricsView: MenuBarLyricsHostingView?
    private var lyricsSubscriptions = Set<AnyCancellable>()

    init(playbackManager: PlaybackManager, playlistManager: PlaylistManager, libraryManager: LibraryManager) {
        self.playbackManager = playbackManager
        self.playlistManager = playlistManager
        self.libraryManager = libraryManager
        super.init()

        NotificationCenter.default.addObserver(
            self, selector: #selector(handlePreferencesChange),
            name: UserDefaults.didChangeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(playbackStateChanged),
            name: NSNotification.Name("PlaybackStateChanged"), object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleAppLanguageDidChange),
            name: .appLanguageDidChange, object: nil
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.applyPreferences()
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handlePreferencesChange() {
        DispatchQueue.main.async { [weak self] in self?.applyPreferences() }
    }

    private func applyPreferences() {
        let next = MenuBarLyricsSettings()
        guard next != settings else { return }
        settings = next
        if !next.enabled {
            lyricsSubscriptions.removeAll()
            lyricsProvider?.disappear()
            lyricsProvider = nil
        }
        guard next.keepRunning || next.enabled else {
            lyricsView?.removeFromSuperview()
            lyricsView = nil
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            return
        }
        if statusItem == nil {
            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            updateMenu()
        }
        if next.enabled, lyricsProvider == nil {
            startLyrics()
        } else {
            renderStatusItem()
        }
    }

    private func startLyrics() {
        let provider = DesktopLyricsLineProvider(
            playbackManager: playbackManager, libraryManager: libraryManager, presentation: .menuBar
        )
        lyricsProvider = provider
        // @Published sends before assignment. Read the settled track and time together.
        playbackManager.$currentTrack
            .removeDuplicates { $0?.id == $1?.id && $0?.title == $1?.title && $0?.artist == $1?.artist }
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak provider] _ in provider?.currentTrackChanged() }
            .store(in: &lyricsSubscriptions)
        playbackManager.playbackProgressState.$currentTime
            .dropFirst()
            .sink { [weak provider] in provider?.playbackTimeChanged($0) }
            .store(in: &lyricsSubscriptions)

        let notifications = NotificationCenter.default
        notifications.publisher(for: .downloadedLyricsDidChange)
            .merge(with: notifications.publisher(for: .lyricsScriptPreferenceDidChange))
            .receive(on: DispatchQueue.main)
            .filter { [weak playbackManager] note in
                if note.name == .lyricsScriptPreferenceDidChange { return true }
                guard let url = note.object as? URL else { return false }
                return url.standardizedFileURL == playbackManager?.currentTrack?.url.standardizedFileURL
            }
            .sink { [weak provider] _ in provider?.currentTrackChanged() }
            .store(in: &lyricsSubscriptions)

        provider.appear()
        provider.$state
            .sink { [weak self] state in self?.renderStatusItem(state: state) }
            .store(in: &lyricsSubscriptions)
    }

    @objc private func playbackStateChanged() {
        lyricsProvider?.playbackStateChanged(isPlaying: playbackManager.isPlaying)
        renderStatusItem()
        updateMenu()
    }

    private func renderStatusItem(state: DesktopLyricsLineProvider.DisplayState? = nil) {
        guard let statusItem, let button = statusItem.button, let settings else { return }
        let icon = playbackManager.isPlaying ? Icons.playCircleFill : Icons.pauseCircleFill
        if let provider = lyricsProvider, let track = playbackManager.currentTrack,
           let content = MenuBarLyricsView(
                icon: icon, track: track, provider: provider, state: state ?? provider.state,
                settings: settings, keepWidthWhileLoading: lyricsView != nil
           ) {
            if statusItem.length != settings.width { statusItem.length = settings.width }
            button.image = nil
            button.toolTip = content.text
            button.setAccessibilityLabel(content.text.map { "Petrichor, " + $0 } ?? "Petrichor")
            if let lyricsView {
                lyricsView.rootView = content
            } else {
                let view = MenuBarLyricsHostingView(rootView: content)
                view.sizingOptions = []
                view.frame = button.bounds
                view.autoresizingMask = [.width, .height]
                button.addSubview(view)
                lyricsView = view
            }
            return
        }
        lyricsView?.removeFromSuperview()
        lyricsView = nil
        button.toolTip = nil
        button.setAccessibilityLabel("Petrichor")
        statusItem.length = NSStatusItem.variableLength
        let image = NSImage(systemSymbolName: icon, accessibilityDescription: "Petrichor")
        image?.size = NSSize(width: 18, height: 18)
        image?.isTemplate = true
        button.image = image
    }

    @objc
    private func handleAppLanguageDidChange() {
        DispatchQueue.main.async { [weak self] in
            self?.refreshMenu()
        }
    }

    @objc
    private func updateMenu() {
        guard let statusItem = statusItem else { return }

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.minimumWidth = 180

        // Play/Pause
        let playPauseItem = NSMenuItem(
            title: playbackManager.isPlaying ? String(appLocalized: "Pause") : String(appLocalized: "Play"),
            action: #selector(togglePlayPause),
            keyEquivalent: ""
        )
        playPauseItem.target = self
        playPauseItem.isEnabled = true
        if #available(macOS 26.0, *) {
            playPauseItem.image = NSImage(systemSymbolName: Icons.playPauseFill, accessibilityDescription: nil)
            playPauseItem.image?.size = NSSize(width: 16, height: 16)
            playPauseItem.image?.isTemplate = true
        }
        menu.addItem(playPauseItem)

        // Next
        let nextItem = NSMenuItem(
            title: String(appLocalized: "Next"),
            action: #selector(playNext),
            keyEquivalent: ""
        )
        nextItem.target = self
        nextItem.isEnabled = true
        if #available(macOS 26.0, *) {
            nextItem.image = NSImage(systemSymbolName: Icons.nextFill, accessibilityDescription: nil)
            nextItem.image?.size = NSSize(width: 16, height: 16)
            nextItem.image?.isTemplate = true
        }
        menu.addItem(nextItem)

        // Previous
        let previousItem = NSMenuItem(
            title: String(appLocalized: "Previous"),
            action: #selector(playPrevious),
            keyEquivalent: ""
        )
        previousItem.target = self
        previousItem.isEnabled = true
        if #available(macOS 26.0, *) {
            previousItem.image = NSImage(systemSymbolName: Icons.previousFIll, accessibilityDescription: nil)
            previousItem.image?.size = NSSize(width: 16, height: 16)
            previousItem.image?.isTemplate = true
        }
        menu.addItem(previousItem)

        menu.addItem(NSMenuItem.separator())

        // Shuffle
        let shuffleItem = NSMenuItem(
            title: String(appLocalized: "Shuffle"),
            action: #selector(toggleShuffle),
            keyEquivalent: ""
        )
        shuffleItem.target = self
        shuffleItem.state = playlistManager.isShuffleEnabled ? .on : .off
        shuffleItem.isEnabled = true
        if #available(macOS 26.0, *) {
            shuffleItem.image = NSImage(systemSymbolName: Icons.shuffleFill, accessibilityDescription: nil)
            shuffleItem.image?.size = NSSize(width: 16, height: 16)
            shuffleItem.image?.isTemplate = true
        }
        menu.addItem(shuffleItem)

        menu.addItem(NSMenuItem.separator())

        // Show App Window
        let showWindowItem = NSMenuItem(
            title: String(appLocalized: "Show Petrichor"),
            action: #selector(showMainWindow),
            keyEquivalent: ""
        )
        showWindowItem.target = self
        showWindowItem.isEnabled = true
        if #available(macOS 26.0, *) {
            showWindowItem.image = NSImage(systemSymbolName: "eye.fill", accessibilityDescription: nil)
            showWindowItem.image?.size = NSSize(width: 16, height: 16)
            showWindowItem.image?.isTemplate = true
        }
        menu.addItem(showWindowItem)

        menu.addItem(NSMenuItem.separator())

        // Quit
        let quitItem = NSMenuItem(
            title: String(appLocalized: "Quit Petrichor"),
            action: #selector(quitApp),
            keyEquivalent: ""
        )
        quitItem.target = self
        quitItem.isEnabled = true
        if #available(macOS 26.0, *) {
            quitItem.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
            quitItem.image?.size = NSSize(width: 16, height: 16)
            quitItem.image?.isTemplate = true
        }
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    func refreshMenu() {
        renderStatusItem()
        updateMenu()
    }

    // MARK: - Actions

    @objc
    private func togglePlayPause() {
        _ = playbackManager.isPlaying
            ? playbackManager.requestPause()
            : playbackManager.requestPlay()
        updateMenu()
    }

    @objc
    private func playNext() {
        playlistManager.playNextTrack()
        updateMenu()
    }

    @objc
    private func playPrevious() {
        playlistManager.playPreviousTrack()
        updateMenu()
    }

    @objc
    private func toggleShuffle() {
        playlistManager.toggleShuffle()
        updateMenu()
    }

    @objc
    private func showMainWindow() {
        Logger.info("Showing main window from menubar")

        // First restore dock icon
        NSApp.setActivationPolicy(.regular)

        // Then show the window
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if let window = WindowManager.shared.mainWindow {
                window.makeKeyAndOrderFront(nil)
                window.level = .floating // Temporarily float

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    window.level = .normal // Return to normal
                }
            } else if let window = NSApp.windows.first {
                window.makeKeyAndOrderFront(nil)
                window.level = .floating // Temporarily float

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    window.level = .normal // Return to normal
                }
            }
        }
    }

    @objc
    private func quitApp() {
        NSApp.terminate(nil)
    }
}
