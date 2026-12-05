import SwiftUI

struct EntityDetailView: View {
    let entity: any Entity
    let onBack: (() -> Void)?

    @EnvironmentObject var playlistManager: PlaylistManager
    @EnvironmentObject var libraryManager: LibraryManager
    @State private var tracks: [Track] = []
    @State private var selectedTrackID: String?
    @State private var isLoading = true
    @State private var showsTrackNumbers = true
    @State private var isArtworkHovered = false
    @State private var showingImagePicker = false
    @State private var showingBioPopover = false
    @State private var searchText = ""
    @State private var overrideArtworkData: Data?
    /// Full-size cover or artist photo, read from the database when the page
    /// opens: the entity cache carries no artwork.
    @State private var artworkData: Data?
    @State private var artworkDeleted = false
    @State private var artistBio: String?
    /// The album's release date and copyright, from its first song's full tags.
    @State private var albumRelease: (date: String?, copyright: String?)?

    init(entity: any Entity, onBack: (() -> Void)? = nil) {
        self.entity = entity
        self.onBack = onBack
    }

    @AppStorage("trackTableRowSize")
    private var trackTableRowSize: TableRowSize = .expanded

    @State private var trackTableSortOrder = [KeyPathComparator(\Track.title)]

    var body: some View {
        GeometryReader { geometry in
            if let list = trackList(topSafeArea: geometry.safeAreaInsets.top) {
                // Whole page scrolls with the songs, matching PlaylistDetailView
                // and Apple Music's album/artist pages.
                list.ignoresSafeArea(.container, edges: .top)
            } else {
                VStack(spacing: 0) {
                    entityHeader
                    nonListContent
                }
            }
        }
        .toolbar { entityToolbar }
        .onAppear {
            loadTracks()
        }
        .onChange(of: entity.id) { oldValue, newValue in
            if oldValue != newValue {
                searchText = ""
                loadTracks()
            }
        }
    }

    // MARK: - Toolbar

    private var searchPlaceholder: String {
        isPersonEntity ? String(localized: "Find in Artist") : String(localized: "Find in Album")
    }

