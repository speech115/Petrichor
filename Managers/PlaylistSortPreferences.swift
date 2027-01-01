import Foundation

/// The sort order the user picked for each playlist.
enum PlaylistSortPreferences {
    struct Preference: Equatable {
        var field: TrackSortField
        var ascending: Bool
    }

    private static let fieldsKey = "playlistSortFields"
    private static let ascendingKey = "playlistSortAscending"

    /// Nil until the user sorts the playlist.
    static func preference(for playlistID: UUID) -> Preference? {
        let id = playlistID.uuidString
        let fields: [String: String] = load(fieldsKey)
        guard let field = fields[id].flatMap(TrackSortField.init(rawValue:)) else { return nil }
        let ascending: [String: Bool] = load(ascendingKey)
        return Preference(field: field, ascending: ascending[id] ?? true)
    }

    static func set(_ preference: Preference, for playlistID: UUID) {
        let id = playlistID.uuidString
        var fields: [String: String] = load(fieldsKey)
        var ascending: [String: Bool] = load(ascendingKey)
        fields[id] = preference.field.rawValue
        ascending[id] = preference.ascending
        UserDefaults.standard.set(try? JSONEncoder().encode(fields), forKey: fieldsKey)
        UserDefaults.standard.set(try? JSONEncoder().encode(ascending), forKey: ascendingKey)
    }

    private static func load<Value: Decodable>(_ key: String) -> [String: Value] {
        UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([String: Value].self, from: $0) } ?? [:]
    }
}
