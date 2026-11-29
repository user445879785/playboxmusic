import Foundation

/// A mix made from your library for today.
struct DailyMix: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let tracks: [Track]
}

/// A random order that stays the same all day, so mixes don't reshuffle
/// each time the page opens.
struct DayRandom: RandomNumberGenerator {
    private var state: UInt64

    init(salt: String = "") {
        let day = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
        state = UInt64(truncatingIfNeeded: day) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(truncatingIfNeeded: salt.hashValue)
        if state == 0 { state = 0x1234_5678 }
    }

    mutating func next() -> UInt64 {
        // xorshift64*
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        return state &* 2_685_821_657_736_338_717
    }
}

/// Listening totals for a period.
struct ListeningStats {
    var plays = 0
    var seconds: Double = 0
    var topSongs: [(track: Track, plays: Int)] = []
    var topArtists: [(name: String, plays: Int, seconds: Double)] = []
    var busiestDay: (date: Date, seconds: Double)?
    var distinctSongs = 0

    var minutes: Int { (seconds / 60).safeInt }
}

enum StatsPeriod: String, CaseIterable, Identifiable {
    case week = "Week", month = "Month", year = "Year", all = "All Time"
    var id: String { rawValue }

    var start: Date? {
        let calendar = Calendar.current
        switch self {
        case .week: return calendar.date(byAdding: .day, value: -7, to: Date())
        case .month: return calendar.date(byAdding: .month, value: -1, to: Date())
        case .year: return calendar.date(from: calendar.dateComponents([.year], from: Date()))
        case .all: return nil
        }
    }
}

extension MusicLibrary {
    // MARK: Daily mixes

    /// Up to six mixes for today: one per genre or mood you have plenty
    /// of, plus your favourites and songs you rarely play.
    func dailyMixes() async -> [DailyMix] {
        let pool = tracks.filter { !isSkipped($0) }
        guard pool.count >= 8 else { return [] }
        var byGenre: [String: [Track]] = [:]
        var byMood: [String: [Track]] = [:]
        // Only what is already known: no tag reading or lookups here.
        for track in pool.prefix(3000) {
            if let genre = await GenreResolver.shared.remembered(track.url), genre != .unknown {
                byGenre[genre.name, default: []].append(track)
            }
            if let bpm = await TrackAnalyzer.shared.stored(for: track.url)?.bpm {
                byMood[bpm < 98 ? "Chill" : bpm < 124 ? "Upbeat" : "Energetic", default: []].append(track)
            }
        }
        var mixes: [DailyMix] = []
        var random = DayRandom(salt: "mix")
        func make(_ id: String, _ title: String, _ subtitle: String, _ symbol: String, _ songs: [Track]) {
            guard songs.count >= 6 else { return }
            // Played and starred songs lead; the rest of the day's pick follows.
            let loved = songs.filter { isFavourite($0) || (playStat(for: $0)?.count ?? 0) >= 2 }.shuffled(using: &random)
            let rest = songs.filter { !loved.contains($0) }.shuffled(using: &random)
            var picked: [Track] = []
            var a = loved.makeIterator(), b = rest.makeIterator()
            while picked.count < 40, let next = picked.count % 3 == 2 ? (b.next() ?? a.next()) : (a.next() ?? b.next()) {
                picked.append(next)
            }
            mixes.append(DailyMix(id: id, title: title, subtitle: subtitle, symbol: symbol, tracks: picked))
        }
        for (genre, songs) in byGenre.sorted(by: { $0.value.count > $1.value.count }).prefix(3) {
            make("genre." + genre, "\(genre) Mix", artistsLine(songs), "music.note", songs)
        }
        for (mood, songs) in byMood.sorted(by: { $0.value.count > $1.value.count }).prefix(2) {
            let symbol = mood == "Chill" ? "leaf.fill" : mood == "Upbeat" ? "sun.max.fill" : "bolt.fill"
            make("mood." + mood, "\(mood) Mix", artistsLine(songs), symbol, songs)
        }
        make("favourites", "Favourites Mix", "Your starred and most played songs", "star.fill",
             pool.filter { isFavourite($0) || (playStat(for: $0)?.count ?? 0) >= 3 })
        let rare = pool.filter { (playStat(for: $0)?.count ?? 0) == 0 }.shuffled(using: &random)
        if rare.count >= 6 {
            mixes.append(DailyMix(id: "discover", title: "Discover Your Library",
                                  subtitle: "Songs you haven't played yet", symbol: "sparkle.magnifyingglass",
                                  tracks: Array(rare.prefix(40))))
        }
        return Array(mixes.prefix(6))
    }

