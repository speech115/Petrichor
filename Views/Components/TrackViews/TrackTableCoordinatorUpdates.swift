#if os(macOS)
import AppKit

extension TrackTable.Coordinator {
    func applyIncrementalUpdates(oldParent: TrackTable) {
        if oldParent.favoritesRevision != parent.favoritesRevision {
            if favoriteColumnIndex >= 0 {
                reloadVisibleRows(columns: IndexSet(integer: favoriteColumnIndex))
            } else {
                reloadVisibleRows()
            }
        }

        let playbackChanged = !Self.sameTrack(oldParent.currentTrack, parent.currentTrack)
            || oldParent.isPlaying != parent.isPlaying
        if playbackChanged {
            reloadPlaybackRows(oldTrack: oldParent.currentTrack, newTrack: parent.currentTrack)
        }
    }

    func reloadPlaybackRows(oldTrack: Track?, newTrack: Track?) {
        guard let table else { return }
        let visible = table.rows(in: table.preparedContentRect.union(table.visibleRect))
        guard visible.length > 0 else { return }
        let lower = max(0, visible.location)
        let upper = min(tracks.count, NSMaxRange(visible))
        var affected = IndexSet()
        for row in lower..<upper {
            let candidate = tracks[row]
            if Self.sameTrack(candidate, oldTrack) || Self.sameTrack(candidate, newTrack) {
                affected.insert(row)
            }
        }
        guard !affected.isEmpty else { return }
        table.reloadData(
            forRowIndexes: affected,
            columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns)
        )
    }

    func refreshColumnMetadata(in table: NSTableView) {
        titleColumnIndex = table.column(withIdentifier: NSUserInterfaceItemIdentifier("title"))
        moreColumnIndex = table.column(withIdentifier: NSUserInterfaceItemIdentifier("more"))
        favoriteColumnIndex = table.column(withIdentifier: NSUserInterfaceItemIdentifier("favorite"))
        let albumIndex = table.column(withIdentifier: NSUserInterfaceItemIdentifier("album"))
        let artistIndex = table.column(withIdentifier: NSUserInterfaceItemIdentifier("artist"))
        showsAlbumColumn = albumIndex >= 0 && !table.tableColumns[albumIndex].isHidden
        showsArtistColumn = artistIndex >= 0 && !table.tableColumns[artistIndex].isHidden
        table.enumerateAvailableRowViews { rowView, _ in
            guard let trackRow = rowView as? TrackRowView else { return }
            trackRow.titleColumn = titleColumnIndex
            trackRow.moreColumn = moreColumnIndex
            trackRow.needsDisplay = true
        }
    }

    private static func sameTrack(_ lhs: Track?, _ rhs: Track?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (left?, right?):
            if let leftID = left.trackId, let rightID = right.trackId {
                return leftID == rightID
            }
            return left.url.path == right.url.path
        default:
            return false
        }
    }
}
#endif
