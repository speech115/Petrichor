import Foundation
import GRDB

struct FullTrack: Identifiable, Equatable, Hashable, FetchableRecord, PersistableRecord {
    let id = UUID()
    var trackId: Int64?
    let url: URL

    // Core metadata
    var title: String
    var artist: String
    var album: String
    var composer: String
    var genre: String
    var year: String
    var duration: Double
    var trackArtworkData: Data?
    var albumArtworkData: Data?
    var isFavorite: Bool = false
    var playCount: Int = 0
    var lastPlayedDate: Date?
    var dateFavorited: Date?

    // File properties
    let format: String
    var folderId: Int64?

    // Additional metadata
    var albumArtist: String?
    var trackNumber: Int?
    var totalTracks: Int?
    var discNumber: Int?
    var totalDiscs: Int?
    var rating: Int?
    var compilation: Bool = false
    var releaseDate: String?
    var originalReleaseDate: String?
    var bpm: Int?
    var mediaType: String?
    var bitrate: Int?
    var sampleRate: Int?
    var channels: Int?
    var codec: String?
    var bitDepth: Int?
    var lossless: Bool?
    var fileSize: Int64?
    var dateAdded: Date?
    var dateModified: Date?

    // Duplicate tracking
    var isDuplicate: Bool = false
    var primaryTrackId: Int64?
    var duplicateGroupId: String?

    // Sort fields
    var sortTitle: String?
    var sortArtist: String?
    var sortAlbum: String?
    var sortAlbumArtist: String?

    // Extended metadata
    var extendedMetadata: ExtendedMetadata?

    // Album reference
    var albumId: Int64?

    // Computed property for artwork
    var artworkData: Data? {
        if let trackArtwork = trackArtworkData {
            return trackArtwork
        }
        return albumArtworkData
    }

    // MARK: - Initialization

    init(url: URL) {
        self.url = url
        self.title = url.deletingPathExtension().lastPathComponent
        self.artist = "Unknown Artist"
        self.album = "Unknown Album"
        self.composer = "Unknown Composer"
        self.genre = "Unknown Genre"
        self.year = "Unknown Year"
        self.duration = 0
        self.format = url.pathExtension
        self.extendedMetadata = ExtendedMetadata()
    }

    // MARK: - DB Configuration

    static let databaseTableName = "tracks"

    enum Columns {
        static let trackId = Column("id")
        static let folderId = Column("folder_id")
        static let path = Column("path")
        static let filename = Column("filename")
        static let title = Column("title")
        static let artist = Column("artist")
        static let album = Column("album")
        static let composer = Column("composer")
        static let genre = Column("genre")
        static let year = Column("year")
        static let duration = Column("duration")
        static let format = Column("format")
        static let trackArtworkData = Column("track_artwork_data")
        static let dateAdded = Column("date_added")
        static let isFavorite = Column("is_favorite")
        static let dateFavorited = Column("date_favorited")
        static let playCount = Column("play_count")
        static let lastPlayedDate = Column("last_played_date")
        static let albumArtist = Column("album_artist")
        static let trackNumber = Column("track_number")
        static let totalTracks = Column("total_tracks")
        static let discNumber = Column("disc_number")
        static let totalDiscs = Column("total_discs")
        static let rating = Column("rating")
        static let compilation = Column("compilation")
        static let releaseDate = Column("release_date")
        static let originalReleaseDate = Column("original_release_date")
        static let bpm = Column("bpm")
        static let mediaType = Column("media_type")
        static let bitrate = Column("bitrate")
        static let sampleRate = Column("sample_rate")
        static let channels = Column("channels")
        static let codec = Column("codec")
        static let bitDepth = Column("bit_depth")
        static let lossless = Column("lossless")
        static let fileSize = Column("file_size")
        static let dateModified = Column("date_modified")
        static let isDuplicate = Column("is_duplicate")
        static let primaryTrackId = Column("primary_track_id")
        static let duplicateGroupId = Column("duplicate_group_id")
        static let sortTitle = Column("sort_title")
        static let sortArtist = Column("sort_artist")
        static let sortAlbum = Column("sort_album")
        static let sortAlbumArtist = Column("sort_album_artist")
        static let albumId = Column("album_id")
        static let extendedMetadata = Column("extended_metadata")
    }
}
