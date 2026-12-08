import SwiftUI
import UniformTypeIdentifiers

struct AddMusicSheet: View {
    private enum ImportPhase {
        case idle(message: String? = nil)
        case choosingFiles
        case importing
    }

    @EnvironmentObject private var libraryManager: LibraryManager
    @Environment(\.dismiss)
    private var dismiss
    @State private var phase: ImportPhase = .idle()

    private var isImporting: Bool {
        if case .importing = phase { return true }
        return false
    }

    private var statusMessage: String? {
        if case .idle(let message) = phase { return message }
        return nil
    }

    private var isChoosingFiles: Binding<Bool> {
        Binding(
            get: {
                if case .choosingFiles = phase { return true }
                return false
            },
            set: { presented in
                if presented {
                    phase = .choosingFiles
                } else if case .choosingFiles = phase {
                    phase = .idle()
                }
            }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Choose audio files to copy into Petrichor. The originals stay where they are.")
                    Button("Choose Files") { phase = .choosingFiles }
                        .disabled(isImporting)
                    if isImporting { ProgressView("Adding music…") }
                    if let message = statusMessage { Text(message).foregroundStyle(.secondary) }
                }
                Section("Import a Folder") {
                    Text("In Files, copy your music folder to On My iPhone → Petrichor. Return here and the library will update automatically.")
                }
            }
            .navigationTitle("Add Music")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(isImporting)
                }
            }
            .fileImporter(isPresented: isChoosingFiles, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    if urls.isEmpty {
                        phase = .idle()
                    } else {
                        importFiles(urls)
                    }
                case .failure:
                    phase = .idle(message: String(localized: "Unable to read the selected files. Try again."))
                }
            }
        }
        .interactiveDismissDisabled(isImporting)
    }

    private func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        phase = .importing
        Task {
            let outcomeMessage: String
            do {
                let skipped = try await libraryManager.importMusicFiles(urls)
                if skipped == urls.count {
                    outcomeMessage = String(localized: "No files were added. Choose supported audio files and check available storage.")
                } else {
                    outcomeMessage = skipped == 0
                        ? String(localized: "Files copied to Petrichor.")
                        : String(localized: "Some files could not be copied. The remaining files are in Petrichor.")
                }
            } catch {
                outcomeMessage = String(localized: "Unable to add music. Check the files and available storage, then try again.")
                Logger.error("Music import failed: \(error)")
            }
            phase = .idle(message: outcomeMessage)
        }
    }
}
