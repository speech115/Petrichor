import SwiftUI

extension TrackDetailView {
    // MARK: - Combined Metadata

    func trackInformationItems(for fullTrack: FullTrack) -> [(label: String, value: String)] {
        var items: [(label: String, value: String)] = []

        appendBasicTrackInfo(fullTrack, to: &items)
        appendExtendedTrackInfo(fullTrack.extendedMetadata, to: &items)
        appendPlaybackTrackInfo(fullTrack, to: &items)

        return items
    }

    private func appendBasicTrackInfo(_ fullTrack: FullTrack, to items: inout [(label: String, value: String)]) {
        appendIfPresent(String(localized: "Album"), fullTrack.album, ignoring: "Unknown Album", to: &items)
        appendIfPresent(String(localized: "Album Artist"), fullTrack.albumArtist, to: &items)
        items.append((String(localized: "Duration"), HelperUtils.formattedShortDuration(fullTrack.duration)))
        appendIfPresent(String(localized: "Track"), countDisplay(number: fullTrack.trackNumber, total: fullTrack.totalTracks), to: &items)
        appendIfPresent(String(localized: "Disc"), countDisplay(number: fullTrack.discNumber, total: fullTrack.totalDiscs), to: &items)
        appendIfPresent(String(localized: "Genre"), fullTrack.genre, ignoring: "Unknown Genre", to: &items)
        appendIfPresent(String(localized: "Year"), fullTrack.year, ignoring: "Unknown Year", to: &items)
        appendIfPresent(String(localized: "Composer"), fullTrack.composer, ignoring: "Unknown Composer", to: &items)
        appendIfPresent(String(localized: "Release Date"), fullTrack.releaseDate.flatMap { $0.isEmpty ? nil : formatDate($0) }, to: &items)
        appendIfPresent(
            String(localized: "Original Release"),
            fullTrack.originalReleaseDate.flatMap { $0.isEmpty ? nil : formatDate($0) },
            to: &items
        )
    }

    private func appendIfPresent(
        _ label: String,
        _ value: String?,
        ignoring placeholder: String? = nil,
        to items: inout [(label: String, value: String)]
    ) {
        guard let value, !value.isEmpty, value != placeholder else { return }
        items.append((label, value))
    }

    private func countDisplay(number: Int?, total: Int?) -> String? {
        guard let number else { return nil }
        if let total { return String(localized: "\(number) of \(total)") }
        return "\(number)"
    }

    private func appendExtendedTrackInfo(_ extendedMetadata: ExtendedMetadata?, to items: inout [(label: String, value: String)]) {
        guard let ext = extendedMetadata else { return }

        appendIfPresent(String(localized: "Conductor"), ext.conductor, to: &items)
        appendIfPresent(String(localized: "Producer"), ext.producer, to: &items)
        appendIfPresent(String(localized: "Label"), ext.label, to: &items)
        appendIfPresent(String(localized: "Publisher"), ext.publisher, to: &items)
        appendIfPresent(String(localized: "ISRC"), ext.isrc, to: &items)
    }

    private func appendPlaybackTrackInfo(_ fullTrack: FullTrack, to items: inout [(label: String, value: String)]) {
        if let bpm = fullTrack.bpm, bpm > 0 {
            items.append((String(localized: "BPM"), "\(bpm)"))
        }

        if let rating = fullTrack.rating, rating > 0 {
            items.append((String(localized: "Rating"), String(repeating: "★", count: rating) + String(repeating: "☆", count: 5 - rating)))
        }

        if fullTrack.playCount > 0 {
            items.append((String(localized: "Play Count"), "\(fullTrack.playCount)"))
        }

        if let lastPlayed = fullTrack.lastPlayedDate {
            items.append((String(localized: "Last Played"), formatDate(lastPlayed)))
        }

        if fullTrack.isFavorite {
            items.append((String(localized: "Favorite"), String(localized: "Yes")))
        }

        if fullTrack.compilation {
            items.append((String(localized: "Compilation"), String(localized: "Yes")))
        }
    }

    // MARK: - Helper Methods

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private func formatDate(_ dateString: String) -> String {
        if let date = parseDateString(dateString) {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            return formatter.string(from: date)
        }

        return dateString
    }

    private func parseDateString(_ dateString: String) -> Date? {
        let iso8601Formatter = ISO8601DateFormatter()
        if let date = iso8601Formatter.date(from: dateString) {
            return date
        }

        let dateFormatter = DateFormatter()

        let formats = ["yyyy-MM-dd", "yyyy-MM", "yyyy"]
        for format in formats {
            dateFormatter.dateFormat = format
            if let date = dateFormatter.date(from: dateString) {
                return date
            }
        }

        return nil
    }
}

// MARK: - File Details Section View

struct FileDetailsSection: View {
    let fullTrack: FullTrack
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(spacing: 8) {
                ForEach(fileDetailsItems, id: \.label) { item in
                    HStack(alignment: .top, spacing: 12) {
                        Text(item.label)
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                            .frame(width: 100, alignment: .trailing)

                        Text(item.value)
                            .font(.system(size: 13))
                            .foregroundColor(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.quaternary.opacity(0.5))
            )
            .padding(.top, 6)
        } label: {
            Text("File Details")
                .font(.headline)
        }
    }

    private var fileDetailsItems: [(label: String, value: String)] {
        var items: [(label: String, value: String)] = []

        // File format
        items.append((String(localized: "Format"), fullTrack.format.uppercased()))

        // Audio properties
        if let codec = fullTrack.codecDisplay {
            items.append((String(localized: "Codec"), codec))
        }

        if let bitrate = fullTrack.bitrateDisplay {
            items.append((String(localized: "Bitrate"), bitrate))
        }

        if let sampleRate = fullTrack.sampleRateDisplay {
            items.append((String(localized: "Sample Rate"), sampleRate))
        }

        if let bitDepth = fullTrack.bitDepth, bitDepth > 0 {
            items.append((String(localized: "Bit Depth"), String(localized: "\(bitDepth)-bit")))
        }

        if let channels = fullTrack.channelsDisplay {
            items.append((String(localized: "Channels"), channels))
        }

        // File info
        if let fileSize = fullTrack.fileSize, fileSize > 0 {
            items.append((String(localized: "File Size"), formatFileSize(fileSize)))
        }

        // File path
        items.append((String(localized: "File Path"), fullTrack.url.path))

        // Dates
        if let dateAdded = fullTrack.dateAdded {
            items.append((String(localized: "Date Added"), formatDate(dateAdded)))
        }

        if let dateModified = fullTrack.dateModified {
            items.append((String(localized: "Date Modified"), formatDate(dateModified)))
        }

        // Media Type
        if let mediaType = fullTrack.mediaType, !mediaType.isEmpty {
            items.append((String(localized: "Media Type"), mediaType))
        }

        return items
    }

    private func formatFileSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