    private func artistsLine(_ songs: [Track]) -> String {
        var counts: [String: Int] = [:]
        for song in songs { if let artist = meta(for: song)?.artist { counts[artist, default: 0] += 1 } }
        let top = counts.sorted { $0.value > $1.value }.prefix(3).map(\.key)
        return top.isEmpty ? "\(songs.count) songs" : top.joined(separator: ", ") + " and more"
    }

    // MARK: Radio

    /// Endless-feeling radio from an artist or a song: about a third from
    /// the artist, the rest from the same genre and your favourites, never
    /// the same artist three times running. Autoplay carries on after.
    func radio(artist: String?, seed: Track?) async -> [Track] {
        let wanted = (artist ?? seed.flatMap { meta(for: $0)?.artist })?.lowercased()
        let pool = tracks.filter { !isSkipped($0) && $0 != seed }
        let theirs = pool.filter { wanted != nil && meta(for: $0)?.artist?.lowercased() == wanted }.shuffled()
        var genre: MusicGenre?
        if let seed { genre = await GenreResolver.shared.remembered(seed.url) }
        if genre == nil, let first = theirs.first { genre = await GenreResolver.shared.remembered(first.url) }
        var alike: [Track] = []
        if let genre, genre != .unknown {
            for track in pool where !theirs.contains(track) {
                if await GenreResolver.shared.remembered(track.url) == genre { alike.append(track) }
            }
        }
        let others = pool.filter { !theirs.contains($0) && !alike.contains($0) && isFavourite($0) }.shuffled()
        var a = theirs.makeIterator(), b = (alike.shuffled() + others).makeIterator()
        var queue: [Track] = seed.map { [$0] } ?? []
        while queue.count < 60 {
            let fromArtist = queue.count % 3 == 0
            guard let next = fromArtist ? (a.next() ?? b.next()) : (b.next() ?? a.next()) else { break }
            queue.append(next)
        }
        return queue
    }

    // MARK: Stats

    func stats(for period: StatsPeriod) -> ListeningStats {
        let since = period.start?.timeIntervalSince1970 ?? 0
        let events = history.filter { $0.at >= since }
        var stats = ListeningStats()
        stats.plays = events.count
        stats.seconds = events.reduce(0) { $0 + $1.seconds }
        var songCounts: [String: Int] = [:]
        var artistTotals: [String: (Int, Double)] = [:]
        var days: [Date: Double] = [:]
        let calendar = Calendar.current
        for event in events {
            songCounts[event.key, default: 0] += 1
            let artist = track(forKey: event.key).flatMap { meta(for: $0)?.artist } ?? ""
            if !artist.isEmpty {
                let total = artistTotals[artist] ?? (0, 0)
                artistTotals[artist] = (total.0 + 1, total.1 + event.seconds)
            }
            days[calendar.startOfDay(for: Date(timeIntervalSince1970: event.at)), default: 0] += event.seconds
        }
        stats.distinctSongs = songCounts.count
        stats.topSongs = songCounts.sorted { $0.value > $1.value }
            .compactMap { entry -> (track: Track, plays: Int)? in
                track(forKey: entry.key).map { (track: $0, plays: entry.value) }
            }
            .prefix(10)
            .map { $0 }
        stats.topArtists = artistTotals.sorted { $0.value.0 > $1.value.0 }
            .prefix(5)
            .map { (name: $0.key, plays: $0.value.0, seconds: $0.value.1) }
        stats.busiestDay = days.max { $0.value < $1.value }.map { (date: $0.key, seconds: $0.value) }
        return stats
    }

    /// Songs you played most recently, newest first, each once.
    func recentlyPlayed(limit: Int = 12) -> [Track] {
        var seen = Set<String>()
        var result: [Track] = []
        for event in history.reversed() where seen.insert(event.key).inserted {
            if let track = track(forKey: event.key), !isSkipped(track) { result.append(track) }
            if result.count == limit { break }
        }
        return result
    }

    /// Artists you play most, for the radio row.
    func topArtists(limit: Int = 10) -> [(name: String, track: Track)] {
        if let artistRank { return Array(artistRank.prefix(limit)) }
        let ranked = rankArtists()
        artistRank = ranked
        return Array(ranked.prefix(limit))
    }

    private func rankArtists() -> [(name: String, track: Track)] {
        var counts: [String: (Int, Track)] = [:]
        for track in tracks {
            guard let artist = meta(for: track)?.artist, !artist.isEmpty else { continue }
            let weight = 1 + (playStat(for: track)?.count ?? 0) * 3 + (isFavourite(track) ? 5 : 0)
            let current = counts[artist] ?? (0, track)
            counts[artist] = (current.0 + weight, current.1)
        }
        return counts.sorted { $0.value.0 > $1.value.0 }.prefix(30).map { (name: $0.key, track: $0.value.1) }
    }
}
