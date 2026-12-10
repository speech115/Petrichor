#if os(macOS)
import SwiftUI

/// A playlist on the Home shelf: its cover (pinned cover, saved artwork or
/// the four-cover collage) with the name and song count under it.
struct PlaylistTile: View {
    let playlist: Playlist
    var onPlay: (() -> Void)?
    let onOpen: () -> Void

    private static let size = HomePage.tileSize
    private static let pixelSize = Int(ceil(HomePage.tileSize * 2))
    @MainActor private static let decodedCache: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.countLimit = 100
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    @EnvironmentObject private var libraryManager: LibraryManager
    @State private var artwork: SidebarItemArtwork?
    @State private var decodedImage: PlatformImage?
    @State private var isHovered = false

    @MainActor
    init(playlist: Playlist, onPlay: (() -> Void)? = nil, onOpen: @escaping () -> Void) {
        self.playlist = playlist
        self.onPlay = onPlay
        self.onOpen = onOpen
        let resolved = PlaylistSidebarArtwork.resolve(for: playlist)
        _artwork = State(initialValue: resolved)
        if case .data(let data) = resolved {
            let key = "\(playlist.id.uuidString)-\(ArtworkCacheKey.data(data))" as NSString
            _decodedImage = State(initialValue: Self.decodedCache.object(forKey: key))
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        // The whole tile, cover and caption, is one button, as the Music app's.
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 6) {
                cover
                    .frame(width: Self.size, height: Self.size)
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                    .shadow(color: .black.opacity(0.14), radius: 6, y: 3)

                VStack(alignment: .leading, spacing: 2) {
                    Text(PlaylistDisplay.name(for: playlist))
                        .font(.system(size: 13, weight: .semibold))
                    Text(String(localized: "\(playlist.trackCount) songs"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(width: Self.size, alignment: .leading)
            }
            .frame(width: Self.size, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topLeading) {
            if let onPlay, playlist.trackCount > 0, isHovered {
                Button(action: onPlay) {
                    Image(systemName: Icons.playFill)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .interactiveGlassCircle()
                .padding(8)
                .help("Play")
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
                .frame(width: Self.size, height: Self.size, alignment: .bottomLeading)
            }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
        .task(id: playlist.id) {
            await loadCover()
        }
    }

    private func loadCover() async {
        var resolved = PlaylistSidebarArtwork.resolve(for: playlist)
        if resolved == nil {
            resolved = await PlaylistSidebarArtwork.resolveOrWarmCollage(
                for: playlist,
                database: libraryManager.databaseManager
            )
        }
        guard !Task.isCancelled else { return }
        artwork = resolved
        guard case .data(let data) = resolved else {
            decodedImage = nil
            return
        }
        let key = "\(playlist.id.uuidString)-\(ArtworkCacheKey.data(data))" as NSString
        if let cached = Self.decodedCache.object(forKey: key) {
            decodedImage = cached
            return
        }
        let pixelSize = Self.pixelSize
        let cgImage = await Task.detached(priority: .userInitiated) {
            ImageUtils.downsampleCGImage(from: data, maxPixelSize: pixelSize)
        }.value
        guard !Task.isCancelled else { return }
        let decoded = cgImage.map { PlatformImage.from(cgImage: $0) }
        if let decoded, let cgImage {
            Self.decodedCache.setObject(decoded, forKey: key, cost: cgImage.bytesPerRow * cgImage.height)
        }
        decodedImage = decoded
    }

    @ViewBuilder private var cover: some View {
        switch artwork {
        case .data:
            if let decodedImage {
                Image(platformImage: decodedImage)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        case .playlistCover(let cover):
            PlaylistCoverView(cover: cover, cornerRadius: 10)
                // The Music app keeps the cover tiles light in Dark Mode too.
                .environment(\.colorScheme, .light)
        case nil:
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            Color.secondary.opacity(0.15)
            Image(systemName: Icons.musicNoteList)
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
        }
    }
}
#endif
