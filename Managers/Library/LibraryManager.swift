//
// LibraryManager class
//
// This class handles all the Library operations done by the app, note that this file only
// contains core methods, the domain-specific logic is spread across extension files within this
// directory where each file is prefixed with `LM`.
//

import Foundation
import PetrichorCore

internal final class SecurityScopedFolderStore: @unchecked Sendable {
    private var urls: [Int64: URL] = [:]
    private var loadGeneration: UInt64 = 0
    private let lock = NSLock()

    func currentLoadGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return loadGeneration
    }

    @discardableResult
    func advanceLoadGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        loadGeneration &+= 1
        return loadGeneration
    }

    func retain(
        url: URL,
        for folder: Folder,
        restartExisting: Bool = false,
        expectedGeneration: UInt64? = nil
    ) -> Bool {
        guard let folderId = folder.id else { return false }
        let standardizedURL = url.standardizedFileURL
        lock.lock()
        defer { lock.unlock() }
        if let expectedGeneration, loadGeneration != expectedGeneration { return false }
        if !restartExisting, urls[folderId]?.path == standardizedURL.path { return true }
        guard standardizedURL.startAccessingSecurityScopedResource() else { return false }
        let previousURL = urls.updateValue(standardizedURL, forKey: folderId)
        previousURL?.stopAccessingSecurityScopedResource()
        return true
    }

    func release(where shouldRelease: (Int64) -> Bool) {
        lock.lock()
        let released = urls.filter { shouldRelease($0.key) }
        urls = urls.filter { !shouldRelease($0.key) }
        lock.unlock()
        released.values.forEach { $0.stopAccessingSecurityScopedResource() }
    }
}

@MainActor
class LibraryManager: ObservableObject {
    internal struct BookmarkUpdate: Sendable {
        let folderId: Int64
        let path: String
        let data: Data
    }

    internal struct FolderResolutionOutcome: Sendable {
        let folder: Folder
        var bookmarkUpdate: BookmarkUpdate?
        var relocatedName: String?
        var failedRelocationName: String?
        let accessible: Bool
    }

    internal struct FolderResolutionContext: Sendable {
        let databaseManager: DatabaseManager
        let securityScopedFolderStore: SecurityScopedFolderStore
        let expectedGeneration: UInt64
    }

    @Published var tracks: [Track] = []
    /// Bumped on every reassignment of `tracks`. Screens subscribe to this
    /// instead of comparing the whole track array (thousands of id
    /// comparisons per reload). Mutate only at the tracks-reset sites in
    /// `LMLibrary` and `resetAllData` below.
    @Published var libraryRevision: Int = 0
    /// Bumped whenever `artistEntities` or `albumEntities` are replaced so
    /// views caching sorted entity snapshots invalidate even on same-count updates.
    /// Invariant: intentionally non-`@Published` because every mutation site
    /// (`LMLibrary.applyLoadedEntities`, `resetAllData`) already writes `@Published`
    /// state in the same runloop tick; never mutate this standalone.
    var entitiesRevision: Int = 0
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
    /// Entity summaries without artwork, reloaded by `refreshEntities()`.
    @Published var artistEntities: [ArtistEntity] = []
    @Published var albumEntities: [AlbumEntity] = []
    @Published private(set) var totalTrackCount: Int = 0
    @Published private(set) var artistCount: Int = 0
    @Published private(set) var albumCount: Int = 0
    @Published private(set) var countsLoaded = false
    @Published internal var entitiesLoaded = false
    /// Set by `startLaunchWork()`; screens hold back their own
    /// background warming until then.
    @Published private(set) var launchWorkStarted = false

    static let initialScanTrackThreshold = 100

    var shouldShowMainUI: Bool {
        guard !folders.isEmpty else { return false }

        // If we're in initial onboarding scan, only show UI after threshold is reached
        if isInitialOnboardingScan {
            return hasReachedInitialScanThreshold
        }

        return true
    }

