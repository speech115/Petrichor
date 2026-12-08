//
// LibraryManager class
//
// This class handles all the Library operations done by the app, note that this file only
// contains core methods, the domain-specific logic is spread across extension files within this
// directory where each file is prefixed with `LM`.
//

import Foundation
import PetrichorCore


@MainActor
class LibraryManager: ObservableObject {
    @Published var tracks: [Track] = []
    /// Bumped on every reassignment of `tracks`. Screens subscribe to this
    /// instead of comparing the whole track array (thousands of id
    /// comparisons per reload). Mutate only at the tracks-reset sites in
    /// `LMLibrary` and `resetAllData` below.
    @Published var libraryRevision: Int = 0
    @Published var folders: [Folder] = []
    @Published var isScanning: Bool = false
    @Published var isInitialOnboardingScan: Bool = false
    @Published var hasReachedInitialScanThreshold: Bool = false
    @Published var scanStatusMessage: String = ""
    @Published var globalSearchText: String = "" {
        didSet {
            updateSearchResults()
        }
    }
    @Published var searchResults: [Track] = []
    @Published var discoverTracks: [Track] = []
    var discoverLoadTask: Task<Void, Never>?
    var discoverHeardSessionIds: Set<Int64> = []
    var searchTask: Task<Void, Never>?
    @Published var pendingMergeRequest: MergeRequest?
    @Published internal var cachedArtistEntities: [ArtistEntity] = []
    @Published internal var cachedAlbumEntities: [AlbumEntity] = []
    @Published private(set) var totalTrackCount: Int = 0
    @Published private(set) var artistCount: Int = 0
    @Published private(set) var albumCount: Int = 0
    @Published private(set) var countsLoaded = false
    @Published internal var entitiesLoaded = false
    /// Set by `startLaunchWork()`; screens hold back their own
    /// background warming until then.
    @Published private(set) var launchWorkStarted = false
    
    static let initialScanTrackThreshold = 100

    // MARK: - Entity Properties
    var artistEntities: [ArtistEntity] {
        cachedArtistEntities
    }

