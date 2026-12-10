//
//  DMArtistInfoQueries.swift
//  Petrichor
//
//  Artist image/bio persistence and fetch scheduling queries for DatabaseManager.
//

import Foundation
import GRDB

struct ArtistFetchInfo {
    let id: Int64
    let name: String
    let imageSource: String?
    let bioSource: String?
    let hasBio: Bool

    var hasImage: Bool { imageSource != nil }
    /// Apple Music is the source of record: anything else (MusicBrainz,
    /// TMDB, Last.fm) is a fallback that an Apple Music photo or bio
    /// replaces. A photo the user deleted stays deleted.
    var wantsImage: Bool { imageSource != ArtistInfoSource.appleMusic && imageSource != "deleted" }
    var wantsBio: Bool { bioSource != ArtistInfoSource.appleMusic }
}

extension DatabaseManager {
    func updateArtistInfo(
        artistId: Int64,
        imageData: Data? = nil,
        imageUrl: String? = nil,
        imageSource: String? = nil,
        bio: String? = nil,
        bioSource: String? = nil
    ) {
        do {
            let artistName: String? = try dbQueue.write { db in
                let assignments = artistUpdateAssignments(
                    artistId: artistId,
                    imageData: imageData,
                    imageUrl: imageUrl,
                    imageSource: imageSource,
                    bio: bio,
                    bioSource: bioSource
                )
                guard !assignments.isEmpty else { return nil }
                try Artist
                    .filter(Artist.Columns.id == artistId)
                    .updateAll(db, assignments + [Artist.Columns.updatedAt.set(to: Date())])
                guard imageData != nil else { return nil }
                return try String.fetchOne(db, sql: "SELECT name FROM artists WHERE id = ?", arguments: [artistId])
            }
            if imageData != nil {
                NotificationCenter.default.post(
                    name: .artistArtworkDidChange,
                    object: nil,
                    userInfo: artistName.map { ["artistName": $0] }
                )
            }
        } catch {
            Logger.error("Failed to update artist info for ID \(artistId): \(error)")
        }
    }

    private func artistUpdateAssignments(
        artistId: Int64,
        imageData: Data?,
        imageUrl: String?,
        imageSource: String?,
        bio: String?,
        bioSource: String?
    ) -> [ColumnAssignment] {
        var assignments: [ColumnAssignment] = []
        if let imageData {
            assignments.append(Artist.Columns.artworkData.set(to: imageData))
            // The thumbnail seam: every artwork write generates the
            // display thumbnail alongside the full-size BLOB.
            assignments.append(
                Artist.Columns.artworkThumbnail.set(to: ImageUtils.makeThumbnail(
                    from: imageData,
                    source: "artist: id=\(artistId)"
                ))
            )
        }
        if let imageUrl { assignments.append(Artist.Columns.imageUrl.set(to: imageUrl)) }
        if let imageSource {
            assignments.append(Artist.Columns.imageSource.set(to: imageSource))
            assignments.append(Artist.Columns.imageUpdatedAt.set(to: Date()))
        }
        if let bio { assignments.append(Artist.Columns.bio.set(to: bio)) }
        if let bioSource {
            assignments.append(Artist.Columns.bioSource.set(to: bioSource))
            assignments.append(Artist.Columns.bioUpdatedAt.set(to: Date()))
        }
        return assignments
    }

    func deleteArtistImage(artistId: Int64) {
        do {
            let artistName: String? = try dbQueue.write { db in
                try Artist
                    .filter(Artist.Columns.id == artistId)
                    .updateAll(
                        db,
                        Artist.Columns.artworkData.set(to: nil),
                        Artist.Columns.artworkThumbnail.set(to: nil),
                        Artist.Columns.imageUrl.set(to: nil),
                        Artist.Columns.imageSource.set(to: "deleted"),
                        Artist.Columns.imageUpdatedAt.set(to: Date()),
                        Artist.Columns.updatedAt.set(to: Date())
                    )
                return try String.fetchOne(db, sql: "SELECT name FROM artists WHERE id = ?", arguments: [artistId])
            }
            NotificationCenter.default.post(
                name: .artistArtworkDidChange,
                object: nil,
                userInfo: artistName.map { ["artistName": $0] }
            )
        } catch {
            Logger.error("Failed to delete artist image for ID \(artistId): \(error)")
        }
    }

