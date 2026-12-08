import Foundation

extension LibraryManager {
    nonisolated private static let filterItemFetchers: [LibraryFilterType: @Sendable (DatabaseManager) -> [LibraryFilterItem]] = [
        .artists: { $0.getArtistFilterItems() },
        .albumArtists: { $0.getAlbumArtistFilterItems() },
        .composers: { $0.getComposerFilterItems() },
        .albums: { $0.getAlbumFilterItems() },
        .genres: { $0.getGenreFilterItems() },
        .decades: { $0.getDecadeFilterItems() },
        .years: { $0.getYearFilterItems() },
    ]

    // MARK: - Library Categories Cache Management

    /// Load library categories into cache
    func loadLibraryCategories() {
        guard !libraryCategoriesLoaded else { return }

        Logger.info("Loading library categories")
        let startTime = Date()

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let results = await self.fetchAllFilterCategories()
            await MainActor.run {
                self.applyLoadedCategories(results, startTime: startTime)
            }
        }
    }

    nonisolated private func fetchAllFilterCategories() async -> [LibraryFilterType: [LibraryFilterItem]] {
        await withTaskGroup(
            of: (LibraryFilterType, [LibraryFilterItem]).self,
            returning: [LibraryFilterType: [LibraryFilterItem]].self
        ) { group in
            for category in LibraryFilterType.allCases {
                group.addTask {
                    (category, self.getLibraryFilterItemsFromDatabase(for: category))
                }
            }

            var collectedResults: [LibraryFilterType: [LibraryFilterItem]] = [:]
            for await (category, items) in group {
                collectedResults[category] = items
            }
            return collectedResults
        }
    }

    private func applyLoadedCategories(
        _ results: [LibraryFilterType: [LibraryFilterItem]],
        startTime: Date
    ) {
        for (category, items) in results {
            cachedLibraryCategories[category] = items
        }
        libraryCategoriesLoaded = true

        let elapsed = Date().timeIntervalSince(startTime)
        let itemCounts = cachedLibraryCategories.values.map(\.count)
        Logger.info(
            "Loaded library categories in \(String(format: "%.2f", elapsed))s: \(itemCounts) items total"
        )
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
    nonisolated internal func getLibraryFilterItemsFromDatabase(for filterType: LibraryFilterType) -> [LibraryFilterItem] {
        Self.filterItemFetchers[filterType]?(databaseManager) ?? []
    }
}
