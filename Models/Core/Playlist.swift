import CoreGraphics
import Foundation
import GRDB
import ImageIO
import os

enum PlaylistType: String, Codable {
    case regular
    case smart
}

// Smart playlist criteria
struct SmartPlaylistCriteria: Codable, Equatable {
    enum MatchType: String, Codable {
        case all
        case any
    }
    
    enum Condition: String, Codable {
        case contains
        case equals
        case startsWith
        case endsWith
        case regex
        case notEquals
        case notContains
        case notStartsWith
        case notEndsWith
        case greaterThan
        case greaterThanOrEqual
        case lessThan
        case lessThanOrEqual

        var affirmativeTwin: Condition? {
            switch self {
            case .notEquals: return .equals
            case .notContains: return .contains
            case .notStartsWith: return .startsWith
            case .notEndsWith: return .endsWith
            default: return nil
            }
        }
    }
    
    struct Rule: Codable, Equatable {
        let field: String  // "artist", "album", "genre", "year", "playCount", etc.
        let condition: Condition
        let value: String
    }
    
    let matchType: MatchType
    let rules: [Rule]
    let limit: Int?  // Track count limit (e.g., 25 for "Top 25")
    let sortBy: String?  // "dateAdded", "lastPlayed", "playCount", etc.
    let sortAscending: Bool
    // When true, the playlist re-evaluates its rules on library changes.
    // When false, the rules run once at creation and the result is frozen as a snapshot.
    let autoUpdate: Bool

    // Default initializer
    init(
        matchType: MatchType = .all,
        rules: [Rule] = [],
        limit: Int? = nil,
        sortBy: String? = nil,
        sortAscending: Bool = true,
        autoUpdate: Bool = true
    ) {
        self.matchType = matchType
        self.rules = rules
        self.limit = limit
        self.sortBy = sortBy
        self.sortAscending = sortAscending
        self.autoUpdate = autoUpdate
    }

    private enum CodingKeys: String, CodingKey {
        case matchType, rules, limit, sortBy, sortAscending, autoUpdate
    }

    // Custom decoder keeps backward compatibility: criteria persisted before
    // `autoUpdate` existed (the built-in defaults and any user playlists) lack
    // the key, so default it to `true` rather than failing to decode.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        matchType = try container.decode(MatchType.self, forKey: .matchType)
        rules = try container.decode([Rule].self, forKey: .rules)
        limit = try container.decodeIfPresent(Int.self, forKey: .limit)
        sortBy = try container.decodeIfPresent(String.self, forKey: .sortBy)
        sortAscending = try container.decodeIfPresent(Bool.self, forKey: .sortAscending) ?? true
        autoUpdate = try container.decodeIfPresent(Bool.self, forKey: .autoUpdate) ?? true
    }
}

// Cache manager for playlist artwork
//
// `Playlist` is a plain struct passed around freely (view code, playlist
// managers, background import/merge paths), so this cache can't assume a
// single isolation domain the way a UI-only cache can - it needs to be
// genuinely safe under concurrent access, not just MainActor-only. A checked lock
// (not `@unchecked Sendable`) is the checked way to do that for a plain
// `Dictionary`, which - unlike `NSCache` - has no thread safety of its own.
final class PlaylistArtworkCache: Sendable {
    static let shared = PlaylistArtworkCache()
    // Keyed on the cover-feeding tracks' stable database IDs (order-independent), so the
    // cache survives reloads (which mint new per-instance `Track.id`s) and reorders.
    private let cache = OSAllocatedUnfairLock<[UUID: (artwork: Data, trackIDs: [Int64])]>(initialState: [:])

    func getCachedArtwork(for playlistID: UUID, currentTrackIDs: [Int64]) -> Data? {
        cache.withLock { cache in
            guard let cached = cache[playlistID] else { return nil }
            return cached.trackIDs == currentTrackIDs ? cached.artwork : nil
        }
    }

    func setCachedArtwork(_ artwork: Data, for playlistID: UUID, trackIDs: [Int64]) {
        cache.withLock { $0[playlistID] = (artwork, trackIDs) }
    }

    func clearCache(for playlistID: UUID) {
        cache.withLock { _ = $0.removeValue(forKey: playlistID) }
    }
}

