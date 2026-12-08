//
// ArtistPage (iOS)
//
// Artist detail page in Apple Music's layout: the page filled with the
// photo's color, photo and name, then Info / Play / Shuffle. "Top Songs" shows
// the five most played and links to all of them; the albums follow as a
// shelf, and "About" closes the page with the start of the bio (from the
// database cache ArtistBioManager fills, so it works offline); Info or a tap
// on it opens the whole bio. Play
// covers the whole discography. Offline there is no error: whatever the cache
// holds is shown, the rest stays empty.
//

import SwiftUI
import UIKit

struct ArtistPage: View {
    @EnvironmentObject var libraryManager: LibraryManager
    @EnvironmentObject var playbackManager: PlaybackManager
    @EnvironmentObject var playlistManager: PlaylistManager

    let artistName: String
    let zoomNamespace: Namespace.ID

    @State var tracks: [Track] = []
    @State var albums: [AlbumEntity] = []
    @State var appearance = ArtistHeaderAppearance()
    @State var bioState: ArtistBioState = .none
    @State var loadTask: Task<Void, Never>?

    @ScaledMetric(relativeTo: .largeTitle)
    var initialsSize: CGFloat = 56

    var isShowingBio: Binding<Bool> {
        Binding(
            get: {
                if case .expanded = bioState { return true }
                return false
            },
            set: { expanded in
                switch (expanded, bioState) {
                case (true, .collapsed(let text)):
                    bioState = .expanded(text)
                case (false, .expanded(let text)):
                    bioState = .collapsed(text)
                default:
                    break
                }
            }
        )
    }

    static let topSongCount = 5
    private static let headerScrollAway: CGFloat = 310

    var body: some View {
        List {
            Section {
                header
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if !tracks.isEmpty {
                Section {
                    ForEach(topSongs) { track in
                        TrackRow(
                            track: track,
                            onPlay: { play(track) },
                            playlistManager: playlistManager,
                            libraryManager: libraryManager,
                            playbackManager: playbackManager
                        )
                        .equatable()
                        .songRowListStyle()
                        // The page fill shows through, as on the album page.
                        .listRowBackground(Color.clear)
                    }
                } header: {
                    topSongsHeader
                }
            }

            if !albums.isEmpty {
                Section {
                    AlbumCarousel(albums: albums, zoomNamespace: zoomNamespace)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } header: {
                    sectionTitle(Text(String(localized: "Albums")))
                }
            }

            if let bio = bioState.text, !bio.isEmpty {
                Section {
                    Button { bioState = .expanded(bio) } label: {
                        Text(bio)
                            .font(.subheadline)
                            .foregroundStyle(Color.secondaryText)
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .accessibilityHint(String(localized: "Opens the full biography"))
                } header: {
                    sectionTitle(Text(String(localized: "About the Artist")))
                }
            }
        }
        .listStyle(.plain)
        .detailPageFill(appearance.headerTint)
        .sheet(isPresented: isShowingBio) {
            bioSheet
        }
        .navigationBarTitleDisplayMode(.inline)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top > Self.headerScrollAway
        } action: { _, isAway in
            withAnimation(.snappy) { appearance.scrolledAway = isAway }
        }
        .toolbar {
            if appearance.scrolledAway {
                ToolbarItem(placement: .principal) {
                    Button(action: playAll) {
                        Label(displayName, systemImage: Icons.playFill)
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.glass)
                    .disabled(tracks.isEmpty)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                let pin = HomePin.artist(artistName)
                let isPinned = HomePinStore.shared.isPinned(pin)
                Button {
                    HomePinStore.shared.toggle(pin)
                } label: {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                }
                .accessibilityLabel(
                    isPinned ? String(localized: "Unpin from Home") : String(localized: "Pin to Home")
                )
            }
        }
        .detailHeaderTint(cacheID: artistName, imageData: appearance.tintSource ?? appearance.photoData, tint: $appearance.headerTint)
        .task(id: artistName) {
            let database = libraryManager.databaseManager
            let name = artistName
            appearance.tintSource = await Task.detached(priority: .userInitiated) {
                database.getArtistArtworkThumbnail(name: name)
            }.value
        }
        .task(id: artistName) {
            await load()
        }
        .onChange(of: libraryManager.libraryRevision) { _, _ in
            scheduleLoad()
        }
        .onDisappear {
            loadTask?.cancel()
        }
        .overlay {
            if tracks.isEmpty, albums.isEmpty, libraryManager.shouldShowMainUI {
                ContentUnavailableView(
                    String(localized: "No Tracks"),
                    systemImage: Icons.musicNote
                )
            }
        }
    }
}
