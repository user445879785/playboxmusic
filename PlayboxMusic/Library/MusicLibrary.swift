import Combine
import Foundation
import Security
import UIKit

/// A passage of a song: only this part plays (seconds from the start).
struct Clip: Hashable, Sendable {
    var start: Double
    var end: Double
}

struct Track: Identifiable, Hashable, Sendable {
    let url: URL
    let addedAt: Date
    /// Set when a playlist entry is limited to one passage of the song.
    var clip: Clip? = nil

    var id: URL { url }
    var title: String { url.deletingPathExtension().lastPathComponent }
    var folder: String { url.deletingLastPathComponent().lastPathComponent }
    var fileExtension: String { url.pathExtension.uppercased() }

    // The same file is the same song, whenever the folder was last scanned.
    // (Comparing the date too made "now playing" marks vanish after a rescan.)
    static func == (a: Track, b: Track) -> Bool { a.url == b.url }
    func hash(into hasher: inout Hasher) { hasher.combine(url) }
}

/// Catalog details saved for a downloaded file (title, artist, album, cover).
struct TrackMeta: Codable, Hashable, Sendable {
    var title: String
    var artist: String?
    var album: String?
    var artworkURL: URL?
}

/// A list of songs you made, saved by each song's place in the library.
struct Playlist: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var items: [String]
    var created: Date
    /// A cover you chose or generated: a file name in Music/.covers.
    var cover: String? = nil
}

/// One listen, for listening stats: the song's key, when, and how long it is.
struct ListenEvent: Codable, Sendable {
    let key: String
    let at: Double
    let seconds: Double
}

/// How often and how recently a song was played, for smart playlists.
struct PlayStat: Codable, Sendable {
    var count: Int
    var last: Double
}

/// Playlists that fill themselves from what you add, star and play.
enum SmartPlaylist: String, CaseIterable, Identifiable, Hashable {
    case recentlyAdded, mostPlayed, rediscover, lossless

    var id: String { rawValue }

    var name: String {
        switch self {
        case .recentlyAdded: "Recently Added"
        case .mostPlayed: "Most Played"
        case .rediscover: "Rediscover"
        case .lossless: "Lossless"
        }
    }

    var symbol: String {
        switch self {
        case .recentlyAdded: "clock"
        case .mostPlayed: "flame"
        case .rediscover: "arrow.counterclockwise"
        case .lossless: "waveform"
        }
    }

    var detail: String {
        switch self {
        case .recentlyAdded: "The last 100 songs you added."
        case .mostPlayed: "What you play the most."
        case .rediscover: "Starred and well-played songs you haven't heard for a month."
        case .lossless: "FLAC, ALAC, WAV and AIFF files."
        }
    }
}

/// A library search result; `lyric` is the matching line when the words
/// were found in a song's saved lyrics instead of its title.
struct LibraryHit: Sendable {
    let track: Track
    let lyric: String?
}

/// Lists audio files downloaded into Documents/Music (also visible in the Files app).
@MainActor
final class MusicLibrary: ObservableObject {
    static let shared = MusicLibrary()
    @Published private(set) var tracks: [Track] = [] { didSet { dropIndexes() } }
    @Published private(set) var metadata: [String: TrackMeta] = [:] { didSet { dropIndexes() } }

    /// Songs grouped into an album or an artist, for the Library page.
    struct SongGroup: Identifiable {
        let name: String
        /// The album's artist; empty for an artist group.
        let artist: String
        let tracks: [Track]
        /// When its newest song was added.
        let newest: Date
        var id: String { name }
    }

    // Built the first time they are asked for and dropped when songs or
    // details change, so pages don't regroup the library on every redraw.
    private var keyIndex: [String: Track]?
    private var albumIndex: [SongGroup]?
    private var artistIndex: [SongGroup]?

    /// Built on first use and dropped with the other indexes.
    var folderIndex: [String: [(name: String, path: String, count: Int)]] = [:]
    var artistRank: [(name: String, track: Track)]?

    private func dropIndexes() {
        folderIndex = [:]
        artistRank = nil
        titleIndex = nil
        keyIndex = nil
        albumIndex = nil
        artistIndex = nil
    }

    private func byKey() -> [String: Track] {
        if let keyIndex { return keyIndex }
        let built = Dictionary(tracks.map { (key(for: $0.url), $0) }, uniquingKeysWith: { first, _ in first })
        keyIndex = built
        return built
    }

    private func groups(by name: (TrackMeta) -> String?, inFileOrder: Bool) -> [SongGroup] {
        var found: [String: [Track]] = [:]
        for track in tracks {
            guard let meta = metadata[key(for: track.url)], let value = name(meta), !value.isEmpty else { continue }
            found[value, default: []].append(track)
        }
        return found.map { name, songs in
            // Album files usually start with the track number.
            let ordered = inFileOrder
                ? songs.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
                : songs
            return SongGroup(name: name, artist: inFileOrder ? (meta(for: songs[0])?.artist ?? "") : "",
                         tracks: ordered, newest: songs.map(\.addedAt).max() ?? .distantPast)
        }
    }

    func albums() -> [SongGroup] {
        if let albumIndex { return albumIndex }
        let built = groups(by: { $0.album }, inFileOrder: true)
        albumIndex = built
        return built
    }

    func artists() -> [SongGroup] {
        if let artistIndex { return artistIndex }
        let built = groups(by: { $0.artist }, inFileOrder: false)
        artistIndex = built
        return built
    }