    @ToolbarContentBuilder private var entityToolbar: some ToolbarContent {
        if let onBack {
            ToolbarItem(placement: .navigation) {
                Button(action: onBack) {
                    Label("Back", systemImage: "chevron.left")
                }
                .help("Back")
            }
        }

        ToolbarItemGroup(placement: .automatic) {
            Menu {
                Button("Play", systemImage: Icons.playFill) { playEntity() }
                Button("Shuffle", systemImage: Icons.shuffleFill) { playEntity(shuffle: true) }
                if isPersonEntity {
                    Divider()
                    Button("Update image", systemImage: "photo") {
                        showingImagePicker = true
                    }
                }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .menuIndicator(.hidden)
            .help("More")

            if !(entity is AlbumEntity) {
                TrackTableOptionsDropdown(
                    sortOrder: $trackTableSortOrder,
                    tableRowSize: $trackTableRowSize,
                    isToolbarItem: true
                )
            }
        }
        ToolbarSpacer(.fixed)
        ToolbarItem(placement: .automatic) {
            SearchInputField(
                text: $searchText,
                placeholder: searchPlaceholder,
                fontSize: 13,
                controlSize: .large
            )
            .frame(width: 327)
        }
    }

    // MARK: - Content

    private var visibleTracks: [Track] {
        PlaylistFind.filter(tracks, query: searchText)
    }

    private func trackList(topSafeArea: CGFloat) -> TrackView? {
        let filtered = visibleTracks
        guard !isLoading, !filtered.isEmpty else { return nil }
        return TrackView(
            tracks: filtered,
            selectedTrackID: $selectedTrackID,
            playlistID: nil,
            entityID: entity.id,
            layout: entity is AlbumEntity ? .album : .standard,
            showsTrackNumbers: showsTrackNumbers,
            sortOrder: $trackTableSortOrder,
            onPlayTrack: { track in
                playTrack(track)
            },
            contextMenuItems: { track, _ in
                TrackContextMenu.createMenuItems(
                    for: track,
                    playlistManager: playlistManager,
                    currentContext: .library
                )
            },
            pageHeader: AnyView(entityHeader),
            pageFooter: entity is AlbumEntity ? AnyView(albumFooter) : nil,
            topSafeArea: topSafeArea
        )
    }

    @ViewBuilder private var nonListContent: some View {
        if isLoading {
            loadingView
        } else if !tracks.isEmpty, visibleTracks.isEmpty {
            ContentUnavailableView.search(text: searchText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            emptyView
        }
    }

    // MARK: - Header

    /// Matches Apple Music's album & artist header: title vertically centered
    /// beside the cover, controls aligned to its bottom edge. An album page
    /// uses the playlist page's insets, as in the Music app.
    private var entityHeader: some View {
        PlaylistHeader(insets: headerInsets) {
            HStack(alignment: .bottom, spacing: 32) {
                entityArtwork

                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)
                    if entity is AlbumEntity {
                        albumEntityInfo
                    } else {
                        artistEntityInfo
                    }
                    Spacer(minLength: 16)
                    entityControls
                }
                .frame(height: DetailPageStyle.artworkSize)

                Spacer()
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var headerInsets: EdgeInsets {
        entity is AlbumEntity
            ? DetailPageStyle.coverHeaderInsets
            : EdgeInsets(top: 20, leading: 20, bottom: 20, trailing: 20)
    }

    private var displayedArtworkData: Data? {
        if artworkDeleted { return nil }
        return overrideArtworkData ?? artworkData
    }

    private var isPersonEntity: Bool {
        entity is ArtistEntity
    }

    private var entityArtwork: some View {
        Group {
            if let artworkData = displayedArtworkData,
               let platformImage = PlatformImage(data: artworkData) {
                Image(platformImage: platformImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(Color.secondary.opacity(0.2))
                    .overlay {
                        if isPersonEntity {
                            Text(entity.name.artistInitials)
                                .font(.system(size: 64, weight: .medium, design: .rounded))
                                .foregroundColor(.secondary)
                        } else {
                            Image(systemName: Icons.opticalDiscFill)
                                .font(.system(size: 64))
                                .foregroundColor(.secondary)
                        }
                    }
            }
        }
        .if(isPersonEntity) { $0.detailArtistArtworkFrame() }
        .if(!isPersonEntity) { $0.detailArtworkFrame() }
        .contentShape(Rectangle())
        .onTapGesture {
            if isPersonEntity {
                showingImagePicker = true
            }
        }
        .overlay {
            if isPersonEntity {
                Circle()
                    .fill(Color.black.opacity(0.4))
                    .frame(width: DetailPageStyle.artworkSize, height: DetailPageStyle.artworkSize)
                    .overlay(
                        VStack(spacing: 4) {
                            Image(systemName: "pencil")
                                .font(.system(size: 24, weight: .medium))
                            Text("Update image")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(.white)
                    )
                    .opacity(isArtworkHovered ? 1 : 0)
                    .animation(.easeInOut(duration: 0.15), value: isArtworkHovered)
                    .allowsHitTesting(false)
            }
        }
        .onHover { hovering in
            isArtworkHovered = hovering
        }
        .sheet(isPresented: $showingImagePicker) {
            ArtistImageSheet(
                artistName: entity.name,
                artistId: libraryManager.getArtistId(for: entity.name),
                isPresented: $showingImagePicker
            ) { newImageData in
                if let newImageData {
                    overrideArtworkData = newImageData
                    artworkDeleted = false
                } else {
                    overrideArtworkData = nil
                    artworkDeleted = true
                }
            }
        }
    }

    private var artistEntityInfo: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entity.name)
                .font(DetailPageStyle.titleFont)
                .lineLimit(2)

            if let bio = artistBio, !bio.isEmpty {
                Button {
                    showingBioPopover.toggle()
                } label: {
                    Text(bio)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showingBioPopover, arrowEdge: .bottom) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(entity.name)
                                .font(.headline)
                            Text(bio)
                                .font(.body)
                                .textSelection(.enabled)
                        }
                        .padding(16)
                    }
                    .frame(width: 380)
                    .frame(maxHeight: 320)
                }
            }

            trackStats()
        }
    }

    private var albumEntityInfo: some View {
        let albumEntity = entity as? AlbumEntity

        return VStack(alignment: .leading, spacing: 4) {
            Text(entity.name)
                .font(DetailPageStyle.titleFont)
                .lineLimit(2)

            if let artistName = albumEntity?.artistName, !artistName.isEmpty {
                // The album's artist in the accent, linking to the artist's
                // page, as in the Music app.
                Text(artistName)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.tint)
                    .lineLimit(1)
                    .link {
                        NotificationCenter.default.post(
                            name: .goToLibraryFilter,
                            object: nil,
                            userInfo: ["filterType": LibraryFilterType.artists, "filterValue": artistName]
                        )
                    }
            }

            // Genre · year · Lossless, as the Music app; the song count and
            // length are in the footer under the list.
            HStack(spacing: 4) {
                ForEach(Array(albumFacts.enumerated()), id: \.offset) { index, fact in
                    if index > 0 { Text(verbatim: "·") }
                    fact
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
        }
    }

    private var albumFacts: [AnyView] {
        var facts: [AnyView] = []
        if let genre = albumGenre { facts.append(AnyView(Text(genre))) }
        if let year = (entity as? AlbumEntity)?.year, !year.isEmpty { facts.append(AnyView(Text(year))) }
        if isAlbumFullyLossless {
            facts.append(AnyView(HStack(spacing: 2) {
                Image(Icons.customLossless)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 13, height: 13)
                Text("Lossless")
            }))
        }
        return facts
    }

    /// Release date, song count and length, copyright: under the list, as the Music app.
    private var albumFooter: some View {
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
        albumRelease = (Self.formattedReleaseDate(full.releaseDate), copyright)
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

    private var albumGenre: String? {
        guard let genre = tracks.first?.genre, !genre.isEmpty, genre != "Unknown Genre" else { return nil }
        return genre
    }

    // Shared track count + duration stats line
    private func trackStats<Leading: View, Trailing: View>(
        @ViewBuilder leading: () -> Leading = { EmptyView() },
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) -> some View {
        HStack {
            leading()
            statText(String(localized: "\(tracks.count) songs"))
            if !tracks.isEmpty {
                statDot
                statText(HelperUtils.formattedDurationSummary(totalTrackDuration))
                trailing()
            }
        }
    }

    private func statText(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundColor(.secondary)
    }

    private var statDot: some View {
        Text("•").font(.subheadline).foregroundColor(.secondary)
    }

    private var entityControls: some View {
        PlayShuffleButtons(
            onPlay: { playEntity() },
            onShuffle: { playEntity(shuffle: true) },
            isDisabled: tracks.isEmpty
        )
    }

    // MARK: - Views

    private var loadingView: some View {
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

    private var emptyView: some View {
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

    private var totalTrackDuration: Double {
        tracks.reduce(0) { $0 + HelperUtils.sanitizedDuration($1.duration) }
    }

    private var isAlbumFullyLossless: Bool {
        guard entity is AlbumEntity, !tracks.isEmpty else { return false }
        return tracks.allSatisfy { $0.lossless == true }
    }
}

// MARK: - Methods

extension EntityDetailView {
    private func loadTracks() {
        isLoading = true

        let fetchedTracks: [Track]

        if entity is ArtistEntity {
            fetchedTracks = libraryManager.getTracksForArtist(entity.name)
        } else if let albumEntity = entity as? AlbumEntity {
            fetchedTracks = libraryManager.getTracksForAlbum(albumEntity)
        } else {
            fetchedTracks = []
        }

        // Albums with real track numbering force disc/track ordering and show the
        // numbers; everything else follows the user's saved global sort.
        let hasCompleteAlbumOrdering = entity is AlbumEntity
            && Track.hasPlausibleTrackNumbers(fetchedTracks)
        showsTrackNumbers = hasCompleteAlbumOrdering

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

        self.tracks = fetchedTracks

        let database = libraryManager.databaseManager
        if entity is ArtistEntity {
            (artworkData, artistBio) = database.getArtistArtworkAndBio(for: entity.name)
        } else {
            artworkData = (entity as? AlbumEntity)?.albumId.flatMap { database.getArtworkData(albumId: $0, trackId: nil) }
            artistBio = nil
        }

        self.isLoading = false
    }

    private func playTrack(_ track: Track) {
        playlistManager.playTrack(track, fromTracks: tracks)
        selectedTrackID = track.id
    }

    private func playEntity(shuffle: Bool = false) {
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

// MARK: - Preview

#Preview("Artist Detail") {
    let artist = ArtistEntity(name: "Test Artist", trackCount: 10)

    return EntityDetailView(
        entity: artist,
    ) {}
    .environmentObject(LibraryManager())
    .environmentObject(PlaybackManager(libraryManager: LibraryManager(), playlistManager: PlaylistManager()))
    .environmentObject(PlaylistManager())
    .frame(height: 600)
}

#Preview("Album Detail") {
    let album = AlbumEntity(name: "The Dark Side of the Moon", trackCount: 10, year: "1973")

    return EntityDetailView(
        entity: album,
    ) {}
    .environmentObject(LibraryManager())
    .environmentObject(PlaybackManager(libraryManager: LibraryManager(), playlistManager: PlaylistManager()))
    .environmentObject(PlaylistManager())
    .frame(height: 600)
}
