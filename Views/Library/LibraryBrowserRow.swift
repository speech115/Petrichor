import SwiftUI

/// One row in the Library browser column (Artists, Albums, Genres…), matching
/// Apple Music's circular artist avatars and square album thumbnails.
struct LibraryBrowserRow: View {
    private enum Artwork {
        case artist(name: String)
        case album(id: Int64?, name: String)
        case symbol(String)

        init(for item: LibraryFilterItem) {
            switch item.filterType {
            case _ where item.isAllItem: self = .symbol(item.filterType.allItemIcon)
            case .artists, .albumArtists: self = .artist(name: item.name)
            case .albums: self = .album(id: item.albumId, name: item.name)
            case .composers, .genres, .decades, .years: self = .symbol(item.filterType.icon)
            }
        }

        var cacheKey: NSString? {
            switch self {
            case .artist(let name): "lib-artist-\(name)" as NSString
            case let .album(id, name): "lib-album-\(id.map(String.init) ?? name)" as NSString
            case .symbol: nil
            }
        }

        func thumbnailData(in database: DatabaseManager) -> Data? {
            switch self {
            case .artist(let name): database.getArtistArtworkThumbnail(name: name)
            case .album(let id, _): id.flatMap { database.getAlbumArtworkThumbnail(albumId: $0) }
            case .symbol: nil
            }
        }
    }

    let item: LibraryFilterItem

    @EnvironmentObject private var libraryManager: LibraryManager
    @State private var thumbnail: PlatformImage?

    @MainActor private static let cache: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    private static let thumbnailPixelSize = 72

    var body: some View {
        // The Music app's artist rows: 54 pt with a 36 pt portrait.
        HStack(spacing: 10) {
            leadingArtwork
            Text(item.isAllItem ? item.filterType.allItemsTitle : item.filterType.localizedDisplay(item.name))
                .font(.system(size: 13))
                .italic(item.name == item.filterType.unknownPlaceholder)
                .lineLimit(1)
                // The separator starts under the name, as the Music app's.
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .frame(minHeight: 46)
        .task(id: item.id) { await loadThumbnail() }
    }

    private func loadThumbnail() async {
        let artwork = Artwork(for: item)
        guard let cacheKey = artwork.cacheKey else { return }
        if let cached = Self.cache.object(forKey: cacheKey) {
            thumbnail = cached
            return
        }
        let database = libraryManager.databaseManager
        let pixelSize = Self.thumbnailPixelSize
        let cgImage = await Task.detached(priority: .utility) {
            artwork.thumbnailData(in: database)
                .flatMap { ImageUtils.downsampleCGImage(from: $0, maxPixelSize: pixelSize) }
        }.value
        guard !Task.isCancelled, let cgImage else { return }
        let image = PlatformImage.from(cgImage: cgImage)
        Self.cache.setObject(image, forKey: cacheKey, cost: cgImage.bytesPerRow * cgImage.height)
        thumbnail = image
    }

    @ViewBuilder private var leadingArtwork: some View {
        switch Artwork(for: item) {
        case .artist:
            portrait(placeholder: "music.microphone").clipShape(Circle())
        case .album:
            portrait(placeholder: Icons.opticalDiscFill)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        case .symbol(let icon):
            Image(systemName: icon)
                .font(.system(size: 14))
                .frame(width: 20, height: 20)
        }
    }

    private func portrait(placeholder: String) -> some View {
        Group {
            if let thumbnail {
                Image(platformImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color.secondary.opacity(0.2)
                    Image(systemName: placeholder)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 36, height: 36)
    }
}
