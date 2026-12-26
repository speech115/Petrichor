//
// TrackListScreen (iOS)
//
// The shared track-list skeleton: off-main loading with the
// reload-on-library-change plumbing, section building, the empty state and
// the optional header slot all live here once. Hosts supply the loader, a
// sectioner (alphabet letters, album discs, a single playlist blob), the row
// builder and their own header; the screen keeps TrackRow rows lazy and
// cancels stale loads on disappear.
//

import SwiftUI

struct TrackListScreen<Header: View, Row: View>: View {
    /// Identity for the loader: `load` re-runs when it changes.
    let identity: AnyHashable
    /// Loads the rows for the current identity, off the main thread.
    let load: @Sendable () async -> [Track]
    /// Groups loaded rows into list sections (index letters, discs, one blob).
    let sectioner: @Sendable ([Track]) -> [IndexedSection<Track>]
    /// Live manager-owned rows, when available, remain authoritative for
    /// playlists whose membership can change without a library revision.
    var initialRows: [Track]?
    /// Whether the alphabet index bar is shown (multi-section lists only).
    var isIndexed = false
    /// `.plain` for single-section lists, `.insetGrouped` otherwise.
    var usesPlainStyle = false
    /// Optional title of the header section (e.g. "Folders").
    var headerTitle: String?
    /// Whether the header section can appear; hosts with conditional headers
    /// (a folder with no subfolders) pass a computed flag.
    var showsHeader = true
    /// Draws the header before the rows arrive, for hosts whose header does
    /// not depend on them, so a pushed page never opens blank.
    var showsHeaderWhileLoading = false
    /// Whether the empty state can appear; hosts with their own empty logic
    /// (a folder that still has subfolders) pass `false`.
    var showEmptyState = true
    var emptyTitle = String(localized: "No Tracks")
    var emptyIcon: String = Icons.musicNote
    /// Called with the loaded rows after every (re)load, so hosts can derive
    /// state from rows without re-querying (e.g. a toolbar action's
    /// disabled flag).
    var onRowsChange: (([Track]) -> Void)?
    /// Drag-to-reorder and swipe-to-delete for single-section hosts that own
    /// their order (a regular playlist). Offsets are positions in that
    /// section's rows.
    var onMove: ((IndexSet, Int) -> Void)?
    var onDelete: ((IndexSet) -> Void)?
    /// Sections after the tracks (an album's credits and shelf). Type-erased
    /// so the other hosts need not name a footer type; plain lists only.
    var footer: (([Track]) -> AnyView)?

    @ViewBuilder var header: ([Track]) -> Header?
    @ViewBuilder var row: (Track, [Track]) -> Row

    @EnvironmentObject private var libraryManager: LibraryManager
    @Environment(\.dynamicTypeSize)
    private var dynamicTypeSize

    @ObservedObject private var screenCache = LibraryScreenCache.shared

    private struct LoadedSnapshot {
        let identity: AnyHashable
        let tracks: LibraryScreenCache.Tracks
    }

    private enum LoadPhase {
        case loading(showsSpinner: Bool, spinnerTask: Task<Void, Never>?)
        case loaded

        var isLoading: Bool {
            if case .loading = self { return true }
            return false
        }

        var showsSpinner: Bool {
            if case .loading(let shows, _) = self { return shows }
            return false
        }

        var spinnerTask: Task<Void, Never>? {
            if case .loading(_, let task) = self { return task }
            return nil
        }
    }

    @State private var loadedSnapshot: LoadedSnapshot?

    private var presentation: LibraryScreenCache.Tracks? {
        if let initialRows {
            return LibraryScreenCache.Tracks(rows: initialRows, sections: sectioner(initialRows))
        }
        if let loadedSnapshot, loadedSnapshot.identity == identity {
            return loadedSnapshot.tracks
        }
        return LibraryScreenCache.shared.trackList(identity, revision: libraryManager.libraryRevision)
    }

    private var tracks: [Track] { presentation?.rows ?? [] }
    private var sections: [IndexedSection<Track>] { presentation?.sections ?? [] }
    @State private var loadPhase: LoadPhase = .loading(showsSpinner: false, spinnerTask: nil)

    /// A list that arrives in 30 ms feels slower behind a spinner than with no
    /// spinner at all: the eye reads the flash as the wait. Most of these loads
    /// are that fast, so the spinner waits this long before claiming there is
    /// something to wait for.
    private var spinnerDelay: Duration { .milliseconds(200) }

