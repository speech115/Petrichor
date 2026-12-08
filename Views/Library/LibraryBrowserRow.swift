import SwiftUI

/// One row in the Library browser column (Artists, Albums, Genres…), matching
/// Apple Music's circular artist avatars and square album thumbnails.
struct LibraryBrowserRow: View {
    let item: LibrarySidebarItem

    @EnvironmentObject private var libraryManager: LibraryManager
    @State private var thumbnail: PlatformImage?

    @MainActor private static let cache = NSCache<NSString, PlatformImage>()

    private var isArtistRow: Bool {
        !item.filterName.isEmpty && (item.filterType == .artists || item.filterType == .albumArtists)
    }

    private var isAlbumRow: Bool {
        !item.filterName.isEmpty && item.filterType == .albums
    }

    private var cacheKey: NSString? {
        if isArtistRow { return "lib-artist-\(item.filterName)" as NSString }
        if isAlbumRow { return "lib-album-\(item.albumId.map(String.init) ?? item.filterName)" as NSString }
        return nil
    }

    var body: some View {
        // The Music app's artist rows: 54 pt with a 36 pt portrait.
        HStack(spacing: 10) {
            leadingArtwork
            Text(item.filterType.localizedDisplay(item.title))
                .font(.system(size: 13))
                .italic(item.title == item.filterType.unknownPlaceholder)
                .lineLimit(1)
                // The separator starts under the name, as the Music app's.
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .frame(minHeight: 46)
        .task(id: item.id) {
            guard let cacheKey else { return }
            if let cached = Self.cache.object(forKey: cacheKey) {
                thumbnail = cached
                return
            }
            let database = libraryManager.databaseManager
            let name = item.filterName
            let albumId = item.albumId
            let isArtist = isArtistRow
            let data = await Task.detached(priority: .utility) {
                if isArtist { return database.getArtistArtworkThumbnail(name: name) }
                guard let albumId else { return nil }
                return database.getAlbumArtworkThumbnail(albumId: albumId)
            }.value
            guard !Task.isCancelled, let data, let image = PlatformImage(data: data) else { return }
            Self.cache.setObject(image, forKey: cacheKey)
            thumbnail = image
        }
    }

    @ViewBuilder private var leadingArtwork: some View {
        if isArtistRow {
            Group {
                if let thumbnail {
                    Image(platformImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        Color.secondary.opacity(0.2)
                        Image(systemName: "music.microphone")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(Circle())
        } else if isAlbumRow {
            Group {
                if let thumbnail {
                    Image(platformImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        Color.secondary.opacity(0.2)
                        Image(systemName: Icons.opticalDiscFill)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else if let icon = item.icon {
            Image(systemName: icon)
                .font(.system(size: 14))
                .frame(width: 20, height: 20)
        }
    }
}