    var albumEntities: [AlbumEntity] {
        cachedAlbumEntities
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
    private var lastThresholdCheckTime: Date = .distantPast
    private let thresholdCheckInterval: TimeInterval = 1.0
    internal var cachedLibraryCategories: [LibraryFilterType: [LibraryFilterItem]] = [:]
    internal var libraryCategoriesLoaded = false
    internal let userDefaults = UserDefaults.standard
    internal let fileManager = FileManager.default
    internal var folderTrackCounts: [Int64: Int] = [:]
    internal var securityScopedFolderURLs: [Int64: URL] = [:]
    internal let securityScopedFolderURLsLock = NSLock()
    private var pendingLibraryReload: DispatchWorkItem?
    /// Serializes launch/foreground reconciliation. Scene-phase transitions can
    /// arrive again while the filesystem walk is still running; the runner
    /// keeps them to one pass at a time plus one follow-up.
    internal let reconciliationRunner = CoalescingRunner()
    /// Serializes `scanLibraryRoot()` itself. The Settings "Rescan" button calls
    /// it directly (not through `reconcileLibrary()`), and `isScanning` flips
    /// late inside `addFoldersAsync`; two scans never race the same root.
    internal let rootScanRunner = CoalescingRunner()

    // Database manager. `nonisolated`: a pure `Sendable` `DatabasePool` wrapper
    // (see `DatabaseManager`'s own doc comment), so the handful of read-only
    // query wrappers below that touch nothing else can stay `nonisolated` too
    // and run directly inside a caller's `Task.detached` instead of forcing
    // a hop back to the main actor for what is, underneath, a GRDB read.
    nonisolated let databaseManager: DatabaseManager

    // MARK: - Initialization
    /// - Parameters:
    ///   - databaseManager: An open database. Opening it can fail, and that
    ///     failure is `AppLaunch`'s to show, so the library never starts
    ///     without one.
    ///   - deferLaunchWork: The caller starts the category cache,
    ///     background migrations and artist images itself, via
    ///     `startLaunchWork()`, once its first screen is up.
    init(databaseManager: DatabaseManager, deferLaunchWork: Bool = false) {
        self.databaseManager = databaseManager

        // Observe database manager scanning state (mirrored from its
        // main-actor `ScanActivityObservation`).
        databaseManager.scanActivity.$isScanning
            .receive(on: DispatchQueue.main)
            .assign(to: &$isScanning)

        databaseManager.scanActivity.$scanStatusMessage
            .receive(on: DispatchQueue.main)
            .assign(to: &$scanStatusMessage)

        loadMusicLibrary()

        if !deferLaunchWork {
            startLaunchWork()
        }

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

    isolated deinit {
        releaseSecurityScopedFolderAccess()
    }
    
    internal func updateTotalCounts(notify: Bool = true) {
        totalTrackCount = databaseManager.getTotalTrackCount()
        artistCount = databaseManager.getArtistCount()
        albumCount = databaseManager.getAlbumCount()
        countsLoaded = true

        if notify {
            NotificationCenter.default.post(name: .libraryDataDidChange, object: nil)
        }
    }

    internal func applyTotalCounts(tracks: Int, artists: Int, albums: Int) {
        totalTrackCount = tracks
        artistCount = artists
        albumCount = albums
        countsLoaded = true
    }

    /// Debounced library reload to coalesce rapid completion events
    func scheduleLibraryReload(delay: TimeInterval = 0.3) {
        pendingLibraryReload?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.refreshLibraryCategories()
            self.loadMusicLibrary()
            self.updateTotalCounts()
        }
        pendingLibraryReload = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    /// Check if we've reached the track threshold during initial onboarding scan
    func checkInitialScanThreshold() {
        guard isInitialOnboardingScan else { return }
        
        // Check threshold only if not already reached
        if !hasReachedInitialScanThreshold {
            updateTotalCounts(notify: false)

            let currentCount = totalTrackCount
            if currentCount >= Self.initialScanTrackThreshold {
                Logger.info("Initial scan threshold reached: \(currentCount) tracks")
                hasReachedInitialScanThreshold = true
                
                // Refresh library data so UI can populate (debounced to coalesce with scan completion)
                scheduleLibraryReload()
                Task { await refreshDiscoverTracks() }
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
        guard !libraryCategoriesLoaded else { return }
        
        Logger.info("Loading library categories")
        let startTime = Date()
        
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let categories = LibraryFilterType.allCases
            let results = await withTaskGroup(
                of: (LibraryFilterType, [LibraryFilterItem]).self,
                returning: [LibraryFilterType: [LibraryFilterItem]].self
            ) { group in
                for category in categories {
                    group.addTask {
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
            
            await MainActor.run {
                for (category, items) in results {
                    self.cachedLibraryCategories[category] = items
                }
                self.libraryCategoriesLoaded = true
                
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
        
        // Clear existing cache
        cachedLibraryCategories.removeAll()
        libraryCategoriesLoaded = false
        
        // Reload categories
        loadLibraryCategories()
        
        // Notify UI of changes
        objectWillChange.send()
    }

    /// Helper method to fetch items from database. `nonisolated`: it only
    /// touches `databaseManager` (`Sendable`, GRDB pool-backed), which is
    /// exactly why `loadLibraryCategories()` above fans this out across a
    /// detached task group instead of doing all seven categories serially
    /// on the main actor.
    internal nonisolated func getLibraryFilterItemsFromDatabase(for filterType: LibraryFilterType) -> [LibraryFilterItem] {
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

    // MARK: - Launch Work

    /// Launch work no first frame depends on. It competes with first-screen
    /// preparation for the database's reader connections and the CPU, so a
    /// caller that defers it runs it only after that screen is presented.
    func startLaunchWork() {
        guard !launchWorkStarted else { return }
        launchWorkStarted = true
        loadLibraryCategories()

        Task {
            try? await Task.sleep(nanoseconds: TimeConstants.fiftyMilliseconds)
            let didRunMigration = await databaseManager.runPendingBackgroundMigrations()
            await MainActor.run {
                // `loadMusicLibrary()` in init already refreshed the entity caches;
                // only redo it here when a background migration actually changed the
                // data (e.g. the v12 album-artist backfill), so a normal launch does
                // not pay for a second full artwork fetch.
                if didRunMigration {
                    refreshEntities()
                    refreshLibraryCategories()
                    NotificationCenter.default.post(name: .libraryDataDidChange, object: nil)
                }
            }
            ArtistBioManager.shared.fetchMissingArtistImages(using: self)
        }
    }

    // MARK: - Database Management

    func resetAllData() async throws {
        releaseSecurityScopedFolderAccess()
        // Use the existing resetDatabase method
        try databaseManager.resetDatabase()

        // Ensure UI updates happen on main thread
        await MainActor.run {
            // Clear in-memory data
            folders.removeAll()
            tracks.removeAll()
            libraryRevision += 1
            // Static parser state outlives the database, so drop the deleted library's names
            ArtistParser.setLibraryArtists([:])

            // Clear UserDefaults (remove the security bookmarks reference)
            UserDefaults.standard.removeObject(forKey: "LastScanDate")
        }

        // Row ids restart from 1 after `resetDatabase()`'s erase + re-migrate;
        // anything keyed by id elsewhere (the iOS search index) needs to know
        // its old bookkeeping no longer applies. See `.libraryDataDidReset`.
        NotificationCenter.default.post(name: .libraryDataDidReset, object: nil)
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

            // Fetch artist images after scan
            ArtistBioManager.shared.fetchMissingArtistImages(using: self)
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
