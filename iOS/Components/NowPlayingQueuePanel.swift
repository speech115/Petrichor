//
// NowPlayingQueuePanel (iOS)
//
// The playback queue as a panel over the Now Playing artwork, in Apple
// Music's layout: wide Shuffle and Repeat toggles, then "Playing Next" (with
// the playlist it comes from) opened at the top; the tracks already played sit
// above it as History, dimmed, one scroll up. The current track is the panel
// header, not a row. A tap jumps playback to that entry, rows reorder by a
// long-press drag and a swipe removes them from the queue.
// Reuses PlaylistManager's queue methods — the view presents what the manager
// already does.
//
// Secondary text uses `.foregroundStyle(.secondary)`, not
// `Color.secondary`. The player sets its dark scheme through the SwiftUI
// environment, which does not reach the trait collection a `List` resolves
// semantic colors against: the artist, duration and position numbers came out
// in the light appearance's near-black and vanished into the panel.
//

import SwiftUI

struct NowPlayingQueuePanel: View {
    let palette: PlayerPalette
    let playbackManager: PlaybackManager
    let playlistManager: PlaylistManager
    @ObservedObject private var playbackPresentation: PlaybackPresentationObservation
    @ObservedObject var playlistQueue: PlaylistQueueObservation
    @ObservedObject private var playlistTransport: PlaylistTransportObservation
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    @State private var history: [NowPlayingQueueOccurrence]
    @State private var upcoming: [NowPlayingQueueOccurrence]

    init(
        palette: PlayerPalette,
        playbackManager: PlaybackManager,
        playlistManager: PlaylistManager
    ) {
        self.palette = palette
        self.playbackManager = playbackManager
        self.playlistManager = playlistManager
        playbackPresentation = playbackManager.presentationObservation
        let queueObs = playlistManager.queueObservation
        playlistQueue = queueObs
        playlistTransport = playlistManager.transportObservation
        let slices = Self.sliceQueue(queueObs.currentQueue, currentIndex: queueObs.currentQueueIndex)
        _history = State(initialValue: slices.history)
        _upcoming = State(initialValue: slices.upcoming)
    }

    var body: some View {
        if playlistQueue.currentQueue.isEmpty {
            emptyQueueView
        } else {
            queueList
        }
    }

    // MARK: - Empty Queue

    private var emptyQueueView: some View {
        ContentUnavailableView(
            String(localized: "Queue is Empty"),
            systemImage: Icons.musicNoteList,
            description: Text(String(localized: "Play a song to start building your queue"))
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Queue List

    private static let upNextAnchor = "queue.upNext"
    /// The player's own margin, so rows line up with the header and scrubber.
    static let margin: CGFloat = 28

    private var queueList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                modeButton(
                    icon: Icons.shuffleFill,
                    isActive: playlistTransport.isShuffleEnabled,
                    label: String(localized: "Shuffle")
                ) {
                    playlistManager.toggleShuffle()
                }
                modeButton(
                    icon: Icons.repeatIcon(for: playlistTransport.repeatMode),
                    isActive: playlistTransport.repeatMode != .off,
                    label: String(localized: "Repeat")
                ) {
                    playlistManager.toggleRepeatMode()
                }
            }
            .padding(.horizontal, Self.margin)
            .padding(.top, 6)

            ScrollViewReader { proxy in
                List {
                    let current = playlistQueue.currentQueueIndex

                    if !history.isEmpty {
                        Section {
                            ForEach(history) { occurrence in
                                queueRow(for: occurrence.track, at: occurrence.position, isReorderable: false)
                                    .opacity(0.55)
                            }
                        } header: {
                            sectionHeader(String(localized: "History"), subtitle: nil)
                        }
                    }

                    Section {
                        ForEach(upcoming) { occurrence in
                            queueRow(for: occurrence.track, at: occurrence.position)
                        }
                        .onMove { offsets, destination in
                            // This list has no multi-selection: native dragging moves one row.
                            guard let source = offsets.first, offsets.count == 1 else { return }
                            // Offsets count from the first upcoming row.
                            let first = current + 1
                            playlistManager.moveInQueue(
                                from: first + source,
                                to: first + (destination > source ? destination - 1 : destination)
                            )
                        }
                    } header: {
                        sectionHeader(String(localized: "Playing Next"), subtitle: sourceName.map { String(localized: "From \($0)") })
                            .id(Self.upNextAnchor)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .listRowSpacing(0)
                .listSectionSpacing(0)
                .environment(\.defaultMinListRowHeight, 0)
                .panelEdgeFade()
                .onAppear {
                    refreshQueueSlices()
                    proxy.scrollTo(Self.upNextAnchor, anchor: .top)
                }
                .onChange(of: playlistQueue.currentQueue) { _, _ in
                    refreshQueueSlices()
                }
                .onChange(of: playlistQueue.currentQueueIndex) { _, _ in
                    refreshQueueSlices()
                }
            }
        }
    }

    /// The playlist the queue was started from; library queues have no name.
    private var sourceName: String? {
        guard playlistManager.currentQueueSource == .playlist else { return nil }
        return playlistManager.queueSourceName
    }

    private func sectionHeader(_ title: String, subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.headline)
                .foregroundStyle(palette.foreground)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .textCase(nil)
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(EdgeInsets(top: 14, leading: Self.margin, bottom: 8, trailing: Self.margin))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ScaledMetric(relativeTo: .subheadline)
    private var modeIconSize: CGFloat = 15

    /// Shuffle and repeat read as toggles, Apple Music's way: the active
    /// state is a solid light capsule with a dark glyph, not just a recolor,
    /// so the state survives a glance.
    private func modeButton(
        icon: String,
        isActive: Bool,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: min(modeIconSize, 22), weight: .semibold))
                .foregroundColor(isActive ? Color.black.opacity(0.8) : palette.accessory)
                .contentTransition(.symbolEffect(.replace.offUp))
                .frame(maxWidth: .infinity, minHeight: 37)
                .background {
                    Capsule()
                        .fill(isActive ? palette.control : palette.chip)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isActive)
                }
                .frame(height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TransportButtonStyle())
        .disabled(playbackPresentation.currentTrack == nil)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        // Shuffle and repeat change only from here while the panel is up.
        .sensoryFeedback(.selection, trigger: "\(icon)|\(isActive)")
    }

    private func refreshQueueSlices() {
        let slices = Self.sliceQueue(playlistQueue.currentQueue, currentIndex: playlistQueue.currentQueueIndex)
        history = slices.history
        upcoming = slices.upcoming
    }
}
