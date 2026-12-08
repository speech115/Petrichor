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

    var isPersonEntity: Bool {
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
}