    var body: some View {
        Group {
            if isIndexed {
                IndexedList(
                    sections: sections,
                    bottomClearance: IndexedListSectionFactory.floatingTabBarClearance(for: dynamicTypeSize)
                ) { item in
                    row(item, tracks)
                }
            } else {
                plainList
            }
        }
        .overlay {
            if presentation == nil, loadPhase.showsSpinner, sections.isEmpty, libraryManager.shouldShowMainUI {
                ProgressView()
                    .transition(.opacity)
            } else if !loadPhase.isLoading, showEmptyState, sections.isEmpty, libraryManager.shouldShowMainUI {
                ContentUnavailableView(emptyTitle, systemImage: emptyIcon)
                    .transition(.opacity)
            }
        }
        .task(id: ReloadKey(
            identity: identity,
            revision: libraryManager.libraryRevision,
            trackRevision: screenCache.trackRevision
        )) {
            await loadRows()
        }
        .onDisappear {
            loadPhase.spinnerTask?.cancel()
        }
    }

    private var plainList: some View {
        Group {
            if usesPlainStyle {
                listBody.listStyle(.plain)
            } else {
                listBody.listStyle(.insetGrouped)
            }
        }
    }

    private var listBody: some View {
        List {
            if showsHeader, showsHeaderWhileLoading || presentation != nil {
                Section {
                    header(tracks)
                } header: {
                    if let headerTitle, !headerTitle.isEmpty {
                        Text(headerTitle)
                    }
                }
            }

            ForEach(sections) { section in
                Section {
                    ForEach(section.items) { item in
                        row(item, tracks)
                    }
                    .onMove(perform: onMove)
                    .onDelete(perform: onDelete)
                } header: {
                    if !section.key.isEmpty {
                        // The system header gray sits at ~3.3:1 in light
                        // mode; the shared secondary text color clears 4.5:1.
                        Text(section.key)
                            .foregroundColor(.secondaryText)
                    }
                }
            }

            if let footer, !tracks.isEmpty {
                footer(tracks)
            }
        }
    }

    private struct ReloadKey: Equatable {
        let identity: AnyHashable
        let revision: Int
        let trackRevision: Int
    }

    private func loadRows() async {
        // When the host already supplies live rows (loaded playlist or Discover),
        // rendering directly from `initialRows` avoids a second reload + List diff.
        // Only warm the first screen of row artwork off-main without mutating state.
        if let initialRows {
            if loadPhase.isLoading {
                loadPhase.spinnerTask?.cancel()
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { loadPhase = .loaded }
            }
            onRowsChange?(initialRows)
            await LibraryScreenCache.prepareArtwork(initialRows, database: libraryManager.databaseManager)
            return
        }

        scheduleSpinner()

        let revision = libraryManager.libraryRevision
        let trackRevision = screenCache.trackRevision
        let requestedIdentity = identity
        let (prepared, needsArtworkPrewarm) = await prepareTracks(revision: revision)
        guard !Task.isCancelled, libraryManager.libraryRevision == revision,
              screenCache.trackRevision == trackRevision else { return }
        loadPhase.spinnerTask?.cancel()
        LibraryScreenCache.shared.store(prepared, identity: requestedIdentity, revision: revision)
        applyLoadedTracks(prepared, identity: requestedIdentity)
        onRowsChange?(prepared.rows)
        if needsArtworkPrewarm {
            await LibraryScreenCache.prepareArtwork(
                prepared.sections.flatMap(\.items), database: libraryManager.databaseManager
            )
        }
    }

    private func prepareTracks(revision: Int) async -> (tracks: LibraryScreenCache.Tracks, needsArtworkPrewarm: Bool) {
        if let cached = LibraryScreenCache.shared.trackList(identity, revision: revision) {
            return (cached, false)
        }
        let loader = load
        let sectioner = sectioner
        let built = await Task.detached(priority: .userInitiated) {
            let rows = await loader()
            return LibraryScreenCache.Tracks(rows: rows, sections: sectioner(rows))
        }.value
        return (built, true)
    }

    private func applyLoadedTracks(_ prepared: LibraryScreenCache.Tracks, identity requestedIdentity: AnyHashable) {
        // Avoid duplicate `List` diff if `initialRows` arrived while loading.
        if initialRows == nil {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                loadedSnapshot = LoadedSnapshot(identity: requestedIdentity, tracks: prepared)
                loadPhase = .loaded
            }
        } else if loadPhase.isLoading {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { loadPhase = .loaded }
        }
    }

    private func scheduleSpinner() {
        loadPhase.spinnerTask?.cancel()
        let task = Task { @MainActor in
            try? await Task.sleep(for: spinnerDelay)
            guard !Task.isCancelled, loadPhase.isLoading else { return }
            withAnimation(.easeOut(duration: AnimationDuration.standardDuration)) {
                loadPhase = .loading(showsSpinner: true, spinnerTask: loadPhase.spinnerTask)
            }
        }
        loadPhase = .loading(showsSpinner: false, spinnerTask: task)
    }
}
