//
// LibraryManager class
//
// This class handles all the Library operations done by the app, note that this file only
// contains core methods, the domain-specific logic is spread across extension files within this
// directory where each file is prefixed with `LM`.
//

import Foundation
import AppKit

class LibraryManager: ObservableObject {
    @Published var tracks: [Track] = []
    @Published var folders: [Folder] = []
    @Published var isScanning: Bool = false
    @Published var isInitialOnboardingScan: Bool = false
    @Published var hasReachedInitialScanThreshold: Bool = false
    @Published var scanStatusMessage: String = ""
    @Published var globalSearchText: String = "" {
        didSet {
            guard globalSearchText != oldValue else { return }
            updateSearchResults()
        }
    }
    @Published var searchResults: [Track] = []
    @Published var isSearching = false
    internal var searchUpdateTask: Task<Void, Never>?
    @Published var discoverTracks: [Track] = []
    internal var discoverLoadTask: Task<Void, Never>?
    @Published var pinnedItems: [PinnedItem] = []
    @Published var pendingMergeRequest: MergeRequest?
    @Published internal var cachedArtistEntities: [ArtistEntity] = []
    @Published internal var cachedAlbumEntities: [AlbumEntity] = []
    @Published private(set) var totalTrackCount: Int = 0
    @Published private(set) var artistCount: Int = 0
    @Published private(set) var albumCount: Int = 0
    
    static let initialScanTrackThreshold = 100

    // MARK: - Entity Properties
    var artistEntities: [ArtistEntity] {
        if !entitiesLoaded {
            loadEntities()
        }
        return cachedArtistEntities
    }

    var albumEntities: [AlbumEntity] {
        if !entitiesLoaded {
            loadEntities()
        }
        return cachedAlbumEntities
    }
    
    var shouldShowMainUI: Bool {
        guard !folders.isEmpty else { return false }
        
        // If we're in initial onboarding scan, only show UI after threshold is reached
        if isInitialOnboardingScan {
            return hasReachedInitialScanThreshold
        }
        
        return true
    }

    // MARK: - Private/Internal Properties
    private var fileWatcherTimer: Timer?
    private var hasPerformedInitialScan = false
    private var lastThresholdCheckTime: Date = .distantPast
    private let thresholdCheckInterval: TimeInterval = 1.0
    internal var cachedLibraryCategories: [LibraryFilterType: [LibraryFilterItem]] = [:]
    internal var libraryCategoriesLoaded = false
    private var categoryLoadTask: Task<Void, Never>?
    internal var entitiesLoaded = false
    internal var entityLoadTask: Task<Void, Never>?
    internal var libraryLoadNotificationPending = false
    internal let userDefaults = UserDefaults.standard
    internal let fileManager = FileManager.default
    internal var folderTrackCounts: [Int64: Int] = [:]
    private var pendingLibraryReload: DispatchWorkItem?

    /// Paths (standardized) of folder URLs for which this manager currently holds an
    /// active security-scoped resource reference. `loadMusicLibrary()` is called
    /// repeatedly (init, reloads, after folder add/remove/refresh); without tracking
    /// this, each call re-`startAccessing` on URLs whose scope is already held,
    /// growing the per-process reference count for the app's lifetime and eventually
    /// causing subsequent starts to silently fail. We start each retained folder once
    /// and stop the ones that are no longer present.
    private var activeSecurityScopes: [String: URL] = [:]
    internal var folderLocationTask: Task<Void, Never>?
    internal var folderLocationsReady = true

    // Database manager
    let databaseManager: DatabaseManager

    // Keys for UserDefaults
    internal enum UserDefaultsKeys {
        static let autoScanInterval = "autoScanInterval"
    }

    private var autoScanInterval: AutoScanInterval {
        let rawValue = userDefaults.string(forKey: UserDefaultsKeys.autoScanInterval) ?? AutoScanInterval.every60Minutes.rawValue
        return AutoScanInterval(rawValue: rawValue) ?? .every60Minutes
    }

