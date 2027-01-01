import Foundation
import Testing
@testable import Petrichor

@MainActor
@Suite(.serialized)
struct PlaylistSortPreferenceTests {
    private static let keys = ["playlistSortFields", "playlistSortAscending"]

    /// Runs `body` against empty sort keys and puts the host's values back.
    private func withCleanDefaults(_ body: () throws -> Void) rethrows {
        let saved = Self.keys.map { UserDefaults.standard.data(forKey: $0) }
        defer {
            for (key, value) in zip(Self.keys, saved) {
                UserDefaults.standard.set(value, forKey: key)
            }
        }
        Self.keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        try body()
    }

    @Test func preferencesPersistAsJSONKeyedByPlaylistID() throws {
        try withCleanDefaults {
            let id = UUID()
            #expect(PlaylistSortPreferences.preference(for: id) == nil)

            PlaylistSortPreferences.set(.init(field: .title, ascending: false), for: id)
            PlaylistSortPreferences.set(.init(field: .custom, ascending: true), for: UUID())

            #expect(PlaylistSortPreferences.preference(for: id) == .init(field: .title, ascending: false))
            let fields = try JSONDecoder().decode(
                [String: String].self,
                from: try #require(UserDefaults.standard.data(forKey: "playlistSortFields"))
            )
            let ascending = try JSONDecoder().decode(
                [String: Bool].self,
                from: try #require(UserDefaults.standard.data(forKey: "playlistSortAscending"))
            )
            #expect(fields[id.uuidString] == "title")
            #expect(ascending[id.uuidString] == false)
            #expect(fields.count == 2)
        }
    }
}
