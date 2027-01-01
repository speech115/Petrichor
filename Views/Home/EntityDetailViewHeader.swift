import SwiftUI

extension EntityDetailView {
    // MARK: - Header

    /// Matches Apple Music's album & artist header: title vertically centered
    /// beside the cover, controls aligned to its bottom edge. An album page
    /// uses the playlist page's insets, as in the Music app.
    var entityHeader: some View {
        PlaylistHeader(insets: headerInsets) {
            HStack(alignment: .bottom, spacing: 32) {
                entityArtwork

                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)
                    switch entity {
                    case .artist: artistEntityInfo
                    case .album(let album): albumInfo(album)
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
        entity.isArtist
            ? EdgeInsets(top: 20, leading: 20, bottom: 20, trailing: 20)
            : DetailPageStyle.coverHeaderInsets
    }

    private var displayedArtworkData: Data? {
        if artworkDeleted { return nil }
        return overrideArtworkData ?? artworkData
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
                        if entity.isArtist {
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
        .if(entity.isArtist) { $0.detailArtistArtworkFrame() }
        .if(!entity.isArtist) { $0.detailArtworkFrame() }
        .contentShape(Rectangle())
        .onTapGesture {
            if entity.isArtist {
                showingImagePicker = true
            }
        }
        .overlay {
            if entity.isArtist {
                artistArtworkEditOverlay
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

    private var artistArtworkEditOverlay: some View {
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

            trackStats
        }
    }

    private func albumInfo(_ album: AlbumEntity) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entity.name)
                .font(DetailPageStyle.titleFont)
                .lineLimit(2)

            if let artistName = album.artistName, !artistName.isEmpty {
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
                ForEach(Array(albumFacts(album).enumerated()), id: \.offset) { index, fact in
                    if index > 0 { Text(verbatim: "·") }
                    fact
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
        }
    }

    private func albumFacts(_ album: AlbumEntity) -> [AnyView] {
        var facts: [AnyView] = []
        if let genre = albumGenre { facts.append(AnyView(Text(genre))) }
        if let year = album.year, !year.isEmpty { facts.append(AnyView(Text(year))) }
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

    private var albumGenre: String? {
        guard let genre = tracks.first?.genre, !genre.isEmpty, genre != "Unknown Genre" else { return nil }
        return genre
    }

    private var trackStats: some View {
        HStack {
            Text(String(localized: "\(tracks.count) songs"))
            if !tracks.isEmpty {
                Text(verbatim: "•")
                Text(HelperUtils.formattedDurationSummary(totalTrackDuration))
            }
        }
        .font(.subheadline)
        .foregroundColor(.secondary)
    }

    private var entityControls: some View {
        PlayShuffleButtons(
            onPlay: { playEntity() },
            onShuffle: { playEntity(shuffle: true) },
            isDisabled: tracks.isEmpty
        )
    }
}