    func tracks(in collection: LibraryCollection) -> [Track] {
        switch collection {
        case .allSongs: return tracks
        case .starred: return favouriteTracks
        case .smart(let kind): return tracks(in: kind)
        case .album(let name): return albums().first { $0.name == name }?.tracks ?? []
        case .artist(let name): return artists().first { $0.name == name }?.tracks ?? []
        case .playlist(let id): return playlists.first { $0.id == id }.map { tracks(in: $0) } ?? []
        case .rules(let id): return rulePlaylists.first { $0.id == id }.map { quickTracks(for: $0) } ?? []
        case .folder(let path): return tracks(inFolder: path, deep: true)
        }
    }
    /// False until the first scan of the Music folder has finished.
    @Published private(set) var loaded = false
    @Published private(set) var favourites: Set<String> = []
    /// Snoozed songs (Spotify's 30-day Snooze): key → when the snooze ends.
    @Published private(set) var snoozed: [String: Double] = [:]
    /// Hidden songs: never played automatically until un-hidden.
    @Published private(set) var hidden: Set<String> = []
    @Published private(set) var playlists: [Playlist] = []
    /// Smart playlists you made from rules.
    @Published private(set) var rulePlaylists: [RulePlaylist] = []
    /// Every listen, oldest first, for stats.
    @Published private(set) var history: [ListenEvent] = []
    let root: URL
    /// The Music folder's real path, worked out once (it used to be
    /// resolved on disk for every title, star and snooze lookup).
    private let rootPrefix: String
    private var keyCache: [URL: String] = [:]
    /// Lowercased title → songs, so catalogue rows find a downloaded copy
    /// without walking the whole library. Rebuilt when songs or details change.
    private var titleIndex: [String: [Track]]?
    private var plays: [String: PlayStat] = [:]
    private var scanGeneration = 0
    private var saveTask: Task<Void, Never>?
    /// Files are written one after another off the main thread, in order.
    private let disk = DispatchQueue(label: "playbox.library.disk", qos: .utility)

    private var playlistsURL: URL { root.appendingPathComponent(".playbox-playlists.json") }

    private var metadataURL: URL { root.appendingPathComponent(".playbox-metadata.json") }

    private var playsURL: URL { root.appendingPathComponent(".playbox-plays.json") }

    private var rulesURL: URL { root.appendingPathComponent(".playbox-rules.json") }

    private var historyURL: URL { root.appendingPathComponent(".playbox-history.json") }

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = documents.appendingPathComponent("Music", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        rootPrefix = root.resolvingSymlinksInPath().path + "/"
        if let data = try? Data(contentsOf: metadataURL),
           let saved = try? JSONDecoder().decode([String: TrackMeta].self, from: data) {
            metadata = saved
        }
        favourites = Set(UserDefaults.standard.stringArray(forKey: "music.favourites") ?? [])
        let now = Date().timeIntervalSince1970
        snoozed = (UserDefaults.standard.dictionary(forKey: "music.snoozed") as? [String: Double] ?? [:])
            .filter { $0.value > now }
        hidden = Set(UserDefaults.standard.stringArray(forKey: "music.hidden") ?? [])
        if let data = try? Data(contentsOf: playlistsURL),
           let saved = try? JSONDecoder().decode([Playlist].self, from: data) {
            playlists = saved
        }
        if let data = try? Data(contentsOf: playsURL),
           let saved = try? JSONDecoder().decode([String: PlayStat].self, from: data) {
            plays = saved
        }
        if let data = try? Data(contentsOf: historyURL),
           let saved = try? JSONDecoder().decode([ListenEvent].self, from: data) {
            history = saved
        }
        if let data = try? Data(contentsOf: rulesURL),
           let saved = try? JSONDecoder().decode([RulePlaylist].self, from: data) {
            rulePlaylists = saved
        }
        // Show the songs from last time at once; the scan follows.
        if let snapshot = Self.loadSnapshot(root: root) {
            for item in snapshot { keyCache[item.track.url] = item.key }
            tracks = snapshot.map(\.track)
            loaded = true
        }
        reload()
    }

    // MARK: Launch snapshot

