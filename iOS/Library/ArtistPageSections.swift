//
// ArtistPageSections (iOS)
//
// Header, top-songs selection, biography sheet, and loading helpers for
// ArtistPage.
//

import SwiftUI

struct ArtistHeaderAppearance {
    var photoData: Data?
    var tintSource: Data?
    var headerTint: Color?
    var scrolledAway = false
}

enum ArtistBioState {
    case none
    case collapsed(String)
    case expanded(String)

    var text: String? {
        switch self {
        case .none: return nil
        case .collapsed(let bio), .expanded(let bio): return bio
        }
    }
}

extension ArtistPage {
    // MARK: - Header

    var displayName: String {
        LibraryFilterType.artists.localizedDisplay(artistName)
    }

    var header: some View {
        VStack(spacing: 0) {
            photo
                .frame(width: 180, height: 180)
                .padding(.top, 8)

            Text(displayName)
                .font(.largeTitle.weight(.bold))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.center)
                .padding(.top, 16)

            HStack(spacing: 28) {
                Button {
                    if let bio = bioState.text { bioState = .expanded(bio) }
                } label: {
                    HeroCircleLabel(systemImage: "info", side: 48)
                }
                .buttonStyle(.plain)
                .disabled(bioState.text?.isEmpty ?? true)
                .opacity(bioState.text?.isEmpty ?? true ? 0.4 : 1)
                .accessibilityLabel(String(localized: "Biography"))

                HeroPlayButton(shape: .circle, isDisabled: tracks.isEmpty, action: playAll)

                Button(action: shuffleAll) {
                    HeroCircleLabel(systemImage: Icons.shuffleFill, side: 48)
                }
                .buttonStyle(.plain)
                .disabled(tracks.isEmpty)
                .accessibilityLabel(String(localized: "Shuffle"))
            }
            .padding(.top, 16)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 24)
    }

    /// The five most played, in album order while nothing has been played.
    var topSongs: [Track] {
        guard tracks.contains(where: { $0.playCount > 0 }) else {
            return Array(tracks.prefix(Self.topSongCount))
        }
        return Array(
            tracks.enumerated()
                .sorted { ($0.element.playCount, -$0.offset) > ($1.element.playCount, -$1.offset) }
                .prefix(Self.topSongCount)
                .map(\.element)
        )
    }

    /// "Top Songs ›", opening every song of the artist when there are more.
    @ViewBuilder var topSongsHeader: some View {
        let title = Text(String(localized: "Top Songs"))
        if tracks.count > Self.topSongCount {
            NavigationLink(
                value: LibraryDestination.tracks(
                    LibraryFilterItem(name: artistName, count: tracks.count, filterType: .artists)
                )
            ) {
                HStack(spacing: 4) {
                    sectionTitle(title)
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.secondaryText)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            sectionTitle(title)
        }
    }

    func sectionTitle(_ title: Text) -> some View {
        title
            .font(.title3.weight(.bold))
            // Explicit: a list header otherwise dims its text to secondary.
            .foregroundStyle(Color.primary)
            .textCase(nil)
    }

    var bioSheet: some View {
        NavigationStack {
            ScrollView {
                Text(bioState.text ?? "")
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .navigationTitle(displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { isShowingBio.wrappedValue = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var photo: some View {
        Group {
            // The thumbnail fills in while the discography query runs.
            if let photo = appearance.photoData ?? appearance.tintSource {
                ArtworkTile(
                    data: photo,
                    cacheKey: ArtworkCacheKey.artistDetail(artistName),
                    cornerRadius: 90,
                    maxPixelSize: 720
                )
            } else {
                ZStack {
                    Circle()
                        .fill(Color.secondary.opacity(0.15))
                    Text(artistName.artistInitials)
                        // Inside the fixed 180 pt photo circle, so the
                        // initials scale with Dynamic Type but stay capped.
                        .font(.system(size: min(initialsSize, 120), weight: .medium, design: .rounded))
                        .foregroundColor(.secondary)
                }
            }
        }
        .clipShape(Circle())
        // The artist name sits in the header right below; the photo is
        // decoration for VoiceOver.
        .accessibilityHidden(true)
    }

    // MARK: - Loading

    func play(_ track: Track) {
        playlistManager.play(track, source: .library(context: tracks))
    }

    func playAll() {
        playlistManager.playLibrary(tracks)
    }

    func shuffleAll() {
        playlistManager.shuffleLibrary(tracks)
    }

    func scheduleLoad() {
        loadTask?.cancel()
        loadTask = Task {
            await load()
        }
    }

    func load() async {
        let name = artistName
        let libraryManager = libraryManager

        let loaded = await Task.detached(priority: .userInitiated) {
            let tracks = libraryManager.getTracksForArtist(name)
            // Row thumbnails; the photo header keeps the full artwork.
            let info = libraryManager.getArtistArtworkAndBio(for: name)
            let albums = AlbumCarousel.albums(from: tracks)
            return (tracks: tracks, albums: albums, photo: info.artworkData, bio: info.bio)
        }.value

        guard !Task.isCancelled else { return }
        tracks = loaded.tracks
        albums = loaded.albums
        appearance.photoData = loaded.photo
        if let loadedBio = loaded.bio {
            if case .expanded = bioState {
                bioState = .expanded(loadedBio)
            } else {
                bioState = .collapsed(loadedBio)
            }
        } else {
            bioState = .none
        }
    }
}
