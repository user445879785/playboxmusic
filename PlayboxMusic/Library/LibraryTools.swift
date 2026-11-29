import Foundation

// MARK: - Rule playlists

/// What a rule playlist knows about one song.
struct RuleFacts {
    var title: String
    var artist: String
    var album: String
    var folder: String
    var format: String
    var starred: Bool
    var plays: Int
    var lastPlayed: Date?
    var added: Date
    var genre: String?
    var bpm: Double?
    /// Camelot key, such as "8A".
    var key: String?
}

/// One condition, such as "Artist contains Daft" or "BPM at least 120".
struct PlaylistRule: Codable, Hashable, Identifiable {
    enum Field: String, Codable, CaseIterable, Identifiable {
        case title = "Title", artist = "Artist", album = "Album", genre = "Genre", folder = "Folder"
        case format = "Format", bpm = "BPM", key = "Key", plays = "Plays", starred = "Starred"
        case addedDays = "Added in last (days)", notPlayedDays = "Not played for (days)"
        var id: String { rawValue }

        var isText: Bool { [.title, .artist, .album, .genre, .folder, .format, .key].contains(self) }
        var isFlag: Bool { self == .starred }
        /// Needs a measured song or a lookup.
        var isSlow: Bool { self == .bpm || self == .key || self == .genre }

        var operators: [Operator] {
            if isFlag { return [.isTrue, .isFalse] }
            if isText { return [.contains, .doesNotContain, .is, .isNot] }
            if self == .addedDays || self == .notPlayedDays { return [.atMost] }
            return [.atLeast, .atMost, .is]
        }
    }

    enum Operator: String, Codable, CaseIterable, Identifiable {
        case contains = "contains", doesNotContain = "doesn't contain", `is` = "is", isNot = "is not"
        case atLeast = "at least", atMost = "at most"
        case isTrue = "yes", isFalse = "no"
        var id: String { rawValue }
    }

    var id = UUID()
    var field: Field = .artist
    var op: Operator = .contains
    var value = ""

    func matches(_ facts: RuleFacts) -> Bool {
        switch field {
        case .title: return text(facts.title)
        case .artist: return text(facts.artist)
        case .album: return text(facts.album)
        case .genre: return text(facts.genre ?? "")
        case .folder: return text(facts.folder)
        case .format: return text(facts.format)
        case .key: return text(facts.key ?? "")
        case .bpm:
            guard let bpm = facts.bpm else { return false }
            return number(bpm)
        case .plays: return number(Double(facts.plays))
        case .starred: return op == .isTrue ? facts.starred : !facts.starred
        case .addedDays:
            guard let days = Double(value) else { return true }
            return facts.added >= Date().addingTimeInterval(-days * 86_400)
        case .notPlayedDays:
            guard let days = Double(value) else { return true }
            guard let last = facts.lastPlayed else { return true }
            return last <= Date().addingTimeInterval(-days * 86_400)
        }
    }

    private func text(_ field: String) -> Bool {
        let needle = value.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        switch op {
        case .contains: return field.localizedCaseInsensitiveContains(needle)
        case .doesNotContain: return !field.localizedCaseInsensitiveContains(needle)
        case .is: return field.caseInsensitiveCompare(needle) == .orderedSame
        case .isNot: return field.caseInsensitiveCompare(needle) != .orderedSame
        default: return true
        }
    }

    private func number(_ field: Double) -> Bool {
        guard let wanted = Double(value.replacingOccurrences(of: ",", with: ".")) else { return true }
        switch op {
        case .atLeast: return field >= wanted
        case .atMost: return field <= wanted
        case .is: return abs(field - wanted) < 0.5
        default: return true
        }
    }
}

/// A playlist that fills itself from rules and keeps up as your library changes.
struct RulePlaylist: Codable, Hashable, Identifiable {
    enum Order: String, Codable, CaseIterable, Identifiable {
        case recentlyAdded = "Recently added", mostPlayed = "Most played", title = "Title"
        case tempo = "Tempo", random = "Random"
        var id: String { rawValue }
    }

    var id = UUID()
    var name = "Smart Playlist"
    var rules: [PlaylistRule] = [PlaylistRule()]
    /// All rules must match (true) or any one (false).
    var matchAll = true
    var order: Order = .recentlyAdded
    /// At most this many songs; nil for no limit.
    var limit: Int?

    func matches(_ facts: RuleFacts) -> Bool {
        guard !rules.isEmpty else { return true }
        return matchAll ? rules.allSatisfy { $0.matches(facts) } : rules.contains { $0.matches(facts) }
    }

    /// Without the rules that need measuring or a lookup (tempo, key, genre).
    var withoutSlowRules: RulePlaylist {
        var copy = self
        copy.rules = rules.filter { !$0.field.isSlow }
        return copy
    }

    func ordered(_ songs: [(Track, RuleFacts)]) -> [Track] {
        let sorted: [(Track, RuleFacts)]
        switch order {
        case .recentlyAdded: sorted = songs.sorted { $0.1.added > $1.1.added }
        case .mostPlayed: sorted = songs.sorted { $0.1.plays > $1.1.plays }
        case .title: sorted = songs.sorted { $0.1.title.localizedCaseInsensitiveCompare($1.1.title) == .orderedAscending }
        case .tempo: sorted = songs.sorted { ($0.1.bpm ?? .infinity) < ($1.1.bpm ?? .infinity) }
        case .random: sorted = songs.shuffled()
        }
        let tracks = sorted.map(\.0)
        if let limit, limit > 0 { return Array(tracks.prefix(limit)) }
        return tracks
    }
}

// MARK: - Duplicates

/// One copy of a song that is in the library more than once.
struct DuplicateCopy: Identifiable {
    let track: Track
    let bytes: Int
    let seconds: Double
    var id: URL { track.url }

    var isLossless: Bool {
        ["FLAC", "ALAC", "WAV", "AIF", "AIFF", "APE", "WV"].contains(track.fileExtension)
    }

    /// Roughly the bit rate in kbps, from size and length.
    var kbps: Int? {
        guard seconds > 1, bytes > 0 else { return nil }
        return (Double(bytes) * 8 / seconds / 1000).safeInt
    }

    /// Higher is better: lossless first, then the higher bit rate.
    var score: Double {
        (isLossless ? 100_000 : 0) + Double(kbps ?? 0) + Double(bytes) / 1e9
    }
}
