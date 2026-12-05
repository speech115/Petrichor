import SwiftUI

/// A shelf tile for an album or artist: square artwork (round for artists)
/// with the name and a subtitle under it. Clicking it calls `onOpen`.
///
/// Entities carry no artwork, so the tile reads its own thumbnail off the
/// main thread once it is on screen.
struct EntityTile: View {
    let entity: any Entity
    let subtitle: String?
    var size: CGFloat = 160
    /// Shelves set the name semibold; the Music app's grids and search results don't.
    var titleWeight: Font.Weight = .semibold
    var onPlay: (() -> Void)?
    let onOpen: () -> Void

    @EnvironmentObject private var libraryManager: LibraryManager
    @State private var image: PlatformImage?
    /// Bumped when the artwork behind this tile may have changed, to rerun the load.
    @State private var artworkVersion = 0
    @State private var isHovered = false

    private var isArtist: Bool { entity is ArtistEntity }

    /// Decoded covers by album id or artist name: a shelf shown again draws them
    /// at once instead of reading the database and filling in tile by tile.
    @MainActor private static let imageCache = NSCache<NSString, PlatformImage>()

    private var cacheKey: NSString {
        if isArtist { return "artist-\(entity.name)" as NSString }
        return "album-\((entity as? AlbumEntity)?.albumId.map(String.init) ?? entity.name)" as NSString
    }

    var body: some View {
        VStack(alignment: isArtist ? .center : .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                Button(action: onOpen) {
                    artwork
                        .frame(width: size, height: size)
                        .clipShape(isArtist ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 10, style: .continuous)))
                        .overlay {
                            if isArtist {
                                Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                            } else {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                            }
                        }
                        .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
                }
                .buttonStyle(.plain)

                if let onPlay, !isArtist, isHovered {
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
                }
            }

            Button(action: onOpen) {
                VStack(alignment: isArtist ? .center : .leading, spacing: 2) {
                    Text(entity.displayName)
                        .font(.system(size: 13, weight: titleWeight))
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .frame(width: size, alignment: isArtist ? .center : .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: size, alignment: isArtist ? .center : .leading)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
        .task(id: [entity.id.hashValue, artworkVersion]) {
            if artworkVersion == 0, let cached = Self.imageCache.object(forKey: cacheKey) {
                image = cached
                return
            }
            let data = await loadThumbnail()
            // The detached read can't be cancelled; drop its result if the tile moved on.
            guard !Task.isCancelled else { return }
            image = data.flatMap(PlatformImage.init(data:))
            if let image { Self.imageCache.setObject(image, forKey: cacheKey) }
        }
        // ponytail: every artist tile reloads on any artist photo change; filter by
        // name if the background fetch makes visible shelves stutter.
        .onReceive(NotificationCenter.default.publisher(for: .artistArtworkDidChange).receive(on: RunLoop.main)) { _ in
            if isArtist { artworkVersion += 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryDataDidChange).receive(on: RunLoop.main)) { _ in
            artworkVersion += 1
        }
    }

    private func loadThumbnail() async -> Data? {
        // Artwork embedded in the entity is a snapshot: after a change, read the database.
        let embedded = entity.displayArtwork
        if artworkVersion == 0, let embedded { return embedded }
        let database = libraryManager.databaseManager
        let name = entity.name
        let albumId = (entity as? AlbumEntity)?.albumId
        let isArtist = isArtist
        return await Task.detached(priority: .userInitiated) {
            if isArtist { return database.getArtistArtworkThumbnail(name: name) }
            guard let albumId else { return nil }
            return database.getAlbumArtworkThumbnail(albumId: albumId)
                ?? database.getArtworkData(albumId: albumId, trackId: nil)
        }.value ?? embedded
    }

    @ViewBuilder private var artwork: some View {
        if let image = image ?? (artworkVersion == 0 ? Self.imageCache.object(forKey: cacheKey) : nil) {
            Image(platformImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Rectangle()
                .fill(Color.secondary.opacity(0.2))
                .overlay {
                    if isArtist {
                        Text(entity.name.artistInitials)
                            .font(.system(size: size * 0.3, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    } else {
                        Image(systemName: Icons.opticalDiscFill)
                            .font(.system(size: size * 0.22))
                            .foregroundStyle(.secondary)
                    }
                }
        }
    }
}

/// A titled horizontal row of tiles, as the iPhone's shelves.
struct EntityShelf<Content: View>: View {
    let title: String
    /// The page's side margin. The shelf itself spans the full width and keeps
    /// this margin inside its scroll, so tiles scroll out at the window's edge
    /// instead of being cut short of it, as in the Music app.
    var horizontalInset: CGFloat = 0
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title2.bold())
                .padding(.horizontal, horizontalInset)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    content()
                }
            }
            .contentMargins(.horizontal, horizontalInset, for: .scrollContent)
            // A horizontal ScrollView is greedy vertically; keep the shelf at its tiles' height.
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