    func markArtistImageFetchFailed(artistId: Int64) {
        do {
            _ = try dbQueue.write { db in
                try Artist
                    .filter(Artist.Columns.id == artistId)
                    .updateAll(
                        db,
                        Artist.Columns.imageUpdatedAt.set(to: Date()),
                        Artist.Columns.updatedAt.set(to: Date())
                    )
            }
        } catch {
            Logger.error("Failed to mark artist image fetch failed for ID \(artistId): \(error)")
        }
    }

    func markArtistBioFetchFailed(artistId: Int64) {
        do {
            _ = try dbQueue.write { db in
                try Artist
                    .filter(Artist.Columns.id == artistId)
                    .updateAll(
                        db,
                        Artist.Columns.bioUpdatedAt.set(to: Date()),
                        Artist.Columns.updatedAt.set(to: Date())
                    )
            }
        } catch {
            Logger.error("Failed to mark artist bio fetch failed for ID \(artistId): \(error)")
        }
    }

    /// Artists to ask about: those without an Apple Music photo or bio whose
    /// last attempt is older than a month. Rows stamped before Apple Music
    /// became a source are due at once, found by the old sources or not, so
    /// the first run upgrades the whole library; each attempt restamps the
    /// row, so that happens once and later runs only see new artists and
    /// monthly retries.
    func getArtistsNeedingImageOrBio() -> [ArtistFetchInfo] {
        do {
            return try dbQueue.read { db in
                let rows = try Artist
                    .select(
                        Artist.Columns.id,
                        Artist.Columns.name,
                        Artist.Columns.imageSource,
                        Artist.Columns.bioSource,
                        Artist.Columns.bio
                    )
                    // INNER JOIN to require >=1 track; .distinct() collapses the
                    // per-(artist, track) rows it emits (artist with N tracks -> N rows).
                    .joining(required: Artist.tracks)
                    .distinct()
                    .filter(artistNeedsFetchPredicate())
                    .order(Artist.Columns.totalTracks.desc)
                    .asRequest(of: Row.self)
                    .fetchAll(db)

                return rows.compactMap(parseArtistFetchInfo)
            }
        } catch {
            Logger.error("Failed to get artists needing image or bio: \(error)")
            return []
        }
    }

    private func artistNeedsFetchPredicate() -> SQLExpression {
        let retryBefore = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        let appleMusic = ArtistInfoSource.appleMusic
        let appleMusicSince = ArtistInfoSource.appleMusicSince
        let deezerSince = ArtistInfoSource.deezerSince

        func isDue(_ updatedAt: Column) -> SQLExpression {
            updatedAt == nil
                || updatedAt < retryBefore.databaseValue
                || updatedAt < appleMusicSince.databaseValue
        }

        let missingImageDue = Artist.Columns.imageSource == nil
            && (isDue(Artist.Columns.imageUpdatedAt)
                || Artist.Columns.imageUpdatedAt < deezerSince.databaseValue)
        let fallbackUpgradeDue = ![appleMusic, "deleted"].contains(Artist.Columns.imageSource)
            && isDue(Artist.Columns.imageUpdatedAt)
        let needsImage = missingImageDue || fallbackUpgradeDue
        let needsBio = (Artist.Columns.bioSource == nil || Artist.Columns.bioSource != appleMusic)
            && isDue(Artist.Columns.bioUpdatedAt)
        return needsImage || needsBio
    }

    private func parseArtistFetchInfo(_ row: Row) -> ArtistFetchInfo? {
        guard let id: Int64 = row["id"],
              let name: String = row["name"] else { return nil }
        let bio: String? = row["bio"]
        return ArtistFetchInfo(
            id: id,
            name: name,
            imageSource: row["image_source"],
            bioSource: row["bio_source"],
            hasBio: bio != nil
        )
    }

    /// Titles of the albums the artist has tracks on, to tell same-named
    /// catalog artists apart.
    func getAlbumTitles(artistId: Int64) -> [String] {
        do {
            return try dbQueue.read { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT DISTINCT albums.title FROM albums
                        JOIN tracks ON tracks.album_id = albums.id
                        JOIN track_artists ON track_artists.track_id = tracks.id
                        WHERE track_artists.artist_id = ?
                        """,
                    arguments: [artistId]
                )
            }
        } catch {
            Logger.error("Failed to get album titles for artist \(artistId): \(error)")
            return []
        }
    }
}
