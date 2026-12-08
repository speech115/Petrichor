import SwiftUI

// MARK: - Tabs

extension RegularPlaylistEditorSheet {
    enum Tab: TabbedItem {
        case playlist
        case add

        var title: String {
            switch self {
            case .playlist: return String(localized: "Playlist")
            case .add: return String(localized: "Add Songs")
            }
        }

        // Titles only; the shared component hides icons when `showIcon` is false.
        var icon: String { "" }
    }

    // Title-only, full-width tabs using the shared component.
    static let tabStyle = TabbedButtonStyle(
        showIcon: false,
        showTitle: true,
        iconSize: 12,
        textSize: 12,
        iconTextSpacing: 0,
        buttonWidth: nil,
        verticalPadding: 5,
        contentShapeRadius: 6,
        backgroundViewRadius: 6,
        expandButtons: true,
        horizontalContentPadding: 0
    )

    // Shared height so the search box and the bulk-action buttons line up.
    static let controlHeight: CGFloat = 28

    // MARK: - Placeholders

    /// A magnifying-glass message filling the list area.
    func placeholder(_ message: Text) -> some View {
        VStack(spacing: 8) {
            Image(systemName: Icons.magnifyingGlass)
                .font(.system(size: 32))
                .foregroundColor(.gray)
            message
                .font(.subheadline)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    var searchingView: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Searching...")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    func emptyPlaylistHint(onAddSongs: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Image(systemName: Icons.musicNoteList)
                .font(.system(size: 36))
                .foregroundColor(.gray)
            Text("No songs yet")
                .font(.subheadline)
            Button("Add Songs", action: onAddSongs)
                .buttonStyle(.link)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    func noResultsText(for query: String) -> Text {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 {
            return Text("Type at least 2 characters to search").foregroundColor(.secondary)
        }
        return Text("No songs found")
    }

    var reorderHint: some View {
        HStack(spacing: 6) {
            Image(systemName: Icons.infoCircle)
                .font(.system(size: 12))
            Text("Drag to reorder. This order is shown when the playlist is sorted by \"Custom\".")
                .font(.subheadline)
            Spacer()
        }
        .foregroundColor(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Search Box

    struct SearchBox: View {
        @Binding var text: String
        let placeholder: LocalizedStringKey
        let onChange: () -> Void

        var body: some View {
            HStack {
                Image(systemName: Icons.magnifyingGlass)
                    .foregroundColor(.secondary)

                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .onSubmit { onChange() }
                    .onChange(of: text) { onChange() }

                if !text.isEmpty {
                    Button(action: {
                        text = ""
                        onChange()
                    }, label: {
                        Image(systemName: Icons.xmarkCircleFill)
                            .foregroundColor(.secondary)
                    })
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: RegularPlaylistEditorSheet.controlHeight)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
            )
        }
    }

    // MARK: - Track Row

    struct TrackRow: View {
        enum Accessory {
            case add(() -> Void)
            case remove(() -> Void)
            case inPlaylist
        }

        let track: Track
        let accessory: Accessory
        var isReorderable: Bool = false

        /// Tracks already in the playlist are dimmed in the add results.
        private var isDimmed: Bool {
            if case .inPlaylist = accessory { return true }
            return false
        }

        var body: some View {
            HStack(spacing: 12) {
                if isReorderable {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary.opacity(0.5))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.system(size: 13))
                        .lineLimit(1)

                    Text("\(track.displayArtist) • \(track.displayAlbum)")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .opacity(isDimmed ? 0.4 : 1)

                Spacer()

                Text(HelperUtils.formattedShortDuration(track.duration))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                    .opacity(isDimmed ? 0.4 : 1)

                accessoryView
            }
            .padding(.vertical, 6)
        }

        @ViewBuilder private var accessoryView: some View {
            switch accessory {
            case .add(let action):
                Button(action: action) {
                    Image(systemName: Icons.plusCircleFill)
                        .font(.system(size: 16))
                        .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)
                .help("Add to playlist")

            case .remove(let action):
                Button(action: action) {
                    Image(systemName: Icons.minusCircleFill)
                        .font(.system(size: 16))
                        .foregroundColor(.red)
                }
                .buttonStyle(.plain)
                .help("Remove from playlist")

            case .inPlaylist:
                Text("In playlist")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }
}
