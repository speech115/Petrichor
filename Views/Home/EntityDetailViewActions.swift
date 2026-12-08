import SwiftUI

extension EntityDetailView {
    // MARK: - Album Footer

    /// Release date, song count and length, copyright: under the list, as the Music app.
    var albumFooter: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let date = albumRelease?.date {
                Text(date)
            }
            Text(String(localized: "Songs: \(tracks.count), \(HelperUtils.formattedDurationSummary(totalTrackDuration))"))
            if let copyright = albumRelease?.copyright {
                Text(copyright)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, DetailPageStyle.coverHeaderInsets.leading + 12)
        .padding(.top, 38)
        .padding(.bottom, 16)
        .task(id: entity.id) { await loadAlbumRelease() }
    }

    private func loadAlbumRelease() async {
        albumRelease = nil
        guard let first = tracks.first,
              let full = try? await libraryManager.fullTrack(for: first) else { return }
        let copyright = full.extendedMetadata?.copyright.flatMap { $0.isEmpty ? nil : $0 }
        albumRelease = AlbumReleaseInfo(
            date: Self.formattedReleaseDate(full.releaseDate),
            copyright: copyright
        )
    }

    /// "2009-05-11" as "11 May 2009"; a bare year is already in the facts line.
    private static func formattedReleaseDate(_ raw: String?) -> String? {
        guard let raw, raw.count >= 10 else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: String(raw.prefix(10))) else { return nil }
        return date.formatted(date: .long, time: .omitted)
    }

    // MARK: - Views

    var loadingView: some View {
        VStack {
            ProgressView()
                .scaleEffect(0.8)
            Text("Loading tracks...")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyViewIcon: String {
        if entity is ArtistEntity { return "person.slash" }
        return "opticaldisc.slash"
    }

    var emptyView: some View {
        VStack(spacing: 20) {
            Image(systemName: emptyViewIcon)
                .font(.system(size: 60))
                .foregroundColor(.gray)

            Text("No tracks found")
                .font(.headline)

            Text("No tracks were found for \(entity.name)")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    // MARK: - Computed Properties

    var totalTrackDuration: Double {
        tracks.reduce(0) { $0 + HelperUtils.sanitizedDuration($1.duration) }
    }

    var isAlbumFullyLossless: Bool {
        guard entity is AlbumEntity, !tracks.isEmpty else { return false }
        return tracks.allSatisfy { $0.lossless == true }
    }

    // MARK: - Methods

    func loadTracks() {
        isLoading = true
        let fetchedTracks = fetchEntityTracks()

        // Albums with real track numbering force disc/track ordering and show the
        // numbers; everything else follows the user's saved global sort.
        let hasCompleteAlbumOrdering = entity is AlbumEntity
            && Track.hasPlausibleTrackNumbers(fetchedTracks)
        showsTrackNumbers = hasCompleteAlbumOrdering
        applyTrackOrdering(hasCompleteAlbumOrdering: hasCompleteAlbumOrdering)

        self.tracks = fetchedTracks
        loadArtworkAndBio()
        self.isLoading = false
    }

    private func fetchEntityTracks() -> [Track] {
        if entity is ArtistEntity {
            return libraryManager.getTracksForArtist(entity.name)
        } else if let albumEntity = entity as? AlbumEntity {
            return libraryManager.getTracksForAlbum(albumEntity)
        }
        return []
    }

    private func applyTrackOrdering(hasCompleteAlbumOrdering: Bool) {
        if hasCompleteAlbumOrdering {
            trackTableSortOrder = [
                KeyPathComparator(\Track.sortableDiscNumber, order: .forward),
                KeyPathComparator(\Track.sortableTrackNumber, order: .forward)
            ]
        } else if let savedSort = UserDefaults.standard.dictionary(forKey: "trackTableSortOrder"),
                  let key = savedSort["key"] as? String,
                  let ascending = savedSort["ascending"] as? Bool,
                  let field = TrackSortField.from(storageKey: key) {
            trackTableSortOrder = [field.getComparator(ascending: ascending)]
        }
    }

    private func loadArtworkAndBio() {
        let database = libraryManager.databaseManager
        if entity is ArtistEntity {
            (artworkData, artistBio) = database.getArtistArtworkAndBio(for: entity.name)
        } else {
            artworkData = (entity as? AlbumEntity)?.albumId.flatMap { database.getArtworkData(albumId: $0, trackId: nil) }
            artistBio = nil
        }
    }

    func playTrack(_ track: Track) {
        playlistManager.playTrack(track, fromTracks: tracks)
        selectedTrackID = track.id
    }

    func playEntity(shuffle: Bool = false) {
        guard !tracks.isEmpty else { return }

        NotificationCenter.default.post(
            name: .playEntityTracks,
            object: entity,
            userInfo: [
                "shuffle": shuffle,
                "entityId": entity.id.uuidString
            ]
        )
    }
}
