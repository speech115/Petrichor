import Foundation
import Testing
@testable import Petrichor

// Characterization of the queue a `PlaylistManager` keeps without a player:
// the cursor arithmetic of the queue edits, what Next/Previous/swipe pick per
// repeat mode, and the sidebar order. `QueueModel` is the rule written out
// once; every random edit sequence must leave the manager where it says.

private let pool: [Track] = (0..<6).map { Track(url: URL(fileURLWithPath: "/queue/\($0).mp3")) }

/// The queue rules, one edit at a time.
private struct QueueModel {
    var ids: [String] = []
    var cursor = -1

    mutating func playNext(_ id: String) {
        guard !ids.isEmpty, cursor >= 0 else {
            ids = [id]
            cursor = 0
            return
        }
        if let existing = ids.firstIndex(of: id) {
            guard existing != cursor else { return }
            ids.remove(at: existing)
            if existing < cursor { cursor -= 1 }
        }
        ids.insert(id, at: min(cursor + 1, ids.count))
    }

    mutating func addToQueue(_ id: String) {
        guard !ids.isEmpty else {
            ids = [id]
            cursor = 0
            return
        }
        if !ids.contains(id) { ids.append(id) }
    }

    mutating func enqueue(_ batch: [String], playNext next: Bool) {
        guard !batch.isEmpty else { return }
        guard !ids.isEmpty else {
            ids = batch
            cursor = 0
            return
        }
        if next {
            batch.reversed().forEach { playNext($0) }
        } else {
            batch.forEach { addToQueue($0) }
        }
    }

    mutating func remove(at index: Int) {
        guard ids.indices.contains(index), index != cursor else { return }
        ids.remove(at: index)
        if index < cursor { cursor -= 1 }
    }

    mutating func drop(at index: Int) {
        guard ids.indices.contains(index) else { return }
        ids.remove(at: index)
        if index < cursor {
            cursor -= 1
        } else if index == cursor {
            cursor = min(cursor, ids.count - 1)
        }
    }

    mutating func move(from source: Int, to destination: Int) {
        guard ids.indices.contains(source), ids.indices.contains(destination), source != destination else { return }
        ids.insert(ids.remove(at: source), at: destination)
        if source == cursor {
            cursor = destination
        } else if source < cursor, destination >= cursor {
            cursor -= 1
        } else if source > cursor, destination <= cursor {
            cursor += 1
        }
    }

    mutating func jump(to index: Int) {
        if ids.indices.contains(index) { cursor = index }
    }
}

@MainActor
@Test(arguments: FuzzText.seeds(150))
func queueEditsKeepTheCursorOnTheRuleSequence(seed: UInt64) {
    var rng = SeededGenerator(seed: seed)
    let manager = PlaylistManager()
    var model = QueueModel()

    for step in 0..<40 {
        let track = pool.randomElement(using: &rng) ?? pool[0]
        let index = Int.random(in: -1...(model.ids.count), using: &rng)
        let other = Int.random(in: -1...(model.ids.count), using: &rng)
        switch Int.random(in: 0..<9, using: &rng) {
        case 0:
            manager.playNext(track)
            model.playNext(track.id)
        case 1:
            manager.addToQueue(track)
            model.addToQueue(track.id)
        case 2:
            let batch = (0..<Int.random(in: 0...3, using: &rng)).map { _ in pool.randomElement(using: &rng) ?? pool[0] }
            let next = Bool.random(using: &rng)
            manager.enqueue(batch, playNext: next)
            model.enqueue(batch.map(\.id), playNext: next)
        case 3:
            manager.removeFromQueue(at: index)
            model.remove(at: index)
        case 4:
            manager.dropQueueEntry(at: index)
            model.drop(at: index)
        case 5:
            manager.moveInQueue(from: index, to: other)
            model.move(from: index, to: other)
        case 6:
            manager.playFromQueue(at: index)
            model.jump(to: index)
        case 7:
            manager.advanceQueueIndex(to: index)
            model.jump(to: index)
        default:
            if Int.random(in: 0..<4, using: &rng) == 0 {
                manager.clearQueue()
                model = QueueModel()
            }
        }
        guard manager.currentQueue.map(\.id) == model.ids, manager.currentQueueIndex == model.cursor else {
            Issue.record("seed \(seed) step \(step): \(manager.currentQueue.map(\.id)) @\(manager.currentQueueIndex), want \(model.ids) @\(model.cursor)")
            return
        }
    }
}

@MainActor
@Test func queueEntriesNeverCarryArtwork() {
    let manager = PlaylistManager()
    let heavy = pool.map { track -> Track in
        var copy = track
        copy.albumArtworkData = Data([1, 2, 3])
        copy.albumArtworkThumbnail = Data([4])
        return copy
    }
    manager.replaceCurrentQueue(Array(heavy[0...1]), index: 0)
    manager.playNext(heavy[2])
    manager.addToQueue(heavy[3])
    manager.enqueue([heavy[4], heavy[5]], playNext: true)
    #expect(manager.currentQueue.count == 6)
    #expect(manager.currentQueue.allSatisfy { $0.albumArtworkData == nil && $0.albumArtworkThumbnail == nil })
}