    // MARK: - Initialization
    init() {
        do {
            // Initialize database manager
            databaseManager = try DatabaseManager()
        } catch {
            Logger.critical("Failed to initialize database: \(error)")
            fatalError("Failed to initialize database: \(error)")
        }

        // Observe database manager scanning state
        databaseManager.$isScanning
            .receive(on: DispatchQueue.main)
            .assign(to: &$isScanning)

        databaseManager.$scanStatusMessage
            .receive(on: DispatchQueue.main)
            .assign(to: &$scanStatusMessage)

        loadMusicLibrary()
        
        pinnedItems = databaseManager.getPinnedItemsSync()
        
        Task {
            try? await Task.sleep(nanoseconds: TimeConstants.fiftyMilliseconds)
            
            await MainActor.run {
                startFileWatcher()
            }
        }

        Task {
            try? await Task.sleep(nanoseconds: TimeConstants.fiftyMilliseconds)
            guard await databaseManager.runPendingBackgroundMigrations() else { return }
            await MainActor.run {
                // Invalidate sidebar membership before publishing the refreshed counts.
                refreshLibraryCategories()
                refreshEntities()
            }
        }

        // Observe auto-scan interval changes
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(autoScanIntervalDidChange),
            name: UserDefaults.didChangeNotification,
            object: nil
        )
        
