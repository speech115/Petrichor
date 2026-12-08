import SwiftUI
import UniformTypeIdentifiers

/// The main window's queue column, as in the Music app: "Queued" with Clear
/// in red, the playlist it plays from under it, then the songs still to come
/// (or played songs when History is toggled on in the inspector toolbar).
struct PlayQueueView: View {
    @EnvironmentObject var playlistManager: PlaylistManager
    @Binding var showingHistory: Bool
    @State private var showingClearConfirmation = false

    init(showingHistory: Binding<Bool> = .constant(false)) {
        self._showingHistory = showingHistory
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            PlayQueueContent(upcomingOnly: !showingHistory, historyOnly: showingHistory)
        }
        .clearQueueConfirmation(isPresented: $showingClearConfirmation) {
            playlistManager.clearQueue()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Group {
                    if showingHistory {
                        Text("History")
                    } else {
                        Text("Queued")
                    }
                }
                .font(.system(size: 17, weight: .bold))

                Spacer()

                if !showingHistory, !playlistManager.currentQueue.isEmpty {
                    Button("Clear") {
                        showingClearConfirmation = true
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(.red)
                    .help("Clear Queue")
                }
            }

            if !showingHistory, let sourceName {
                Text("Source: \(sourceName)")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    /// The playlist the queue was started from; library queues have no name.
    private var sourceName: String? {
        guard playlistManager.currentQueueSource == .playlist else { return nil }
        // The name the sidebar shows (Favorites is stored under its key).
        if let playlist = playlistManager.currentPlaylist {
            return PlaylistDisplay.name(for: playlist)
        }
        return playlistManager.queueSourceName
    }
}

extension View {
    /// Shared confirmation alert for clearing the play queue, used by both the
    /// main-window queue header and the mini player's queue panel.
    func clearQueueConfirmation(isPresented: Binding<Bool>, onClear: @escaping () -> Void) -> some View {
        alert("Clear Queue", isPresented: isPresented) {
            Button("Cancel", role: .cancel) { }
            Button("Clear", role: .destructive, action: onClear)
        } message: {
            Text("Are you sure you want to clear the entire queue? This will stop playback.")
        }
    }
}

// MARK: - Queue Content (header-less, reusable)

/// The scrollable queue list / empty state without any header chrome, so it can
/// be hosted inside a custom shell (e.g. the mini player) as well as the main
/// PlayQueueView.
struct PlayQueueContent: View {
    /// Highlight color for the current track / hover state. Defaults to the app
    /// accent; the mini player passes the artwork's dominant color.
    var accentColor: Color = .accentColor
    /// Text colors for non-playing rows. Defaults to the system primary/secondary;
    /// immersive mode passes an artwork-adaptive color for legibility.
    var primaryTextColor: Color = .primary
    var secondaryTextColor: Color = .secondary
    var scale: CGFloat = 1
    /// Only the songs after the current one, as the Music app's queue column;
    /// the mini player and immersive mode also show what has played.
    var upcomingOnly = false
    /// Only the songs already played, most recent first, as the Music app's History view.
    var historyOnly = false

    @EnvironmentObject var playbackManager: PlaybackManager
    @EnvironmentObject var playlistManager: PlaylistManager
    @State private var draggedIndex: Int?

    /// Each row carries its own track, so a row SwiftUI still lays out after the
    /// queue shrank (Clear Queue) never indexes the live queue out of range.
    private var visibleSlots: [QueueSlot] {
        let queue = playlistManager.currentQueue
        return visiblePositions.map { QueueSlot(position: $0, track: queue[$0]) }
    }

    private var visiblePositions: [Int] {
        let queue = playlistManager.currentQueue
        if historyOnly {
            let end = min(max(playlistManager.currentQueueIndex, 0), queue.count)
            return Array((0..<end).reversed())
        }
        guard upcomingOnly else { return Array(queue.indices) }
        let start = min(max(playlistManager.currentQueueIndex + 1, 0), queue.count)
        return Array(start..<queue.count)
    }

    var body: some View {
        Group {
            if visiblePositions.isEmpty {
                emptyQueueView
            } else {
                queueListView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Empty Queue View

    private var emptyQueueView: some View {
        VStack(spacing: 16 * scale) {
            Image(systemName: Icons.musicNoteList)
                .font(.system(size: 48 * scale))
                .foregroundColor(.gray)

            Text("Queue is Empty")
                .font(.system(size: 15 * scale, weight: .semibold))

            Text("Play a song to start building your queue")
                .font(.system(size: 12 * scale))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Queue List View (LazyVStack-based)

    // A ScrollView + LazyVStack scrolls noticeably smoother than a List here:
    // List's NSTableView diffing stutters as per-row hover / now-playing state
    // updates, especially when layered over a translucent background.
    private var queueListView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    let slots = visibleSlots
                    ForEach(Array(slots.enumerated()), id: \.element.position) { offset, slot in
                        queueRow(
                            for: slot.track,
                            at: slot.position,
                            isLastItem: offset == slots.count - 1
                        )
                        .id(slot.track.id)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6 * scale)
            }
            .softTopScrollEdgeEffect()
            .onAppear { scrollToCurrentTrack(using: proxy) }
        }
    }

    /// Brings the currently playing track to the top when the queue opens.
    private func scrollToCurrentTrack(using proxy: ScrollViewProxy) {
        let index = playlistManager.currentQueueIndex
        guard index >= 0, index < playlistManager.currentQueue.count else { return }
        let id = playlistManager.currentQueue[index].id
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: AnimationDuration.standardDuration)) {
                proxy.scrollTo(id, anchor: .top)
            }
        }
    }

    private func queueRow(for track: Track, at position: Int, isLastItem: Bool) -> some View {
        let isCurrentTrack = position == playlistManager.currentQueueIndex

        return PlayQueueRow(
            track: track,
            position: position,
            isCurrentTrack: isCurrentTrack,
            isPlaying: isCurrentTrack && playbackManager.isPlaying,
            playlistManager: playlistManager,
            isLastItem: isLastItem,
            accentColor: accentColor,
            primaryTextColor: primaryTextColor,
            secondaryTextColor: secondaryTextColor,
            scale: scale
        )
        .onDrag {
            draggedIndex = position
            return NSItemProvider(object: track.id as NSString)
        }
        .onDrop(of: [UTType.text], delegate: QueueDropDelegate(
            destinationIndex: position,
            draggedIndex: $draggedIndex,
            playlistManager: playlistManager
        ))
    }
}

// MARK: - Preview

#Preview {
    PlayQueueView()
        .environmentObject({
            let playbackManager = PlaybackManager(
                libraryManager: LibraryManager(),
                playlistManager: PlaylistManager()
            )
            return playbackManager
        }())
        .environmentObject({
            let playlistManager = PlaylistManager()
            let sampleTracks = (0..<5).map { i in
                var track = Track(url: URL(fileURLWithPath: "/path/to/sample\(i).mp3"))
                track.title = "Sample Song \(i)"
                track.artist = "Sample Artist"
                track.album = "Sample Album"
                track.duration = 180.0 + Double(i * 30)
                return track
            }
            playlistManager.replaceCurrentQueue(sampleTracks)
            return playlistManager
        }())
        .frame(width: 350, height: 600)
}

#Preview("Empty Queue") {
    PlayQueueView()
        .environmentObject({
            let playbackManager = PlaybackManager(
                libraryManager: LibraryManager(),
                playlistManager: PlaylistManager()
            )
            return playbackManager
        }())
        .environmentObject(PlaylistManager())
        .frame(width: 350, height: 600)
}

/// One row of the queue: where it sits and what it holds.
private struct QueueSlot {
    let position: Int
    let track: Track
}
