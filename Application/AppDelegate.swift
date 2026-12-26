//
// AppDelegate class
//
// This class handles app launch and termination pre/post tasks as well as Dock icon controls setup.
//

import Foundation
import AppKit

class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Register UserDefaults with default settings
        AppDelegate.registerUserDefaultsDefaults()
        
        // Apply color mode very early, before any windows are shown. Compared
        // case-insensitively so registered defaults or any legacy values match.
        let colorMode = (UserDefaults.standard.string(forKey: "colorMode") ?? "auto").lowercased()

        switch colorMode {
        case "light":
            NSApp.appearance = NSAppearance(named: .aqua)
        case "dark":
            NSApp.appearance = NSAppearance(named: .darkAqua)
        default: // "auto" or any other value
            NSApp.appearance = nil // Follow system
        }
    }
    
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Check user preference for background running
        let closeToMenubar = UserDefaults.standard.bool(forKey: "closeToMenubar")
        
        // If closeToMenubar is true, keep running in background, otherwise terminate the app.
        return !closeToMenubar
    }
    
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A new save can begin after Sparkle requests a relaunch but before macOS asks us to quit.
        if TrackMetadataEditorViewModel.isSavingMetadata {
            let alert = NSAlert()
            alert.messageText = String(appLocalized: "Please wait for song properties to finish saving before quitting.")
            alert.runModal()
            return .terminateCancel
        }

        guard NotificationManager.shared.isActivityInProgress,
              let coordinator = AppCoordinator.shared else {
            return .terminateNow
        }

        let isResumable = coordinator.libraryManager.databaseManager.isActiveBackgroundMigrationResumable()

        let alert = NSAlert()
        alert.alertStyle = isResumable ? .informational : .warning
        alert.messageText = String(appLocalized: "Library Optimization in Progress")

        if isResumable {
            alert.informativeText = String(appLocalized: "This will automatically continue where it left off on next launch.")
            alert.addButton(withTitle: String(appLocalized: "Quit"))
            alert.addButton(withTitle: String(appLocalized: "Continue"))
        } else {
            alert.informativeText = String(appLocalized: """
                Quitting now will cancel the current operation. It will need to start over on next launch, \
                which may take a while.
                """)
            alert.addButton(withTitle: String(appLocalized: "Quit Anyway"))
            alert.addButton(withTitle: String(appLocalized: "Cancel"))
        }

        let response = alert.runModal()
        return response == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        Logger.info("App is terminating...")

        // Stop audio playback gracefully to prevent clicks/pops
        if let coordinator = AppCoordinator.shared {
            // Save playback state before terminating
            coordinator.savePlaybackState()

            // Stop the playback
            coordinator.playbackManager.stopGracefully()

            // Force a database checkpoint to ensure all data is persisted
            coordinator.libraryManager.databaseManager.checkpoint()
        }
    }
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Initialize logging system explicitly
        // This ensures the singleton is created and log rotation happens
        _ = Logger.shared  // Force initialization
        
        // Install crash handlers to capture crashes in log file
        Logger.installCrashHandler()
        
        // Log startup information
        Logger.info("Rabbit starting up...")
        Logger.info("Log file location: \(Logger.logFileURL?.path ?? "unknown")")
        
        // For debug builds, you might want more verbose logging
        #if DEBUG
        Logger.setMinimumLogLevel(.info)
        #else
        Logger.setMinimumLogLevel(.warning)
        #endif

        NSWindow.allowsAutomaticWindowTabbing = false
        
        // Remove unwanted menus
        DispatchQueue.main.async {
            self.removeUnwantedMenus()
            self.scheduleMainMenuLocalizationRefresh()
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppLanguageDidChange),
            name: .appLanguageDidChange,
            object: nil
        )
        
        // Ensure main window is visible
        if let window = NSApp.windows.first {
            window.makeKeyAndOrderFront(nil)
        }
        
        // Observe playback changes
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(trackChanged),
            name: NSNotification.Name("PlaybackStateChanged"),
            object: nil
        )
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(trackChanged),
            name: NSNotification.Name("CurrentTrackChanged"),
            object: nil
        )
        
        Logger.info("App finished launching")
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        scheduleMainMenuLocalizationRefresh()
    }
    
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Always restore dock icon when reopening
        NSApp.setActivationPolicy(.regular)
        
        // If we have a stored window reference, use it
        if let window = WindowManager.shared.mainWindow {
            window.makeKeyAndOrderFront(nil)
            return false // We handled it ourselves
        }
        
        // Otherwise let the system handle it
        return true
    }
    
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        // Prevent creating new windows when clicking dock icon
        if UserDefaults.standard.bool(forKey: "closeToMenubar") {
            // If we have a window, show it
            if let window = WindowManager.shared.mainWindow {
                NSApp.setActivationPolicy(.regular)
                window.makeKeyAndOrderFront(nil)
            }
            return false
        }
        return true
    }
    
    // MARK: - Dock Menu
    
    @objc
    private func trackChanged() {
        // Force dock menu to update by invalidating the dock tile
        NSApp.dockTile.display()
    }

    @objc
    private func handleAppLanguageDidChange() {
        scheduleMainMenuLocalizationRefresh()
    }
    
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        
        guard let coordinator = AppCoordinator.shared else { return menu }
        let playbackManager = coordinator.playbackManager
        let playlistManager = coordinator.playlistManager
        
        // Now Playing header
        let nowPlayingItem = NSMenuItem(title: String(appLocalized: "Now Playing"), action: nil, keyEquivalent: "")
        nowPlayingItem.isEnabled = false
        menu.addItem(nowPlayingItem)
        
        if let currentTrack = playbackManager.currentTrack {
            // Song title
            // swiftlint:disable:next localized_appkit_string - dynamic track title, not localizable
            let titleItem = NSMenuItem(title: "  \(currentTrack.title)", action: nil, keyEquivalent: "")
            titleItem.isEnabled = false
            menu.addItem(titleItem)
            
            // Artist - Album
            var artistAlbumText = "  \(currentTrack.artist)"
            if !currentTrack.album.isEmpty && currentTrack.album != "Unknown Album" {
                artistAlbumText += " – \(currentTrack.album)"
            }
            let artistAlbumItem = NSMenuItem(title: artistAlbumText, action: nil, keyEquivalent: "")
            artistAlbumItem.isEnabled = false
            menu.addItem(artistAlbumItem)
            
        } else {
            // No track playing
            // swiftlint:disable:next localized_appkit_string - already localized; leading literal is indentation
            let noTrackItem = NSMenuItem(title: "  " + String(appLocalized: "No track playing"), action: nil, keyEquivalent: "")
            noTrackItem.isEnabled = false
            menu.addItem(noTrackItem)
        }
        
        menu.addItem(NSMenuItem.separator())
        
        // Repeat menu
        let repeatMenu = NSMenu()
        repeatMenu.autoenablesItems = false
        
        let repeatOffItem = NSMenuItem(
            title: String(appLocalized: "Off"),
            action: #selector(setRepeatOff),
            keyEquivalent: ""
        )
        repeatOffItem.target = self
        repeatOffItem.state = playlistManager.repeatMode == .off ? .on : .off
        repeatMenu.addItem(repeatOffItem)
        
        let repeatOneItem = NSMenuItem(
            title: String(appLocalized: "One"),
            action: #selector(setRepeatOne),
            keyEquivalent: ""
        )
        repeatOneItem.target = self
        repeatOneItem.state = playlistManager.repeatMode == .one ? .on : .off
        repeatMenu.addItem(repeatOneItem)
        
        let repeatAllItem = NSMenuItem(
            title: String(appLocalized: "All"),
            action: #selector(setRepeatAll),
            keyEquivalent: ""
        )
        repeatAllItem.target = self
        repeatAllItem.state = playlistManager.repeatMode == .all ? .on : .off
        repeatMenu.addItem(repeatAllItem)
        
        let repeatMenuItem = NSMenuItem(title: String(appLocalized: "Repeat"), action: nil, keyEquivalent: "")
        repeatMenuItem.submenu = repeatMenu
        menu.addItem(repeatMenuItem)
        
        // Shuffle toggle
        let shuffleItem = NSMenuItem(
            title: String(appLocalized: "Shuffle"),
            action: #selector(toggleShuffle),
            keyEquivalent: ""
        )
        shuffleItem.target = self
        shuffleItem.state = playlistManager.isShuffleEnabled ? .on : .off
        menu.addItem(shuffleItem)
        
        menu.addItem(NSMenuItem.separator())
        
        // Playback controls
        let playPauseTitle = playbackManager.isPlaying ? String(appLocalized: "Pause") : String(appLocalized: "Play")
        let playPauseItem = NSMenuItem(
            title: playPauseTitle,
            action: #selector(togglePlayPause),
            keyEquivalent: ""
        )
        playPauseItem.target = self
        playPauseItem.isEnabled = playbackManager.currentTrack != nil
        menu.addItem(playPauseItem)
        
        let nextItem = NSMenuItem(
            title: String(appLocalized: "Next"),
            action: #selector(playNext),
            keyEquivalent: ""
        )
        nextItem.target = self
        nextItem.isEnabled = playbackManager.currentTrack != nil
        menu.addItem(nextItem)

        let previousItem = NSMenuItem(
            title: String(appLocalized: "Previous"),
            action: #selector(playPrevious),
            keyEquivalent: ""
        )
        previousItem.target = self
        previousItem.isEnabled = playbackManager.currentTrack != nil
        menu.addItem(previousItem)
        
        return menu
    }
    
    // MARK: - Dock Menu Actions
    
    @MainActor @objc
    private func setRepeatOff() {
        AppCoordinator.shared?.playlistManager.repeatMode = .off
    }

    @MainActor @objc
    private func setRepeatOne() {
        AppCoordinator.shared?.playlistManager.repeatMode = .one
    }

    @MainActor @objc
    private func setRepeatAll() {
        AppCoordinator.shared?.playlistManager.repeatMode = .all
    }

    @MainActor @objc
    private func toggleShuffle() {
        AppCoordinator.shared?.playlistManager.toggleShuffle()
    }

    @MainActor @objc
    private func togglePlayPause() {
        guard let playbackManager = AppCoordinator.shared?.playbackManager else {
            return
        }
        _ = playbackManager.isPlaying
            ? playbackManager.requestPause()
            : playbackManager.requestPlay()
    }

    @MainActor @objc
    private func playNext() {
        AppCoordinator.shared?.playlistManager.playNextTrack()
    }

    @MainActor @objc
    private func playPrevious() {
        AppCoordinator.shared?.playlistManager.playPreviousTrack()
    }
    
    // MARK: - Helper Methods
    
    private func removeUnwantedMenus() {
        guard let mainMenu = NSApp.mainMenu else { return }
        
        // Remove Format menu
        if let formatMenu = mainMenu.item(withTitle: "Format") {
            mainMenu.removeItem(formatMenu)
        }
        
        // Modify View menu
        if let viewMenu = mainMenu.item(withTitle: "View"),
           let viewSubmenu = viewMenu.submenu {
            // Remove tab-related items
            if let showTabBar = viewSubmenu.item(withTitle: "Show Tab Bar") {
                viewSubmenu.removeItem(showTabBar)
            }
            if let showAllTabs = viewSubmenu.item(withTitle: "Show All Tabs") {
                viewSubmenu.removeItem(showAllTabs)
            }
        }
    }

    private func scheduleMainMenuLocalizationRefresh() {
        DispatchQueue.main.async {
            MainMenuLocalizer.refresh()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            MainMenuLocalizer.refresh()
        }
    }
    
    static func registerUserDefaultsDefaults() {
        let defaults: [String: Any] = [
            "closeToMenubar": true,
            "startAtLogin": false,
            "hideDuplicateTracks": true,
            "autoScanInterval": "every60Minutes",
            "colorMode": "Auto",
            "showFoldersTab": false,
            "showTrackTechnicalInfo": true,
            "tintPlaybackControls": true,
            "tintNowPlayingBackground": true,
            "playerBarBackgroundStyle": "Full width",
            "discoverUpdateInterval": "weekly",
            "discoverTrackCount": 50,
            "menuBarLyricsEnabled": false,
            "menuBarLyricsWidth": 200.0,
            "menuBarLyricsScroll": true,
            "menuBarLyricsShowTrack": true,
            "desktopLyricsEnabled": false,
            "desktopLyricsClickThrough": false,
            "desktopLyricsFontName": LyricsFontSettings.systemFontName,
            DesktopLyricsWindowManager.scaleKey: 1.0,
            "immersiveLyricsFontName": LyricsFontSettings.systemFontName,
            "immersiveLyricsFontSize": 20.0,
            "appLanguage": AppLanguage.system.rawValue,
            MediaBackend.userDefaultsKey: true
        ]

        DesktopLyricsWindowManager.migrateWindowScale(in: .standard)
        UserDefaults.standard.register(defaults: defaults)
    }
}
