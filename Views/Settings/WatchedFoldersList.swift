import SwiftUI

/// The Library settings' "Folders (N)" disclosure: the watched folders, with
/// select mode for removing several at once and the confirmation for removal.
struct WatchedFoldersList: View {
    let isLibraryUpdateInProgress: Bool
    let isCommandKeyPressed: Bool

    @EnvironmentObject var libraryManager: LibraryManager

    @State private var isExpanded: Bool = false
    /// The checked folders in select mode; nil outside it.
    @State private var selectedFolderIDs: Set<Int64>?
    @State private var foldersToRemove: [Folder] = []

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(spacing: 8) {
                // Selection + Add Folder controls
                HStack {
                    Button(action: toggleSelectMode) {
                        Text(selectedFolderIDs != nil ? String(localized: "Done") : String(localized: "Select"))
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(libraryManager.folders.isEmpty || isLibraryUpdateInProgress)

                    if let selectedFolderIDs {
                        Text("\(selectedFolderIDs.count) selected")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.leading, 4)
                    }

                    Spacer()

                    if let selectedFolderIDs, !selectedFolderIDs.isEmpty {
                        Button(action: removeSelectedFolders) {
                            Label("Remove Selected", systemImage: "trash")
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .tint(.red)
                    }

                    Button(action: { AddFolderPanel.present(then: libraryManager.addFolders) }, label: {
                        Label("Add Folder", systemImage: "plus")
                    })
                    .buttonStyle(.bordered)
                    .tint(.accentColor)
                    .help("Add a folder to library")
                    .disabled(isLibraryUpdateInProgress)
                }

                // Folders list
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if libraryManager.folders.isEmpty {
                            Text("No folders added yet")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 80)
                        } else {
                            ForEach(libraryManager.folders) { folder in
                                CompactFolderRowView(
                                    folder: folder,
                                    isSelected: selectedFolderIDs.map { $0.contains(folder.id ?? -1) },
                                    isCommandKeyPressed: isCommandKeyPressed,
                                    onToggleSelection: { toggleFolderSelection(folder) },
                                    onRefresh: { libraryManager.refreshFolder(folder, hardRefresh: isCommandKeyPressed) },
                                    onRemove: { foldersToRemove = [folder] }
                                )
                                .padding(.horizontal, 6)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(height: 140)
                .background(Color.secondary.opacity(0.08))
                .cornerRadius(6)
            }
            .padding(.top, 6)
        } label: {
            Text("Folders (\(libraryManager.folders.count))")
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: AnimationDuration.mediumDuration)) {
                        isExpanded.toggle()
                    }
                }
        }
        .alert(
            foldersToRemove.count == 1 ? String(localized: "Remove Folder") : String(localized: "Remove Folders"),
            isPresented: .init(
                get: { !foldersToRemove.isEmpty },
                set: { if !$0 { foldersToRemove = [] } }
            )
        ) {
            Button("Cancel", role: .cancel) { }
            Button("Remove", role: .destructive) { removeFolders(foldersToRemove) }
        } message: {
            let count = foldersToRemove.count
            if count == 1 {
                Text(
                    """
                    Are you sure you want to stop watching "\(foldersToRemove[0].name)"? \
                    This will remove all tracks from this folder from your library.
                    """
                )
            } else {
                Text("Are you sure you want to remove \(count) folders? This will remove all tracks from these folders from your library.")
            }
        }
    }

    private func toggleSelectMode() {
        guard !libraryManager.folders.isEmpty else { return }

        withAnimation(.easeInOut(duration: AnimationDuration.mediumDuration)) {
            selectedFolderIDs = selectedFolderIDs == nil ? [] : nil
        }
    }

    private func toggleFolderSelection(_ folder: Folder) {
        guard let folderId = folder.id else { return }

        withAnimation(.easeInOut(duration: AnimationDuration.quickDuration)) {
            selectedFolderIDs?.formSymmetricDifference([folderId])
        }
    }

    private func removeSelectedFolders() {
        foldersToRemove = libraryManager.folders.filter { folder in
            guard let id = folder.id else { return false }
            return selectedFolderIDs?.contains(id) == true
        }
    }

    private func removeFolders(_ folders: [Folder]) {
        Task {
            NotificationManager.shared.startActivity(
                folders.count == 1
                    ? String(localized: "Removing folder '\(folders[0].name)'...")
                    : String(localized: "Removing \(folders.count) folders...")
            )

            try? await Task.sleep(nanoseconds: TimeConstants.fiftyMilliseconds)

            for folder in folders {
                libraryManager.removeFolder(folder)
                try? await Task.sleep(nanoseconds: TimeConstants.fiftyMilliseconds)
            }

            NotificationManager.shared.addMessage(
                .info,
                folders.count == 1
                    ? String(localized: "Removed folder '\(folders[0].name)'")
                    : String(localized: "Removed \(folders.count) folders")
            )
            selectedFolderIDs = nil
            foldersToRemove = []
        }
    }
}

private struct CompactFolderRowView: View {
    let folder: Folder
    /// Whether the folder is checked in select mode; nil outside it.
    let isSelected: Bool?
    let isCommandKeyPressed: Bool
    let onToggleSelection: () -> Void
    let onRefresh: () -> Void
    let onRemove: () -> Void

    @State private var isHovered = false

    private var hoverBackground: Color {
        isHovered ? Color(nsColor: .selectedContentBackgroundColor).opacity(0.15) : Color.clear
    }

    var body: some View {
        HStack(spacing: 12) {
            // Selection checkbox (only in select mode)
            if let isSelected {
                Image(systemName: isSelected ? Icons.checkmarkSquareFill : Icons.square)
                    .font(.system(size: 16))
                    .foregroundColor(isSelected ? .accentColor : .secondary)
                    .onTapGesture {
                        onToggleSelection()
                    }
            }

            // Folder icon
            Image(systemName: Icons.folderFill)
                .font(.system(size: 16))
                .foregroundColor(.secondary)

            // Folder info
            HStack(spacing: 6) {
                Text(folder.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .help(folder.name)

                Text("(\(folder.url.path))")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(folder.url.path)

                Spacer(minLength: 8)

                Text("\(folder.trackCount) tracks")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            // Individual actions (when not in select mode)
            if isSelected == nil {
                HStack(spacing: 4) {
                    Button(action: onRefresh) {
                        Image(systemName: isCommandKeyPressed ? Icons.arrowClockwiseCircle : Icons.arrowClockwise)
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(isCommandKeyPressed
                        ? String(localized: "⌘ + Click for deep refresh (re-scans all metadata)")
                        : String(localized: "Refresh this folder. Hold ⌘ for deep refresh"))

                    Button(action: onRemove) {
                        Image(systemName: Icons.minusCircleFill)
                            .font(.system(size: 14))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Remove this folder")
                }
                .padding(.trailing, 4)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected == true ? Color.accentColor.opacity(0.1) : hoverBackground)
                .animation(.easeInOut(duration: 0.15), value: isHovered)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            if isSelected != nil {
                onToggleSelection()
            }
        }
    }
}