    private static var snapshotURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("library-snapshot.json")
    }

    private struct SnapshotEntry: Codable {
        let k: String
        let t: Double
    }

    private static func loadSnapshot(root: URL) -> [(track: Track, key: String)]? {
        guard let data = try? Data(contentsOf: snapshotURL),
              let entries = try? JSONDecoder().decode([SnapshotEntry].self, from: data), !entries.isEmpty else { return nil }
        return entries.map { entry in
            (Track(url: root.appendingPathComponent(entry.k), addedAt: Date(timeIntervalSince1970: entry.t)), entry.k)
        }
    }

    private func saveSnapshot() {
        let entries = tracks.map { SnapshotEntry(k: key(for: $0.url), t: $0.addedAt.timeIntervalSince1970) }
        let url = Self.snapshotURL
        disk.async {
            if let data = try? JSONEncoder().encode(entries) { try? data.write(to: url, options: .atomic) }
        }
    }

    var favouriteTracks: [Track] { tracks.filter(isFavourite) }

    func isFavourite(_ track: Track) -> Bool { favourites.contains(key(for: track.url)) }

    func setFavourite(_ track: Track, _ value: Bool) {
        let id = key(for: track.url)
        if value { favourites.insert(id) } else { favourites.remove(id) }
        UserDefaults.standard.set(Array(favourites), forKey: "music.favourites")
    }

    // MARK: Playlists

    @discardableResult
    func createPlaylist(_ name: String, with tracks: [Track] = []) -> Playlist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let playlist = Playlist(id: UUID(), name: trimmed.isEmpty ? "New Playlist" : trimmed,
                                items: tracks.map { key(for: $0.url) }, created: Date())
        playlists.insert(playlist, at: 0)
        savePlaylists()
        return playlist
    }

    func renamePlaylist(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].name = trimmed
        savePlaylists()
    }

    func deletePlaylist(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        savePlaylists()
    }

    func add(_ tracks: [Track], to id: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].items += tracks.map { Self.item(key(for: $0.url), $0.clip) }
        savePlaylists()
    }

    func removeFromPlaylist(_ id: UUID, at offsets: IndexSet) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        let places = shownPlaces(in: playlists[index])
        playlists[index].items.remove(atOffsets: IndexSet(offsets.compactMap { places[safe: $0] }))
        savePlaylists()
    }

    // A playlist entry is the song's key, optionally followed by a passage
    // ("key␟12.5-48.0"). Old playlists, which hold plain keys, read the same.
    private static let clipMark: Character = "\u{1F}"

    private static func item(_ key: String, _ clip: Clip?) -> String {
        guard let clip else { return key }
        return key + String(clipMark) + "\(clip.start)-\(clip.end)"
    }

    private static func split(_ item: String) -> (key: String, clip: Clip?) {
        guard let mark = item.firstIndex(of: clipMark) else { return (item, nil) }
        let numbers = item[item.index(after: mark)...].split(separator: "-").compactMap { Double($0) }
        let clip = numbers.count == 2 && numbers[1] > numbers[0] ? Clip(start: numbers[0], end: numbers[1]) : nil
        return (String(item[..<mark]), clip)
    }

    /// Where each song shown in a playlist sits in its saved list (entries
    /// whose file is gone are not shown).
    private func shownPlaces(in playlist: Playlist) -> [Int] {
        let known = Set(tracks.map { key(for: $0.url) })
        return playlist.items.indices.filter { known.contains(Self.split(playlist.items[$0]).key) }
    }

    /// Adds a second copy of an entry right after it, passage included.
    func duplicateInPlaylist(_ id: UUID, at offset: Int) {
        guard let index = playlists.firstIndex(where: { $0.id == id }),
              let place = shownPlaces(in: playlists[index])[safe: offset] else { return }
        playlists[index].items.insert(playlists[index].items[place], at: place + 1)
        savePlaylists()
    }

    /// Limits an entry to one passage of its song, or back to the whole song.
    func setClip(_ clip: Clip?, in id: UUID, at offset: Int) {
        guard let index = playlists.firstIndex(where: { $0.id == id }),
              let place = shownPlaces(in: playlists[index])[safe: offset] else { return }
        let key = Self.split(playlists[index].items[place]).key
        playlists[index].items[place] = Self.item(key, clip)
        savePlaylists()
    }

    /// `source` and `destination` are places in the list as shown, which
    /// leaves out entries whose file is gone; they are moved among the
    /// shown entries and the hidden ones keep their places. (Moving the
    /// saved list by the shown places crashed once a file was deleted.)
    func movePlaylistItems(_ id: UUID, from source: IndexSet, to destination: Int) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        let places = shownPlaces(in: playlists[index])
        let valid = IndexSet(source.filter { places.indices.contains($0) })
        guard !valid.isEmpty else { return }
        var shown = places.map { playlists[index].items[$0] }
        shown.move(fromOffsets: valid, toOffset: min(max(0, destination), shown.count))
        var items = playlists[index].items
        for (place, item) in zip(places, shown) { items[place] = item }
        playlists[index].items = items
        savePlaylists()
    }

    /// A playlist's songs that are still in the library, in order.
    func tracks(in playlist: Playlist) -> [Track] {
        let known = byKey()
        return playlist.items.compactMap { item -> Track? in
            let entry = Self.split(item)
            guard var track = known[entry.key] else { return nil }
            track.clip = entry.clip
            return track
        }
    }

    func contains(_ track: Track, in playlist: Playlist) -> Bool {
        let wanted = key(for: track.url)
        return playlist.items.contains { Self.split($0).key == wanted }
    }

    private func savePlaylists() {
        if let data = try? JSONEncoder().encode(playlists) {
            try? data.write(to: playlistsURL, options: .atomic)
        }
    }

    // MARK: Snooze and hide

    /// Days left on a song's snooze, or nil if it isn't snoozed.
    func snoozeDaysLeft(_ track: Track) -> Int? {
        guard let until = snoozed[key(for: track.url)] else { return nil }
        let left = until - Date().timeIntervalSince1970
        return left > 0 ? max(1, Int((left / 86_400).rounded(.up))) : nil
    }

    func isSnoozed(_ track: Track) -> Bool { snoozeDaysLeft(track) != nil }
    func isHidden(_ track: Track) -> Bool { hidden.contains(key(for: track.url)) }
    /// Left out of queues, shuffle, autoplay and mixes (still playable by tapping it).
    func isSkipped(_ track: Track) -> Bool { isHidden(track) || isSnoozed(track) }

    func snooze(_ track: Track, days: Int = 30) {
        snoozed[key(for: track.url)] = Date().addingTimeInterval(Double(days) * 86_400).timeIntervalSince1970
        UserDefaults.standard.set(snoozed, forKey: "music.snoozed")
    }

    func unsnooze(_ track: Track) {
        snoozed[key(for: track.url)] = nil
        UserDefaults.standard.set(snoozed, forKey: "music.snoozed")
    }

    func setHidden(_ track: Track, _ value: Bool) {
        let id = key(for: track.url)
        if value { hidden.insert(id) } else { hidden.remove(id) }
        UserDefaults.standard.set(Array(hidden), forKey: "music.hidden")
    }

    /// Songs to autoplay after the queue: same artist, then same folder, then
    /// favourites, then anything else not played recently.
    func similar(to track: Track, excluding played: [Track], limit: Int = 10) -> [Track] {
        let exclude = Set(played.suffix(50))
        let pool = tracks.filter { !exclude.contains($0) && !isSkipped($0) }
        let artist = meta(for: track)?.artist?.lowercased()
        let sameArtist = pool.filter { artist != nil && meta(for: $0)?.artist?.lowercased() == artist }
        let sameFolder = pool.filter { $0.url.deletingLastPathComponent() == track.url.deletingLastPathComponent() }
        let liked = pool.filter(isFavourite)
        var picked: [Track] = []
        for candidate in sameArtist.shuffled() + sameFolder + liked.shuffled() + pool.shuffled()
        where !picked.contains(candidate) {
            picked.append(candidate)
            if picked.count == limit { break }
        }
        return picked
    }

    /// The downloaded copy of a catalog song, if there is one.
    func downloaded(title: String?, artist: String?) -> Track? {
        guard let title = title?.lowercased() else { return nil }
        let wanted = artist?.lowercased()
        return index()[title]?.first { wanted == nil || meta(for: $0)?.artist?.lowercased() == wanted }
    }

    /// Whether a catalog song is already downloaded.
    func has(title: String?, artist: String?) -> Bool {
        downloaded(title: title, artist: artist) != nil
    }

    private func index() -> [String: [Track]] {
        if let titleIndex { return titleIndex }
        var built: [String: [Track]] = [:]
        for track in tracks {
            guard let meta = metadata[key(for: track.url)] else { continue }
            built[meta.title.lowercased(), default: []].append(track)
        }
        titleIndex = built
        return built
    }

    func meta(for track: Track) -> TrackMeta? { metadata[key(for: track.url)] }

    /// Saves catalogue details for a file (used when a download finishes).
    func setMeta(_ meta: TrackMeta, for url: URL) {
        var meta = meta
        // Album downloads leave the title empty; fill it from the file's
        // name now and from its tags as soon as they are read.
        if meta.title.isEmpty {
            meta.title = TagReader.parse(url).title
            Task {
                let tags = await TagReader.meta(for: url)
                guard var current = metadata[key(for: url)] else { return }
                current.title = tags.title
                metadata[key(for: url)] = current
                saveNow()
            }
        }
        metadata[key(for: url)] = meta
        saveNow()
    }

    /// Writes the details file off the main thread.
    private func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        let snapshot = metadata, url = metadataURL
        disk.async {
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
    }

    /// Saves shortly after a burst of changes instead of once per song.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled else { return }
            self.saveNow()
        }
    }

    /// Call when the app goes to the background: nothing waits unsaved.
    func flush() {
        if saveTask != nil { saveNow() }
    }

    func title(of track: Track) -> String { meta(for: track)?.title ?? track.title }

    func subtitle(of track: Track) -> String {
        guard let meta = meta(for: track) else { return track.folder }
        let text = [meta.artist, meta.album].compactMap { $0 }.joined(separator: " — ")
        return text.isEmpty ? track.folder : text
    }

    /// Keys are relative to the Music folder because the app container path changes.
    func key(for url: URL) -> String {
        if let known = keyCache[url] { return known }
        let value = Self.relativeKey(url, prefix: rootPrefix)
        keyCache[url] = value
        return value
    }

    nonisolated private static func relativeKey(_ url: URL, prefix: String) -> String {
        let path = url.resolvingSymlinksInPath().path
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    // MARK: Scanning

    /// Looks through the Music folder again, off the main thread.
    func reload() {
        Task { await refresh() }
    }

    /// Same as `reload`, for callers that want to wait for the new list.
    func refresh() async {
        scanGeneration += 1
        let generation = scanGeneration
        let root = root, prefix = rootPrefix
        let found = await Task.detached(priority: .userInitiated) { Self.scan(root, prefix: prefix) }.value
        // A newer scan is on its way; let that one publish.
        guard generation == scanGeneration else { return }
        for item in found { keyCache[item.track.url] = item.key }
        let list = found.map { $0.track }
        // Publishing an unchanged list would redraw every screen that shows songs.
        let same = list.count == tracks.count
            && zip(list, tracks).allSatisfy { $0.url == $1.url && $0.addedAt == $1.addedAt }
        if !same {
            tracks = list
            saveSnapshot()
        }
        if !loaded { loaded = true }
        fillMissingMeta()
    }

    nonisolated private static func scan(_ root: URL, prefix: String) -> [(track: Track, key: String)] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var found: [(track: Track, key: String)] = []
        for case let url as URL in enumerator
        where SlskAudio.extensions.contains(url.pathExtension.lowercased()) {
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            let track = Track(url: url, addedAt: values?.contentModificationDate ?? .distantPast)
            found.append((track, relativeKey(url, prefix: prefix)))
        }
        return found.sorted { $0.track.addedAt > $1.track.addedAt }
    }

    private var readingTags: Set<String> = []

    /// Reads tags (or parses names) for songs without saved details, so
    /// every song shows a proper title, artist and album. Tags are read a
    /// few songs at a time and published together: a big import redraws the
    /// lists a couple of times a second instead of once per song.
    private func fillMissingMeta() {
        let missing = tracks.filter {
            let id = key(for: $0.url)
            return metadata[id] == nil && !readingTags.contains(id)
        }
        guard !missing.isEmpty else { return }
        missing.forEach { readingTags.insert(key(for: $0.url)) }
        Task {
            var start = 0
            while start < missing.count {
                let chunk = Array(missing[start..<min(start + 16, missing.count)])
                start += chunk.count
                let read = await withTaskGroup(of: (URL, TrackMeta).self) { group -> [(URL, TrackMeta)] in
                    for track in chunk {
                        group.addTask { (track.url, await TagReader.meta(for: track.url)) }
                    }
                    var results: [(URL, TrackMeta)] = []
                    for await item in group { results.append(item) }
                    return results
                }
                var next = metadata
                // Keep details a download saved in the meantime.
                for (url, meta) in read where next[key(for: url)] == nil { next[key(for: url)] = meta }
                metadata = next
                scheduleSave()
            }
        }
    }

    func track(for url: URL) -> Track {
        tracks.first { $0.url.standardizedFileURL == url.standardizedFileURL }
            ?? Track(url: url, addedAt: Date())
    }

    func delete(_ track: Track) {
        try? FileManager.default.removeItem(at: track.url)
        metadata[key(for: track.url)] = nil
        saveNow()
        // Take it out of the list straight away; no need to rescan the folder.
        tracks.removeAll { $0 == track }
        saveSnapshot()
    }

    // MARK: Play counts and smart playlists

    /// Counts one listen (the player calls this once a song is half heard).
    func recordPlay(_ track: Track) {
        let id = key(for: track.url)
        var stat = plays[id] ?? PlayStat(count: 0, last: 0)
        stat.count += 1
        stat.last = Date().timeIntervalSince1970
        plays[id] = stat
        let snapshot = plays, url = playsURL
        disk.async {
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
        Task {
            let seconds = await TrackAnalyzer.shared.duration(for: track.url) ?? 0
            let clipped = track.clip.map { $0.end - $0.start } ?? seconds
            history.append(ListenEvent(key: id, at: stat.last, seconds: max(0, min(clipped, seconds > 0 ? seconds : clipped))))
            let events = history, file = historyURL
            disk.async {
                if let data = try? JSONEncoder().encode(events) { try? data.write(to: file, options: .atomic) }
            }
        }
    }

    /// The song a history entry belongs to, if it is still in the library.
    func track(forKey key: String) -> Track? { byKey()[key] }

    func tracks(in smart: SmartPlaylist) -> [Track] {
        let pool = tracks.filter { !isSkipped($0) }
        switch smart {
        case .recentlyAdded:
            return Array(pool.prefix(100))
        case .mostPlayed:
            return pool
                .compactMap { track in plays[key(for: track.url)].map { (track, $0.count) } }
                .sorted { $0.1 > $1.1 }
                .prefix(100)
                .map { $0.0 }
        case .rediscover:
            let monthAgo = Date().addingTimeInterval(-30 * 86_400).timeIntervalSince1970
            return pool
                .compactMap { track -> (Track, Double)? in
                    let stat = plays[key(for: track.url)]
                    let loved = isFavourite(track) || (stat?.count ?? 0) >= 3
                    let last = stat?.last ?? 0
                    return loved && last < monthAgo ? (track, last) : nil
                }
                .sorted { $0.1 < $1.1 }
                .prefix(100)
                .map { $0.0 }
        case .lossless:
            let lossless: Set<String> = ["FLAC", "ALAC", "WAV", "AIF", "AIFF", "APE", "WV"]
            return pool.filter { lossless.contains($0.fileExtension) }
        }
    }

    // MARK: Auto-tagging downloads

    var autoTagDownloads: Bool {
        get { UserDefaults.standard.object(forKey: "downloads.autoTag") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "downloads.autoTag") }
    }

    /// After a download: finds the song in the catalogue when nothing told
    /// us what it is, and saves the album cover next to the file.
    func autoTag(_ url: URL, meta: TrackMeta?) async {
        guard autoTagDownloads else { return }
        var details = meta
        if meta == nil {
            let tags = await TagReader.meta(for: url)
            let wanted = MusicText.clean(tags.title).lowercased()
            let term = MusicText.clean([tags.artist, tags.title].compactMap { $0 }.joined(separator: " "))
            if !term.isEmpty, !wanted.isEmpty,
               let items = try? await ITunesCatalog.search(term, entity: "song", limit: 5),
               let item = items.first(where: { MusicText.clean($0.trackName ?? "").lowercased() == wanted }) {
                var found = item.trackMeta()
                if found.title.isEmpty { found.title = tags.title }
                details = found
                // Keep anything saved meanwhile, filling only the gaps.
                let current = metadata[key(for: url)]
                found.artist = current?.artist ?? found.artist
                found.album = current?.album ?? found.album
                setMeta(found, for: url)
            }
        }
        guard let artwork = details?.artworkURL, !artwork.isFileURL else { return }
        let folder = url.deletingLastPathComponent()
        // Loose songs share the top folder; a cover there would show for all.
        guard folder.standardizedFileURL.path != root.standardizedFileURL.path else { return }
        let images = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }
        guard images.isEmpty,
              let (data, response) = try? await URLSession.shared.data(from: artwork),
              (response as? HTTPURLResponse)?.statusCode == 200, UIImage(data: data) != nil else { return }
        try? data.write(to: folder.appendingPathComponent("cover.jpg"), options: .atomic)
    }

    // MARK: Playlist covers

    private var coversFolder: URL { root.appendingPathComponent(".covers", isDirectory: true) }

    func coverURL(for playlist: Playlist) -> URL? {
        guard let name = playlist.cover else { return nil }
        let url = coversFolder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Sets a playlist's cover from image data, or removes it with nil.
    func setCover(_ data: Data?, for id: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        if let old = playlists[index].cover { try? FileManager.default.removeItem(at: coversFolder.appendingPathComponent(old)) }
        playlists[index].cover = nil
        if let data, let image = UIImage(data: data) {
            try? FileManager.default.createDirectory(at: coversFolder, withIntermediateDirectories: true)
            let name = "playlist-" + UUID().uuidString + ".jpg"
            let square = Self.square(image, side: 1000)
            if let jpeg = square.jpegData(compressionQuality: 0.88),
               (try? jpeg.write(to: coversFolder.appendingPathComponent(name), options: .atomic)) != nil {
                playlists[index].cover = name
            }
        }
        savePlaylists()
    }

    /// A cover drawn from the playlist's name on a gradient of the accent colour.
    func generateCover(for id: UUID) {
        guard let playlist = playlists.first(where: { $0.id == id }) else { return }
        let side: CGFloat = 1000
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        Appearance.shared.accentUIColor.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        // A different but related shade for each playlist.
        let shift = CGFloat(abs(playlist.id.hashValue % 100)) / 400
        let top = UIColor(hue: (hue + shift).truncatingRemainder(dividingBy: 1), saturation: max(0.45, saturation),
                          brightness: max(0.7, brightness), alpha: 1)
        let bottom = UIColor(hue: (hue + shift + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.8,
                             brightness: 0.25, alpha: 1)
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
            let colours = [top.cgColor, bottom.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colours, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
            }
            let style = NSMutableParagraphStyle()
            style.alignment = .left
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 120, weight: .heavy),
                .foregroundColor: UIColor.white,
                .paragraphStyle: style
            ]
            let text = playlist.name as NSString
            text.draw(with: CGRect(x: 70, y: side - 470, width: side - 140, height: 400),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes, context: nil)
        }
        setCover(image.jpegData(compressionQuality: 0.9), for: id)
    }

    private static func square(_ image: UIImage, side: CGFloat) -> UIImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let scale = max(side / size.width, side / size.height)
        let drawn = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2,
                                  width: drawn.width, height: drawn.height))
        }
    }

    // MARK: Importing playlists

    /// The song a line such as "Artist - Title", "Title by Artist" or a
    /// file path names, if it is in the library.
    func match(_ line: String) -> Track? {
        let raw = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let stem = (raw.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
        let text = SlskAudio.extensions.contains((stem as NSString).pathExtension.lowercased())
            ? (stem as NSString).deletingPathExtension : raw
        func fold(_ value: String) -> String { MusicText.clean(value).lowercased() }
        var pairs: [(artist: String?, title: String)] = []
        for separator in [" - ", " – ", " — "] where text.contains(separator) {
            let parts = text.components(separatedBy: separator)
            if parts.count >= 2 {
                pairs.append((parts[0], parts.dropFirst().joined(separator: separator)))
                pairs.append((parts.last, parts.dropLast().joined(separator: separator)))
            }
        }
        if let range = text.range(of: " by ", options: .caseInsensitive) {
            pairs.append((String(text[range.upperBound...]), String(text[..<range.lowerBound])))
        }
        pairs.append((nil, text))
        let rows = tracks.map { track in
            (track: track, title: fold(title(of: track)), artist: fold(meta(for: track)?.artist ?? ""), file: fold(track.title))
        }
        func artistFits(_ wanted: String, _ found: String) -> Bool {
            wanted.isEmpty || found.isEmpty || found == wanted || found.contains(wanted) || wanted.contains(found)
        }
        // Exact titles first, then titles that contain each other (only
        // when both sides name the artist, to avoid wrong guesses).
        for pair in pairs {
            let title = fold(pair.title)
            let artist = pair.artist.map(fold) ?? ""
            guard !title.isEmpty else { continue }
            if let hit = rows.first(where: { $0.title == title && artistFits(artist, $0.artist) }) { return hit.track }
        }
        for pair in pairs {
            let title = fold(pair.title)
            let artist = pair.artist.map(fold) ?? ""
            guard title.count > 3, !artist.isEmpty else { continue }
            if let hit = rows.first(where: { row in
                row.title.count > 3 && !row.artist.isEmpty && artistFits(artist, row.artist)
                    && (row.title.contains(title) || title.contains(row.title))
            }) { return hit.track }
        }
        // A file name that matches one in the library.
        let file = fold(text)
        return rows.first { $0.file == file }?.track
    }

    // MARK: Backup

    /// Settings saved with a backup (everything except sign-in details).
    private static let backupPrefixes = ["mix.", "appearance.", "effects.", "autoeq.", "eq.", "music.", "search.",
                                         "lyrics.", "cues.", "addons.", "dock."]

    private struct Backup: Codable {
        var version = 1
        var created = Date()
        var playlists: [Playlist]
        var rules: [RulePlaylist]
        var metadata: [String: TrackMeta]
        var plays: [String: PlayStat]
        var history: [ListenEvent]
        var favourites: [String]
        var snoozed: [String: Double]
        var hidden: [String]
        var settings: Data?
    }

    /// Everything you made in Playbox, as one file: playlists, smart
    /// playlists, details, stars, snoozes, play counts and settings.
    func backupData() -> Data? {
        let defaults = UserDefaults.standard.dictionaryRepresentation().filter { key, _ in
            Self.backupPrefixes.contains { key.hasPrefix($0) }
        }
        let settings = try? PropertyListSerialization.data(fromPropertyList: defaults, format: .binary, options: 0)
        let backup = Backup(playlists: playlists, rules: rulePlaylists, metadata: metadata, plays: plays,
                            history: history, favourites: Array(favourites), snoozed: snoozed,
                            hidden: Array(hidden), settings: settings)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(backup)
    }

    /// Puts a backup back. Playlists and details are merged with what is
    /// here; settings take effect the next time the app opens.
    @discardableResult
    func restore(from data: Data) -> Bool {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let backup = try? decoder.decode(Backup.self, from: data) else { return false }
        var mergedPlaylists = playlists
        for playlist in backup.playlists where !mergedPlaylists.contains(where: { $0.id == playlist.id }) {
            var copy = playlist
            if let cover = copy.cover, !FileManager.default.fileExists(atPath: coversFolder.appendingPathComponent(cover).path) {
                copy.cover = nil
            }
            mergedPlaylists.append(copy)
        }
        playlists = mergedPlaylists
        savePlaylists()
        for rules in backup.rules where !rulePlaylists.contains(where: { $0.id == rules.id }) {
            rulePlaylists.append(rules)
        }
        saveRules()
        metadata = metadata.merging(backup.metadata) { current, _ in current }
        saveNow()
        for (key, stat) in backup.plays {
            let current = plays[key]
            if current == nil || (current?.count ?? 0) < stat.count { plays[key] = stat }
        }
        let known = Set(history.map { "\($0.key)|\($0.at)" })
        history = (history + backup.history.filter { !known.contains("\($0.key)|\($0.at)") }).sorted { $0.at < $1.at }
        let snapshotPlays = plays, playsFile = playsURL, events = history, historyFile = historyURL
        disk.async {
            if let data = try? JSONEncoder().encode(snapshotPlays) { try? data.write(to: playsFile, options: .atomic) }
            if let data = try? JSONEncoder().encode(events) { try? data.write(to: historyFile, options: .atomic) }
        }
        favourites.formUnion(backup.favourites)
        UserDefaults.standard.set(Array(favourites), forKey: "music.favourites")
        snoozed.merge(backup.snoozed) { current, _ in current }
        UserDefaults.standard.set(snoozed, forKey: "music.snoozed")
        hidden.formUnion(backup.hidden)
        UserDefaults.standard.set(Array(hidden), forKey: "music.hidden")
        if let settings = backup.settings,
           let values = try? PropertyListSerialization.propertyList(from: settings, format: nil) as? [String: Any] {
            // Library lists merged above are not overwritten by older copies.
            let skip: Set<String> = ["music.favourites", "music.snoozed", "music.hidden"]
            for (key, value) in values where !skip.contains(key) { UserDefaults.standard.set(value, forKey: key) }
        }
        return true
    }

    // MARK: Rule playlists

    func playStat(for track: Track) -> PlayStat? { plays[key(for: track.url)] }

    func saveRulePlaylist(_ playlist: RulePlaylist) {
        if let index = rulePlaylists.firstIndex(where: { $0.id == playlist.id }) {
            rulePlaylists[index] = playlist
        } else {
            rulePlaylists.insert(playlist, at: 0)
        }
        saveRules()
    }

    func deleteRulePlaylist(_ id: UUID) {
        rulePlaylists.removeAll { $0.id == id }
        saveRules()
    }

    private func saveRules() {
        let snapshot = rulePlaylists, url = rulesURL
        disk.async {
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
    }

    /// The facts rules look at, for one song (tempo, key and genre are
    /// read only when a rule needs them).
    func ruleFacts(for track: Track, needsAnalysis: Bool, needsGenre: Bool) async -> RuleFacts {
        let details = meta(for: track)
        let stat = plays[key(for: track.url)]
        var facts = RuleFacts(title: title(of: track), artist: details?.artist ?? "", album: details?.album ?? "",
                              folder: track.folder, format: track.fileExtension, starred: isFavourite(track),
                              plays: stat?.count ?? 0, lastPlayed: stat.map { Date(timeIntervalSince1970: $0.last) },
                              added: track.addedAt)
        if needsAnalysis, let analysis = await TrackAnalyzer.shared.stored(for: track.url) {
            facts.bpm = analysis.bpm
            facts.key = analysis.key?.camelot
        }
        if needsGenre {
            let genre = await GenreResolver.shared.genre(for: track.url, artist: details?.artist, title: details?.title)
            if genre != .unknown { facts.genre = genre.name }
        }
        return facts
    }

    /// The playlist's songs, every rule checked (tempo and key use songs
    /// already measured).
    func ruleTracks(_ playlist: RulePlaylist) async -> [Track] {
        let needsAnalysis = playlist.rules.contains { $0.field == .bpm || $0.field == .key }
        let needsGenre = playlist.rules.contains { $0.field == .genre }
        var matched: [(Track, RuleFacts)] = []
        for track in tracks where !isSkipped(track) {
            if Task.isCancelled { return [] }
            let facts = await ruleFacts(for: track, needsAnalysis: needsAnalysis, needsGenre: needsGenre)
            if playlist.matches(facts) { matched.append((track, facts)) }
        }
        return playlist.ordered(matched)
    }

    /// The same without tempo, key and genre rules, for counts and covers.
    func quickTracks(for playlist: RulePlaylist) -> [Track] {
        // With "any rule" and a slow rule, a quick count would be wrong.
        if !playlist.matchAll, playlist.rules.contains(where: { $0.field.isSlow }) { return [] }
        let quick = playlist.withoutSlowRules
        let matched = tracks.filter { !isSkipped($0) }.compactMap { track -> (Track, RuleFacts)? in
            let details = meta(for: track)
            let stat = plays[key(for: track.url)]
            let facts = RuleFacts(title: title(of: track), artist: details?.artist ?? "", album: details?.album ?? "",
                                  folder: track.folder, format: track.fileExtension, starred: isFavourite(track),
                                  plays: stat?.count ?? 0, lastPlayed: stat.map { Date(timeIntervalSince1970: $0.last) },
                                  added: track.addedAt)
            return quick.matches(facts) ? (track, facts) : nil
        }
        return quick.ordered(matched)
    }

    // MARK: Editing details

    /// Changes the saved title, artist, album or cover of songs. Empty
    /// fields are left as they are.
    func editDetails(of songs: [Track], title: String?, artist: String?, album: String?, cover: Data?) async {
        var coverURL: URL?
        if let cover {
            let folder = root.appendingPathComponent(".covers", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(UUID().uuidString + ".jpg")
            let data = UIImage(data: cover)?.jpegData(compressionQuality: 0.9) ?? cover
            if (try? data.write(to: file, options: .atomic)) != nil { coverURL = file }
        }
        var next = metadata
        for song in songs {
            let id = key(for: song.url)
            var meta = next[id] ?? TrackMeta(title: song.title)
            if let title, !title.isEmpty { meta.title = title }
            if let artist { meta.artist = artist.isEmpty ? nil : artist }
            if let album { meta.album = album.isEmpty ? nil : album }
            if let coverURL { meta.artworkURL = coverURL }
            next[id] = meta
        }
        metadata = next
        saveNow()
        if coverURL != nil {
            for song in songs { await ArtworkResolver.shared.forget(song) }
        }
    }

    // MARK: Folders

    /// Folders directly inside a folder of the Music folder ("" is the top).
    func subfolders(of path: String) -> [(name: String, path: String, count: Int)] {
        if let known = folderIndex[path] { return known }
        let built = buildSubfolders(of: path)
        folderIndex[path] = built
        return built
    }

    private func buildSubfolders(of path: String) -> [(name: String, path: String, count: Int)] {
        let prefix = path.isEmpty ? "" : path + "/"
        var counts: [String: Int] = [:]
        for track in tracks {
            let id = key(for: track.url)
            guard id.hasPrefix(prefix) else { continue }
            let rest = id.dropFirst(prefix.count)
            guard let slash = rest.firstIndex(of: "/") else { continue }
            counts[String(rest[..<slash]), default: 0] += 1
        }
        return counts.map { (name: $0.key, path: prefix + $0.key, count: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Songs in a folder; `deep` includes its subfolders.
    func tracks(inFolder path: String, deep: Bool) -> [Track] {
        let prefix = path.isEmpty ? "" : path + "/"
        return tracks.filter { track in
            let id = key(for: track.url)
            guard id.hasPrefix(prefix) else { return false }
            return deep || !id.dropFirst(prefix.count).contains("/")
        }
        .sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
    }

    // MARK: Duplicates

    /// Songs downloaded more than once (same title and artist), best copy first.
    func duplicates() async -> [[DuplicateCopy]] {
        var groups: [String: [Track]] = [:]
        for track in tracks {
            let details = meta(for: track)
            let name = MusicText.clean(details?.title ?? track.title).lowercased()
            guard !name.isEmpty else { continue }
            let artist = MusicText.clean(details?.artist ?? "").lowercased()
            groups[artist + "|" + name, default: []].append(track)
        }
        var result: [[DuplicateCopy]] = []
        for (_, songs) in groups where songs.count > 1 {
            var copies: [DuplicateCopy] = []
            for song in songs {
                let bytes = (try? song.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let seconds = await TrackAnalyzer.shared.duration(for: song.url) ?? 0
                copies.append(DuplicateCopy(track: song, bytes: bytes, seconds: seconds))
            }
            result.append(copies.sorted { $0.score > $1.score })
        }
        return result.sorted { (title(of: $0[0].track)) < (title(of: $1[0].track)) }
    }

    // MARK: Search

    /// Songs whose title, artist or album contain the words, then songs
    /// whose saved lyrics do. The matching runs off the main thread.
    func search(_ needle: String) async -> [LibraryHit] {
        let rows = tracks.map { track -> (track: Track, text: String, lyricsKey: String) in
            let details = self.meta(for: track)
            return (track, title(of: track) + "\n" + subtitle(of: track),
                    LyricsService.key(title: details?.title ?? MusicText.clean(track.title), artist: details?.artist))
        }
        // Lyrics are only searched for real phrases, not one or two letters.
        let lyrics = needle.count >= 3 ? await LyricsService.shared.savedTexts() : [:]
        return await Task.detached(priority: .userInitiated) {
            var named: [LibraryHit] = []
            var sung: [LibraryHit] = []
            for row in rows {
                if row.text.localizedCaseInsensitiveContains(needle) {
                    named.append(LibraryHit(track: row.track, lyric: nil))
                } else if let text = lyrics[row.lyricsKey], text.localizedCaseInsensitiveContains(needle) {
                    let line = text.split(separator: "\n").first { $0.localizedCaseInsensitiveContains(needle) }
                    sung.append(LibraryHit(track: row.track, lyric: line.map(String.init)))
                }
            }
            return named + sung
        }.value
    }
}
/// Stores the Soulseek password in the Keychain rather than UserDefaults.
enum CredentialStore {
    private static let service = "com.playboxapp.music.soulseek"

    static func password(for account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func setPassword(_ password: String, for account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(password.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }
}