struct Playlist: Identifiable, FetchableRecord, PersistableRecord {
    let id: UUID
    var name: String
    var tracks: [Track]
    var dateCreated: Date
    var dateModified: Date
    var coverArtworkData: Data?
    let type: PlaylistType
    var trackCount: Int = 0
    var sortOrder: Int = 0
    var isUserEditable: Bool  // Can user delete/rename this playlist?
    var isContentEditable: Bool  // Can user add/remove tracks?
    var smartCriteria: SmartPlaylistCriteria?  // Criteria for smart playlists
    
    // MARK: - Regular Initializers
    
    // Regular playlist initializer
    init(name: String, tracks: [Track] = [], coverArtworkData: Data? = nil) {
        self.id = UUID()
        self.name = name
        self.tracks = tracks
        self.dateCreated = Date()
        self.dateModified = Date()
        self.coverArtworkData = coverArtworkData
        self.type = .regular
        self.isUserEditable = true
        self.isContentEditable = true
        self.smartCriteria = nil
    }
    
    // Smart playlist initializer
    init(name: String, criteria: SmartPlaylistCriteria, isUserEditable: Bool = false) {
        self.id = UUID()
        self.name = name
        self.tracks = []
        self.dateCreated = Date()
        self.dateModified = Date()
        self.coverArtworkData = nil
        self.type = .smart
        self.isUserEditable = isUserEditable
        self.isContentEditable = false  // Smart playlists auto-manage their content
        self.smartCriteria = criteria
    }
    
    // MARK: - GRDB Support
    
    // DB Configuration
    static let databaseTableName = "playlists"
    
    enum Columns {
        static let id = Column("id")
        static let name = Column("name")
        static let type = Column("type")
        static let isUserEditable = Column("is_user_editable")
        static let isContentEditable = Column("is_content_editable")
        static let dateCreated = Column("date_created")
        static let dateModified = Column("date_modified")
        static let coverArtworkData = Column("cover_artwork_data")
        static let smartCriteria = Column("smart_criteria")
        static let sortOrder = Column("sort_order")
    }
    
    // FetchableRecord initializer - used by GRDB when loading from database
    init(row: Row) throws {
        id = UUID(uuidString: row[Columns.id]) ?? UUID()
        name = row[Columns.name]
        type = PlaylistType(rawValue: row[Columns.type]) ?? .regular
        isUserEditable = row[Columns.isUserEditable]
        isContentEditable = row[Columns.isContentEditable]
        dateCreated = row[Columns.dateCreated]
        dateModified = row[Columns.dateModified]
        coverArtworkData = row[Columns.coverArtworkData]
        sortOrder = row[Columns.sortOrder]
        
        // Parse smart criteria
        if let criteriaJSON: String = row[Columns.smartCriteria],
           let data = criteriaJSON.data(using: .utf8) {
            smartCriteria = try? JSONDecoder().decode(SmartPlaylistCriteria.self, from: data)
        } else {
            smartCriteria = nil
        }
        
        // Tracks will be loaded separately with associations
        tracks = []
    }
    
    // PersistableRecord
    func encode(to container: inout PersistenceContainer) throws {
        container[Columns.id] = id.uuidString
        container[Columns.name] = name
        container[Columns.type] = type.rawValue
        container[Columns.isUserEditable] = isUserEditable
        container[Columns.isContentEditable] = isContentEditable
        container[Columns.dateCreated] = dateCreated
        container[Columns.dateModified] = dateModified
        container[Columns.coverArtworkData] = coverArtworkData
        container[Columns.sortOrder] = sortOrder
        
        // Encode smart criteria as JSON
        if let criteria = smartCriteria {
            let encoder = JSONEncoder()
            if let data = try? encoder.encode(criteria) {
                container[Columns.smartCriteria] = String(data: data, encoding: .utf8)
            }
        }
    }
    
    // MARK: - Business Logic Methods
    
    // Add a track to the playlist (only for regular playlists)
    mutating func addTrack(_ track: Track) {
        guard type == .regular && isContentEditable else { return }

        if !tracks.contains(where: { $0.id == track.id }) {
            tracks.append(track)
            dateModified = Date()
            PlaylistArtworkCache.shared.clearCache(for: id)
        }
    }
}
