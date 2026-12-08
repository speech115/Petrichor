import SwiftUI

struct TrackDetailView: View {
    let track: Track
    let onClose: () -> Void

    @State private var fullTrack: FullTrack?
    @State private var isLoading = true

    @EnvironmentObject var libraryManager: LibraryManager

    var body: some View {
        Group {
            if isLoading && fullTrack == nil {
                VStack {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .scaleEffect(0.8)
                    Text("Loading track details...")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.top, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let fullTrack = fullTrack {
                ScrollView {
                    VStack(spacing: 20) {
                        artworkSection(for: fullTrack)
                        trackInfoSection(for: fullTrack)

                        let items = trackInformationItems(for: fullTrack)
                        if !items.isEmpty {
                            metadataSection(title: String(localized: "Details"), items: items)
                        }

                        FileDetailsSection(fullTrack: fullTrack)
                    }
                    .padding(16)
                }
                .softTopScrollEdgeEffect()
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 48))
                        .foregroundColor(.secondary)
                    Text("Unable to load track details")
                        .font(.headline)
                    Text("The track information could not be retrieved.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            if fullTrack == nil {
                loadFullTrack()
            }
        }
        .onChange(of: track.id) { oldId, newId in
            if oldId != newId {
                isLoading = true
                fullTrack = nil
                loadFullTrack()
            }
        }
    }

    // MARK: - Load Full Track

    private func loadFullTrack() {
        Task {
            do {
                if let loaded = try await libraryManager.fullTrack(for: track) {
                    await MainActor.run {
                        self.fullTrack = loaded
                        self.isLoading = false
                    }
                } else {
                    await MainActor.run {
                        self.isLoading = false
                    }
                }
            } catch {
                Logger.error("Failed to load full track: \(error)")
                await MainActor.run {
                    self.isLoading = false
                }
            }
        }
    }

    // MARK: - Artwork Section

    private func artworkSection(for fullTrack: FullTrack) -> some View {
        Group {
            if let artworkData = fullTrack.artworkData,
               let platformImage = PlatformImage(data: artworkData) {
                Image(platformImage: platformImage)
                    .resizable()
                    .scaledToFill()
                    .id(fullTrack.id)
            } else {
                Rectangle()
                    .fill(Color.secondary.opacity(0.15))
                    .overlay(
                        Image(systemName: Icons.musicNote)
                            .font(.system(size: 52))
                            .foregroundColor(.secondary)
                    )
                    .id("placeholder-\(fullTrack.id)")
            }
        }
        .frame(width: 220, height: 220)
        .clipShape(RoundedRectangle(cornerRadius: DetailPageStyle.artworkCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DetailPageStyle.artworkCornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.12), radius: 10, x: 0, y: 4)
        .padding(.top, 4)
    }

    // MARK: - Track Info Section

    private func trackInfoSection(for fullTrack: FullTrack) -> some View {
        VStack(spacing: 8) {
            Text(fullTrack.title)
                .font(.title2)
                .fontWeight(.semibold)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .textSelection(.enabled)

            Text(LibraryFilterType.artists.localizedDisplay(fullTrack.artist))
                .font(.title3)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .textSelection(.enabled)

            if !fullTrack.album.isEmpty && fullTrack.album != "Unknown Album" {
                Text(fullTrack.album)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }

            if fullTrack.isLossless {
                LosslessLabel()
            }
        }
    }

    // MARK: - Metadata Section Builder

    private func metadataSection(title: String, items: [(label: String, value: String)]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .foregroundColor(.primary)

            VStack(spacing: 8) {
                ForEach(items, id: \.label) { item in
                    HStack(alignment: .top, spacing: 12) {
                        Text(item.label)
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                            .frame(width: 100, alignment: .trailing)

                        Text(item.value)
                            .font(.system(size: 13))
                            .foregroundColor(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.quaternary.opacity(0.5))
            )
        }
    }
}

#Preview {
    let sampleTrack = {
        var track = Track(url: URL(fileURLWithPath: "/sample.mp3"))
        track.title = "Sample Song"
        track.artist = "Sample Artist"
        track.album = "Sample Album"
        track.duration = 245.0
        track.genre = "Electronic"
        track.year = "2024"
        track.trackNumber = 5
        return track
    }()

    TrackDetailView(track: sampleTrack) {}
        .frame(width: 350, height: 700)
        .environmentObject(LibraryManager())
}
