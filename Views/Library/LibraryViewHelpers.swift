import SwiftUI

extension LibraryView {
    // MARK: - Tracks List Header

    var libraryPageHeader: some View {
        PlaylistHeader {
            HStack(alignment: .bottom, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(headerTitle)
                        .font(DetailPageStyle.titleFont)
                        .lineLimit(2)

                    Text(String(localized: "\(cachedFilteredTracks.count) songs"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                PlayShuffleButtons(
                    onPlay: { playFiltered(shuffle: false) },
                    onShuffle: { playFiltered(shuffle: true) },
                    isDisabled: cachedFilteredTracks.isEmpty
                )
            }
        }
    }

    var headerTitle: String {
        if !libraryManager.globalSearchText.isEmpty {
            return String(localized: "Search Results")
        } else if let filterItem = selectedFilterItem {
            if filterItem.isAllItem {
                return String(localized: "All Tracks")
            } else {
                return filterItem.name
            }
        } else {
            return String(localized: "All Tracks")
        }
    }

    // MARK: - Empty Filter View

    var emptyFilterView: some View {
        VStack(spacing: 16) {
            Image(systemName: Icons.musicNoteList)
                .font(.system(size: 48))
                .foregroundColor(.gray)

            (libraryManager.globalSearchText.isEmpty ? Text("No Tracks Found") : Text("No Search Results"))
                .font(.headline)

            if !libraryManager.globalSearchText.isEmpty {
                Text("No tracks found matching \"\(libraryManager.globalSearchText)\"")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            } else if let filterItem = selectedFilterItem, !filterItem.isAllItem {
                Text("No tracks found for \"\(filterItem.name)\"")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Text("No tracks match the current filter")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    // MARK: - Actions & Filtering

    func processPendingFilter() {
        guard let request = pendingFilter else { return }

        pendingFilter = nil
        selectedFilterType = request.filterType
        pendingSelection = request
    }

    func handleGlobalSearch() {
        isLibrarySearchActive = true
        Task {
            try? await Task.sleep(nanoseconds: TimeConstants.searchDebounceDuration)
            await MainActor.run {
                updateFilteredTracks()
                isLibrarySearchActive = false
            }
        }
    }

    func playFiltered(shuffle: Bool) {
        let tracks = cachedFilteredTracks
        guard !tracks.isEmpty else { return }
        if playlistManager.isShuffleEnabled != shuffle {
            playlistManager.toggleShuffle()
        }
        let startTrack = shuffle ? (tracks.randomElement() ?? tracks[0]) : tracks[0]
        playlistManager.playTrack(startTrack, fromTracks: tracks)
        playlistManager.currentQueueSource = .library
    }

    func updateFilteredTracks() {
        let now = Date()
        // Only debounce when the previous request was very recent (rapid sidebar
        // navigation). A single deliberate selection should load immediately.
        let isRapidChange = now.timeIntervalSince(lastFilterUpdateAt) < 0.1
        lastFilterUpdateAt = now

        filterUpdateTask?.cancel()

        if !libraryManager.globalSearchText.isEmpty {
            updateSearchFilteredTracks()
            return
        }

        guard let filterItem = selectedFilterItem, !filterItem.isAllItem else {
            cachedFilteredTracks = []
            return
        }

        loadFilteredTracks(for: filterItem, debounce: isRapidChange)
    }

    private func updateSearchFilteredTracks() {
        var tracks = libraryManager.searchResults

        if let filterItem = selectedFilterItem, !filterItem.isAllItem {
            tracks = tracks.filter { track in
                selectedFilterType.trackMatches(track, filterValue: filterItem.name)
            }
        }

        cachedFilteredTracks = tracks
    }

    private func loadFilteredTracks(for filterItem: LibraryFilterItem, debounce: Bool) {
        let filterType = selectedFilterType
        let filterValue = filterItem.name
        let albumId = filterItem.albumId
        let libManager = libraryManager

        filterUpdateTask = Task {
            if debounce {
                try? await Task.sleep(nanoseconds: TimeConstants.oneHundredMilliseconds)
            }
            guard !Task.isCancelled else { return }

            let tracks = await Task.detached {
                libManager.getTracksBy(filterType: filterType, value: filterValue, albumId: albumId)
            }.value

            guard !Task.isCancelled else { return }

            await MainActor.run {
                self.cachedFilteredTracks = tracks
            }
        }
    }
}
