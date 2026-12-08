//
// NowPlayingQueueRow (iOS)
//
// Row view and queue slicing helpers for NowPlayingQueuePanel.
//

import SwiftUI

struct NowPlayingQueueOccurrence: Identifiable, Equatable {
    let id: String
    let track: Track
    let position: Int
}

extension NowPlayingQueuePanel {
    static func sliceQueue(
        _ queue: [Track],
        currentIndex: Int
    ) -> (history: [NowPlayingQueueOccurrence], upcoming: [NowPlayingQueueOccurrence]) {
        var occurrencesByTrackID: [String: Int] = [:]
        occurrencesByTrackID.reserveCapacity(queue.count)
        var history: [NowPlayingQueueOccurrence] = []
        var upcoming: [NowPlayingQueueOccurrence] = []

        for (position, track) in queue.enumerated() {
            let occurrence = occurrencesByTrackID[track.id, default: 0]
            occurrencesByTrackID[track.id] = occurrence + 1
            if position == currentIndex { continue }
            let item = NowPlayingQueueOccurrence(
                id: "\(track.id)#\(occurrence)",
                track: track,
                position: position
            )
            if position < currentIndex {
                history.append(item)
            } else {
                upcoming.append(item)
            }
        }
        return (history, upcoming)
    }

    func queueRow(for track: Track, at position: Int, isReorderable: Bool = true) -> some View {
        let isCurrentTrack = position == playlistQueue.currentQueueIndex
        return queueRowButton(for: track, at: position, isReorderable: isReorderable)
            .buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 0, leading: Self.margin, bottom: 0, trailing: Self.margin))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if !isCurrentTrack {
                    Button(role: .destructive) {
                        playlistManager.removeFromQueue(at: position)
                    } label: {
                        Label(String(localized: "Remove"), systemImage: Icons.trash)
                    }
                }
            }
            .accessibilityActions {
                queueAccessibilityActions(at: position, isCurrentTrack: isCurrentTrack)
            }
            .accessibilityLabel(Text("\(track.title), \(track.displayArtist)"))
            .accessibilityValue(isCurrentTrack ? Text(String(localized: "Now Playing")) : Text(""))
    }

    private func queueRowButton(for track: Track, at position: Int, isReorderable: Bool) -> some View {
        Button {
            playlistManager.playFromQueue(at: position)
        } label: {
            HStack(spacing: 12) {
                artwork(for: track)

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.body)
                        .lineLimit(1)
                    Text(track.displayArtist)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                // Apple Music's reorder mark. The drag itself is the List's
                // long-press reorder, so the glyph only says it is there.
                if isReorderable {
                    Image(systemName: "line.3.horizontal")
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: 56)
            .contentShape(Rectangle())
        }
    }

    @ViewBuilder
    private func queueAccessibilityActions(at position: Int, isCurrentTrack: Bool) -> some View {
        if position > 0 {
            Button(String(localized: "Move Up")) {
                playlistManager.moveInQueue(from: position, to: position - 1)
            }
        }
        if position + 1 < playlistQueue.currentQueue.count {
            Button(String(localized: "Move Down")) {
                playlistManager.moveInQueue(from: position, to: position + 1)
            }
        }
        if !isCurrentTrack {
            Button(String(localized: "Remove")) {
                playlistManager.removeFromQueue(at: position)
            }
        }
    }

    private func artwork(for track: Track) -> some View {
        ArtworkTile(
            data: track.displayArtwork,
            cacheKey: ArtworkDataLoader.cacheKey(albumId: track.albumId, trackId: track.trackId),
            maxPixelSize: 144,
            loader: artworkLoader(for: track)
        )
        .frame(width: 48, height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func artworkLoader(for track: Track) -> ArtworkDataLoader? {
        guard let trackId = track.trackId,
              let database = playlistManager.libraryManager?.databaseManager else { return nil }
        return ArtworkDataLoader.trackListArtwork(
            database: database,
            albumId: track.albumId,
            trackId: trackId,
            hasDisplayArtwork: track.displayArtwork != nil
        )
    }
}