        // Observe initial scan events
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInitialScanStarted),
            name: .initialScanStarted,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleCheckInitialScanThreshold),
            name: .checkInitialScanThreshold,
            object: nil
        )
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInitialScanCompleted),
            name: .initialScanCompleted,
            object: nil
        )
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleFoldersAddedToDatabase),
            name: .foldersAddedToDatabase,
            object: nil
        )
    }

    deinit {
        searchUpdateTask?.cancel()
        categoryLoadTask?.cancel()
        entityLoadTask?.cancel()
        discoverLoadTask?.cancel()
        fileWatcherTimer?.invalidate()
        // Stop accessing all security scoped resources. Each retained URL is
        // released exactly once via the tracking set maintained by
        // `retainSecurityScope(for:)` / `loadMusicLibrary()`.
        for url in activeSecurityScopes.values {
            url.stopAccessingSecurityScopedResource()
        }
    }
    
    @MainActor
    internal func publishCounts(trackCount: Int, notify: Bool) {
        totalTrackCount = trackCount
        artistCount = cachedArtistEntities.count
        albumCount = cachedAlbumEntities.count
        // Playback restoration may be waiting for a slow initial read or a
        // relocated folder. Never signal readiness with the previous count.
        if libraryLoadNotificationPending && folderLocationsReady {
            libraryLoadNotificationPending = false
            NotificationCenter.default.post(name: NSNotification.Name("LibraryDidLoad"), object: nil)
        }
        if notify {
            NotificationCenter.default.post(name: .libraryDataDidChange, object: nil)
        }
    }

    // MARK: - Security Scope Tracking

    /// Start a security-scoped resource reference for `url` exactly once. Returns
    /// `true` if the scope is active (either newly started or already retained by a
    /// previous call). Idempotent across the repeated `loadMusicLibrary()` calls.
    @discardableResult
    internal func retainSecurityScope(for url: URL) -> Bool {
        let key = url.standardizedFileURL.path
        if activeSecurityScopes[key] != nil {
            // Already retained earlier in this app session; don't take a second ref.
            return true
        }
        if url.startAccessingSecurityScopedResource() {
            activeSecurityScopes[key] = url
            return true
        }
        return false
    }

    /// Stop security scopes for folder URLs that are no longer in the library, so
    /// the retained set tracks the live folders. Each released URL is stopped once.
    internal func releaseStaleSecurityScopes(keeping folders: [Folder]) {
        let retainedPaths = Set(folders.map { $0.url.standardizedFileURL.path })
        let stale = Set(activeSecurityScopes.keys).subtracting(retainedPaths)
        for path in stale {
            activeSecurityScopes.removeValue(forKey: path)?.stopAccessingSecurityScopedResource()
        }
    }
    
    /// Debounced library reload to coalesce rapid completion events
    func scheduleLibraryReload(delay: TimeInterval = 0.3) {
        pendingLibraryReload?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.refreshLibraryCategories()
            self.loadMusicLibrary()
        }
        pendingLibraryReload = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    /// Check if we've reached the track threshold during initial onboarding scan
    func checkInitialScanThreshold() {
        guard isInitialOnboardingScan else { return }
        
        // Check threshold only if not already reached
        if !hasReachedInitialScanThreshold {
            let currentCount = databaseManager.getTotalTrackCount()
            totalTrackCount = currentCount
            if currentCount >= Self.initialScanTrackThreshold {
                Logger.info("Initial scan threshold reached: \(currentCount) tracks")
                hasReachedInitialScanThreshold = true
                
                // Refresh library data so UI can populate (debounced to coalesce with scan completion)
                scheduleLibraryReload()
                refreshDiscoverTracks()
            }
        }
    }

    /// Reset initial scan state (called when scan completes or is cancelled)
    func resetInitialScanState() {
        isInitialOnboardingScan = false
        hasReachedInitialScanThreshold = false
    }
    
    // MARK: - Library Categories Cache Management

    /// Load library categories into cache
    func loadLibraryCategories() {
        guard !libraryCategoriesLoaded, categoryLoadTask == nil else { return }
        
        Logger.info("Loading library categories")
        let startTime = Date()
        
        categoryLoadTask = Task.detached(priority: .userInitiated) { [weak self] in
            let categories = LibraryFilterType.allCases
            let results = await withTaskGroup(
                of: (LibraryFilterType, [LibraryFilterItem]).self,
                returning: [LibraryFilterType: [LibraryFilterItem]].self
            ) { group in
                for category in categories {
                    group.addTask { [weak self] in
                        guard !Task.isCancelled, let self else { return (category, []) }
                        
                        let items = self.getLibraryFilterItemsFromDatabase(for: category)
                        return (category, items)
                    }
                }
                
                var collectedResults: [LibraryFilterType: [LibraryFilterItem]] = [:]
                for await (category, items) in group {
                    collectedResults[category] = items
                }
                return collectedResults
            }
            
            await MainActor.run { [weak self] in
                // An invalidation can start a newer load while a query is running.
                guard !Task.isCancelled, let self else { return }

                self.cachedLibraryCategories = results
                self.libraryCategoriesLoaded = true
                self.categoryLoadTask = nil
                
                let elapsed = Date().timeIntervalSince(startTime)
                let itemCounts = self.cachedLibraryCategories.values.map { $0.count }
                Logger.info(
                    "Loaded library categories in \(String(format: "%.2f", elapsed))s: \(itemCounts) items total"
                )
            }
        }
    }

    /// Refresh library categories cache
    func refreshLibraryCategories() {
        Logger.info("Refreshing library categories cache")
        
        categoryLoadTask?.cancel()
        categoryLoadTask = nil
        cachedLibraryCategories.removeAll()
        libraryCategoriesLoaded = false
        
        // Reload categories
        loadLibraryCategories()
        
        // Notify UI of changes
        objectWillChange.send()
    }

    /// Helper method to fetch items from database
    internal func getLibraryFilterItemsFromDatabase(for filterType: LibraryFilterType) -> [LibraryFilterItem] {
        switch filterType {
        case .artists:
            return databaseManager.getArtistFilterItems()
        case .albumArtists:
            return databaseManager.getAlbumArtistFilterItems()
        case .composers:
            return databaseManager.getComposerFilterItems()
        case .albums:
            return databaseManager.getAlbumFilterItems()
        case .genres:
            return databaseManager.getGenreFilterItems()
        case .decades:
            return databaseManager.getDecadeFilterItems()
        case .years:
            return databaseManager.getYearFilterItems()
        }
    }

    // MARK: - File Watching

    private func startFileWatcher() {
        // Cancel any existing timer
        fileWatcherTimer?.invalidate()
        fileWatcherTimer = nil

        // Get current auto-scan interval
        let currentInterval = autoScanInterval

        // Handle "only on launch" setting
        if currentInterval == .onlyOnLaunch {
            Logger.info("Auto-scan set to only on launch, performing initial scan...")
            
            // Skip if we already performed initial scan (within this app session)
            guard !hasPerformedInitialScan else {
                Logger.info("Initial scan already performed in this session, skipping")
                return
            }
            
            hasPerformedInitialScan = true
            
            // Always perform scan on launch when set to "onlyOnLaunch"
            // Perform scan after a short delay to let the UI initialize
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self = self else { return }

                // Only refresh if we're not already scanning. The closure runs on
                // the main queue (asyncAfter to .main) and `NotificationManager`
                // is `@MainActor`, so re-enter the main actor explicitly to read
                // its activity flag without crossing isolation.
                MainActor.assumeIsolated {
                    if !self.isScanning && !NotificationManager.shared.isActivityInProgress {
                        Logger.info("Starting auto-scan on launch")
                        self.refreshLibrary()
                    }
                }
            }
            return
        }
        
        if currentInterval == .manually {
            Logger.info("Auto-scan set to manual, no automatic scanning will occur")
            return
        }

        // Only start a timer if auto-scan has a time interval
        guard let interval = currentInterval.timeInterval else {
            Logger.info("No auto-scan timer needed")
            return
        }

        Logger.info("LibraryManager: Starting auto-scan timer with interval: \(interval) seconds (\(currentInterval.displayName))")

        fileWatcherTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self = self else { return }

            // Only refresh if we're not currently scanning. The timer fires on
            // the main run loop and `NotificationManager` is `@MainActor`, so
            // re-enter the main actor explicitly to read its activity flag
            // without crossing isolation.
            MainActor.assumeIsolated {
                if !self.isScanning && !NotificationManager.shared.isActivityInProgress {
                    Logger.info("Starting periodic refresh...")
                    self.refreshLibrary()
                }
            }
        }
    }

    private func handleAutoScanIntervalChange() {
        Logger.info("Auto-scan interval changed to: \(autoScanInterval.displayName)")
        // Restart the file watcher with new interval
        startFileWatcher()
    }

    // MARK: - Database Management

    func resetAllData() async throws {
        let database = databaseManager
        try await Task.detached(priority: .userInitiated) {
            try database.resetDatabase()
        }.value

        // Ensure UI updates happen on main thread
        await MainActor.run {
            pendingLibraryReload?.cancel()
            folderLocationTask?.cancel()
            searchUpdateTask?.cancel()
            discoverLoadTask?.cancel()
            releaseStaleSecurityScopes(keeping: [])
            pinnedItems.removeAll()
            pendingMergeRequest = nil
            folderTrackCounts.removeAll()
            cachedArtistEntities.removeAll()
            cachedAlbumEntities.removeAll()
            discoverTracks.removeAll()
            searchResults.removeAll()
            globalSearchText = ""
            // Clear in-memory data
            folders.removeAll()
            tracks.removeAll()
            publishCounts(trackCount: 0, notify: true)
            refreshLibraryCategories()
            refreshEntities()

            // Clear UserDefaults (remove the security bookmarks reference)
            UserDefaults.standard.removeObject(forKey: "LastScanDate")
        }
    }

    @objc
    private func autoScanIntervalDidChange() {
        let newInterval = autoScanInterval

        enum LastInterval {
            static var value: AutoScanInterval?
            static var initialized = false
        }

        if !LastInterval.initialized {
            LastInterval.value = newInterval
            LastInterval.initialized = true
            return
        }

        // Only proceed if the interval actually changed
        guard LastInterval.value != newInterval else { return }
        LastInterval.value = newInterval

        // Check if the auto-scan interval specifically changed
        DispatchQueue.main.async { [weak self] in
            self?.handleAutoScanIntervalChange()
        }
    }
    
    @objc
    private func handleInitialScanStarted() {
        DispatchQueue.main.async {
            self.isInitialOnboardingScan = true
            self.hasReachedInitialScanThreshold = false
            Logger.info("Initial onboarding scan started")
        }
    }

    @objc
    private func handleCheckInitialScanThreshold() {
        DispatchQueue.main.async {
            let now = Date()
            
            guard now.timeIntervalSince(self.lastThresholdCheckTime) >= self.thresholdCheckInterval else {
                return
            }
            self.lastThresholdCheckTime = now
            
            self.checkInitialScanThreshold()
        }
    }
    
    @objc
    private func handleInitialScanCompleted() {
        DispatchQueue.main.async {
            // Only process if we were actually in an initial scan
            guard self.isInitialOnboardingScan else { return }
            
            // Reset initial scan state
            self.resetInitialScanState()
            
            // Debounced final refresh of all data
            self.scheduleLibraryReload()

            Logger.info("Initial scan completed, library fully loaded")
        }
    }
    
    @objc
    private func handleFoldersAddedToDatabase() {
        DispatchQueue.main.async {
            // Immediately load folders so UI knows folders exist
            self.folders = self.databaseManager.getAllFolders()
            Logger.info("Folders loaded immediately after database insert: \(self.folders.count) folders")
        }
    }
}
