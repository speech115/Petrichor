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

    /// Decoded covers by album id or artist name: bounded so large libraries
    /// never grow memory without limit, and keyed by target pixel size.
    @MainActor private static let imageCache: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    @MainActor private static var artistCacheKeys: [String: Set<NSString>] = [:]

    @MainActor
    private static func evictArtistCache(name: String?) {
        if let name {
            for key in artistCacheKeys.removeValue(forKey: name) ?? [] {
                imageCache.removeObject(forKey: key)
            }
        } else {
            for keys in artistCacheKeys.values {
                for key in keys { imageCache.removeObject(forKey: key) }
            }
            artistCacheKeys.removeAll()
        }
    }

    private var targetPixelSize: Int {
        max(64, Int(ceil(size * 2)))
    }

    private var cacheKey: NSString {
        if isArtist { return "artist-\(entity.name)@\(targetPixelSize)" as NSString }
        return "album-\((entity as? AlbumEntity)?.albumId.map(String.init) ?? entity.name)@\(targetPixelSize)" as NSString
    }

    var body: some View {
        // The whole tile, cover and caption, is one button, as the Music app's.
        Button(action: onOpen) {
            VStack(alignment: isArtist ? .center : .leading, spacing: 6) {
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
            }
            .frame(width: size, alignment: isArtist ? .center : .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topLeading) {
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
                .frame(width: size, height: size, alignment: .bottomLeading)
            }
        }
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
            let decoded = await loadAndDecodeThumbnail()
            guard !Task.isCancelled else { return }
            image = decoded.map { PlatformImage.from(cgImage: $0) }
            if let image, let decoded {
                let cost = decoded.bytesPerRow * decoded.height
                Self.imageCache.setObject(image, forKey: cacheKey, cost: cost)
                if isArtist {
                    Self.artistCacheKeys[entity.name, default: []].insert(cacheKey)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .artistArtworkDidChange).receive(on: RunLoop.main)) { note in
            guard isArtist else { return }
            let changedName = note.userInfo?["artistName"] as? String
            if let changedName, changedName != entity.name {
                return
            }
            Self.evictArtistCache(name: changedName)
            artworkVersion += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryDataDidChange).receive(on: RunLoop.main)) { _ in
            artworkVersion += 1
        }
    }

    private func loadAndDecodeThumbnail() async -> CGImage? {
        // Artwork embedded in the entity is a snapshot: after a change, read the database.
        let embedded = entity.displayArtwork
        let database = libraryManager.databaseManager
        let name = entity.name
        let albumId = (entity as? AlbumEntity)?.albumId
        let isArtist = isArtist
        let useEmbeddedFirst = artworkVersion == 0
        let pixelSize = targetPixelSize
        return await Task.detached(priority: .userInitiated) {
            let data: Data?
            if useEmbeddedFirst, let embedded {
                data = embedded
            } else if isArtist {
                data = database.getArtistArtworkThumbnail(name: name) ?? embedded
            } else if let albumId {
                data = database.getAlbumArtworkThumbnail(albumId: albumId)
                    ?? database.getArtworkData(albumId: albumId, trackId: nil)
                    ?? embedded
            } else {
                data = embedded
            }
            return data.flatMap { ImageUtils.downsampleCGImage(from: $0, maxPixelSize: pixelSize) }
        }.value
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
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, horizontalInset)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 20) {
                    content()
                }
            }
            .contentMargins(.horizontal, horizontalInset, for: .scrollContent)
            // A horizontal ScrollView is greedy vertically; keep the shelf at its tiles' height.
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