@MainActor
@Test(arguments: FuzzText.seeds(60))
func navigationFollowsTheRepeatMode(seed: UInt64) {
    var rng = SeededGenerator(seed: seed)
    let count = Int.random(in: 1...5, using: &rng)
    let cursor = Int.random(in: 0..<count, using: &rng)
    let mode = [RepeatMode.off, .all, .one].randomElement(using: &rng) ?? .off
    let manager = PlaylistManager()
    manager.repeatMode = mode
    manager.replaceCurrentQueue(Array(pool.prefix(count)), index: cursor)

    let next: Int? = switch mode {
    case .one: cursor
    case .all: (cursor + 1) % count
    case .off: cursor + 1 < count ? cursor + 1 : nil
    }
    #expect(manager.peekNextTrack()?.index == next)
    #expect(manager.peekNextTrack()?.track.id == next.map { pool[$0].id })

    for forward in [true, false] {
        var adjacent: Int? = cursor + (forward ? 1 : -1)
        if let index = adjacent, !(0..<count).contains(index) {
            adjacent = mode == .all && count > 1 ? (forward ? 0 : count - 1) : nil
        }
        #expect(manager.adjacentQueueTrack(forward: forward)?.index == adjacent)
        #expect(manager.adjacentQueueTrack(forward: forward)?.track.id == adjacent.map { pool[$0].id })
    }

    manager.playNextTrack()
    #expect(manager.currentQueueIndex == next ?? cursor)

    manager.advanceQueueIndex(to: cursor)
    manager.playPreviousTrack()
    let previous = switch mode {
    case .one: cursor
    case .all: cursor > 0 ? cursor - 1 : count - 1
    case .off: max(cursor - 1, 0)
    }
    #expect(manager.currentQueueIndex == previous)
}

@MainActor
@Test func emptyQueueNavigationDoesNothingWithoutALibrary() {
    let manager = PlaylistManager()
    #expect(manager.peekNextTrack() == nil)
    #expect(manager.adjacentQueueTrack(forward: true) == nil)
    manager.playNextTrack()
    manager.playPreviousTrack()
    #expect(manager.currentQueue.isEmpty)
    #expect(manager.currentQueueIndex == -1)
}

@MainActor
@Test func repeatModeCyclesOffAllOne() {
    let manager = PlaylistManager()
    var seen: [RepeatMode] = []
    for _ in 0..<4 {
        manager.toggleRepeatMode()
        seen.append(manager.repeatMode)
    }
    #expect(seen == [.all, .one, .off, .all])
}

@MainActor
@Test func playingFromAListQueuesTheWholeListAtTheTappedRow() {
    let manager = PlaylistManager()
    manager.play(pool[2], source: .library(context: pool))
    #expect(manager.currentQueue.map(\.id) == pool.map(\.id))
    #expect(manager.currentQueueIndex == 2)
    #expect(manager.currentQueueSource == .library)
    #expect(manager.currentPlaylist == nil)

    let playlist = Playlist(name: "List", tracks: Array(pool.prefix(3)))
    manager.play(pool[1], source: .playlist(playlist))
    #expect(manager.currentQueue.map(\.id) == pool.prefix(3).map(\.id))
    #expect(manager.currentQueueIndex == 1)
    #expect(manager.currentQueueSource == .playlist)
    #expect(manager.queueSourceName == "List")

    manager.play(pool[5], source: .playlist(playlist))
    #expect(manager.currentQueueIndex == 1, "a track outside the playlist starts nothing")

    manager.playTrack(pool[4])
    #expect(manager.currentQueue.map(\.id) == [pool[4].id])
    #expect(manager.queueSourceName == nil)
}

@MainActor
@Test(arguments: FuzzText.seeds(40))
func shuffledStartLeadsWithTheChosenTrack(seed: UInt64) {
    var rng = SeededGenerator(seed: seed)
    let manager = PlaylistManager()
    manager.isShuffleEnabled = true
    let chosen = pool.randomElement(using: &rng) ?? pool[0]
    manager.playTrack(chosen, fromTracks: pool)
    #expect(manager.currentQueueIndex == 0)
    #expect(manager.currentQueue.first?.id == chosen.id)
    #expect(Set(manager.currentQueue.map(\.id)) == Set(pool.map(\.id)))
    #expect(manager.currentQueue.count == pool.count)
}

@MainActor
@Test(arguments: FuzzText.seeds(40))
func sidebarOrderIsSmartByCreationThenRegularBySortOrder(seed: UInt64) {
    var rng = SeededGenerator(seed: seed)
    let dates = (0..<12).map { Date(timeIntervalSince1970: Double($0) * 100) }.shuffled(using: &rng)
    let playlists = dates.enumerated().map { offset, date -> Playlist in
        var playlist = Bool.random(using: &rng)
            ? Playlist(name: "S\(offset)", criteria: SmartPlaylistCriteria())
            : Playlist(name: "R\(offset)")
        playlist.dateCreated = date
        playlist.sortOrder = Int.random(in: 0...3, using: &rng)
        return playlist
    }.shuffled(using: &rng)

    let sorted = PlaylistManager().sortPlaylists(
        smart: playlists.filter { $0.type == .smart },
        regular: playlists.filter { $0.type == .regular }
    )

    let smart = playlists.filter { $0.type == .smart }.sorted { $0.dateCreated < $1.dateCreated }
    let regular = playlists.filter { $0.type == .regular }
        .sorted { ($0.sortOrder, $0.dateCreated) < ($1.sortOrder, $1.dateCreated) }
    #expect(sorted.map(\.id) == (smart + regular).map(\.id))
}