    // MARK: - Private/Internal Properties
    internal var lastThresholdCheckTime: Date = .distantPast
    internal var cachedLibraryCategories: [LibraryFilterType: [LibraryFilterItem]] = [:]
    internal var libraryCategoriesLoaded = false
    internal let userDefaults = UserDefaults.standard
    nonisolated internal let securityScopedFolderStore = SecurityScopedFolderStore()
    internal var folderAccessResolutionTask: Task<Void, Never>?
    internal var folderAccessResolutionID: UInt64 = 0
    internal var isFolderAccessResolutionPending: Bool { folderAccessResolutionTask != nil }
    internal var hasPendingRelocationInvalidation = false
    internal var pendingRelocatedFolderNames: [String] = []
    internal var onDidResolveFoldersForTesting: (@MainActor () async -> Void)?
    internal var lastReconciliationCompletedAt: ContinuousClock.Instant?
    internal var pendingLibraryReload: DispatchWorkItem?
    /// Serializes launch/foreground reconciliation. Scene-phase transitions can
    /// arrive again while the filesystem walk is still running; the runner
    /// keeps them to one pass at a time plus one follow-up.
    internal let reconciliationRunner = CoalescingRunner()
    /// Serializes `scanLibraryRoot()` itself. The Settings "Rescan" button calls
    /// it directly (not through `reconcileLibrary()`), and `isScanning` flips
    /// late inside `addFoldersAsync`; two scans never race the same root.
    internal let rootScanRunner = CoalescingRunner()
    /// Set by `scanLibraryRoot()`: the next pass of `rootScanRunner` must walk
    /// everything, even if a reconciliation that only wants the changes shares it.
    internal var needsFullRootScan = false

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
        observeScanActivity()

        loadMusicLibrary()

        if !deferLaunchWork {
            startLaunchWork()
        }

        registerInitialScanObservers()
    }

    isolated deinit {
        folderAccessResolutionTask?.cancel()
        securityScopedFolderStore.advanceLoadGeneration()
        releaseSecurityScopedAccess { _ in true }
    }

    private func observeScanActivity() {
        // Observe database manager scanning state (mirrored from its
        // main-actor `ScanActivityObservation`).
        databaseManager.scanActivity.$isScanning
            .receive(on: DispatchQueue.main)
            .assign(to: &$isScanning)

        databaseManager.scanActivity.$scanStatusMessage
            .receive(on: DispatchQueue.main)
            .assign(to: &$scanStatusMessage)
    }

    private func registerInitialScanObservers() {
        let observers: [(Notification.Name, Selector)] = [
            (.initialScanStarted, #selector(handleInitialScanStarted)),
            (.checkInitialScanThreshold, #selector(handleCheckInitialScanThreshold)),
            (.initialScanCompleted, #selector(handleInitialScanCompleted)),
            (.foldersAddedToDatabase, #selector(handleFoldersAddedToDatabase)),
        ]
        for (name, selector) in observers {
            NotificationCenter.default.addObserver(self, selector: selector, name: name, object: nil)
        }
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
            // `loadMusicLibrary()` in init already refreshed the entity caches;
            // only redo it here when a background migration actually changed the
            // data (e.g. the v12 album-artist backfill), so a normal launch does
            // not pay for a second full artwork fetch.
            if await databaseManager.runPendingBackgroundMigrations() {
                refreshEntities()
                refreshLibraryCategories()
                NotificationCenter.default.post(name: .libraryDataDidChange, object: nil)
            }
            ArtistBioManager.shared.fetchMissingArtistImages(using: self)
        }
    }

    // MARK: - Database Management

    func resetAllData() async throws {
        folderAccessResolutionTask?.cancel()
        folderAccessResolutionTask = nil
        hasPendingRelocationInvalidation = false
        pendingRelocatedFolderNames.removeAll()
        securityScopedFolderStore.advanceLoadGeneration()
        releaseSecurityScopedAccess { _ in true }
        try databaseManager.resetDatabase()
        folders.removeAll()
        tracks.removeAll()
        libraryRevision += 1
        entitiesRevision += 1
        // Static parser state outlives the database, so drop the deleted library's names
        ArtistParser.setLibraryArtists([:])
        UserDefaults.standard.removeObject(forKey: "LastScanDate")

        // Row ids restart from 1 after `resetDatabase()`'s erase + re-migrate;
        // anything keyed by id elsewhere (the iOS search index) needs to know
        // its old bookkeeping no longer applies. See `.libraryDataDidReset`.
        NotificationCenter.default.post(name: .libraryDataDidReset, object: nil)
    }
}
