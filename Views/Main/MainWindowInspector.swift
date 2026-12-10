import SwiftUI

enum RightSidebarContent: Equatable {
    case none
    case queue
    case trackDetail(Track)
    case lyrics
}

private enum MainWindowPanelState: String {
    case none
    case queue
    case lyrics

    init(content: RightSidebarContent) {
        self = switch content {
        case .queue: .queue
        case .lyrics: .lyrics
        case .none, .trackDetail: .none
        }
    }

    var content: RightSidebarContent {
        switch self {
        case .none: .none
        case .queue: .queue
        case .lyrics: .lyrics
        }
    }
}

private let mainWindowPanelStateKey = "mainWindowPanelState"

/// Queue, lyrics and track info open as the window's inspector, as the Music
/// app's queue: a full-height column on the right, and the content with its
/// toolbar items narrows to make room for it.
struct MainWindowInspector: ViewModifier {
    /// The panel open at the last quit; track info is not restored.
    static var restoredContent: RightSidebarContent {
        let raw = UserDefaults.standard.string(forKey: mainWindowPanelStateKey)
        return (MainWindowPanelState(rawValue: raw ?? "") ?? .none).content
    }

    @Binding var rightSidebarContent: RightSidebarContent

    let playbackManager: PlaybackManager
    let playlistManager: PlaylistManager
    @ObservedObject private var playbackPresentation: PlaybackPresentationObservation
    @ObservedObject private var playlistTransport: PlaylistTransportObservation

    init(
        rightSidebarContent: Binding<RightSidebarContent>,
        playbackManager: PlaybackManager,
        playlistManager: PlaylistManager
    ) {
        _rightSidebarContent = rightSidebarContent
        self.playbackManager = playbackManager
        self.playlistManager = playlistManager
        playbackPresentation = playbackManager.presentationObservation
        playlistTransport = playlistManager.transportObservation
    }

    @AppStorage(mainWindowPanelStateKey)
    private var mainWindowPanelState: MainWindowPanelState = .none
    @State private var showingQueueHistory = false

    func body(content: Content) -> some View {
        content
            .inspector(isPresented: isSidePanelPresented) {
                sidePanel
                    .inspectorColumnWidth(min: 258, ideal: 258, max: 420)
                    .toolbar {
                        inspectorToolbar
                    }
            }
            .onChange(of: playbackPresentation.currentTrack?.id) { oldId, _ in
                if case .trackDetail(let currentDetailTrack) = rightSidebarContent,
                   currentDetailTrack.id == oldId,
                   let newTrack = playbackPresentation.currentTrack {
                    rightSidebarContent = .trackDetail(newTrack)
                }
            }
            .onChange(of: rightSidebarContent) { _, newValue in
                mainWindowPanelState = MainWindowPanelState(content: newValue)
            }
            .onReceive(NotificationCenter.default.publisher(for: .showTrackInfo)) { notification in
                if let track = notification.userInfo?["track"] as? Track {
                    rightSidebarContent = .trackDetail(track)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleSidePanel)) { notification in
                guard let panel = notification.object as? RightSidebarContent else { return }
                rightSidebarContent = rightSidebarContent == panel ? .none : panel
            }
    }

    private var isSidePanelPresented: Binding<Bool> {
        Binding(
            get: { rightSidebarContent != .none },
            set: { if !$0 { rightSidebarContent = .none } }
        )
    }

    @ViewBuilder private var sidePanel: some View {
        switch rightSidebarContent {
        case .queue:
            PlayQueueView(showingHistory: $showingQueueHistory)
        case .trackDetail(let track):
            TrackDetailView(track: track) {
                rightSidebarContent = .none
            }
        case .lyrics:
            TrackLyricsView()
        case .none:
            EmptyView()
        }
    }

    /// Context-aware inspector toolbar: Queue shows History, Shuffle and Repeat;
    /// Track Info shows a native Close button; Lyrics stays uncluttered as in Music.
    @ToolbarContentBuilder private var inspectorToolbar: some ToolbarContent {
        switch rightSidebarContent {
        case .queue:
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showingQueueHistory.toggle()
                } label: {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }
                .tint(showingQueueHistory ? .accentColor : nil)
                .help(showingQueueHistory ? String(localized: "Playing Next") : String(localized: "History"))

                Button {
                    playlistManager.toggleShuffle()
                } label: {
                    Label("Shuffle", systemImage: Icons.shuffleFill)
                }
                .tint(playlistTransport.isShuffleEnabled ? .accentColor : nil)
                .help(playlistTransport.isShuffleEnabled ? String(localized: "Disable Shuffle") : String(localized: "Enable Shuffle"))

                Button {
                    playlistManager.toggleRepeatMode()
                } label: {
                    Label("Repeat", systemImage: Icons.repeatIcon(for: playlistTransport.repeatMode))
                }
                .tint(playlistTransport.repeatMode != .off ? .accentColor : nil)
                .help(playlistTransport.repeatMode.tooltip)
            }
        case .trackDetail:
            ToolbarItem(placement: .primaryAction) {
                Button {
                    rightSidebarContent = .none
                } label: {
                    Label("Close", systemImage: "xmark")
                }
                .help("Close")
            }
        case .lyrics, .none:
            ToolbarItem(placement: .primaryAction) {
                EmptyView()
            }
        }
    }
}
