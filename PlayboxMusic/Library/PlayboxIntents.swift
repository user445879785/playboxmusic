import AppIntents
import Foundation

// Siri and Shortcuts: "Play Gym in Playbox", "Shuffle my music in Playbox",
// "Start Daft Punk radio in Playbox", "Find this song in Playbox".

/// A playlist, smart playlist or built-in list, for Siri and Shortcuts.
struct PlaylistEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist"
    static var defaultQuery = PlaylistQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    @MainActor
    static func all() -> [PlaylistEntity] {
        let library = MusicLibrary.shared
        var found = [PlaylistEntity(id: "all", name: "All Songs"), PlaylistEntity(id: "starred", name: "Starred")]
        found += library.playlists.map { PlaylistEntity(id: $0.id.uuidString, name: $0.name) }
        found += library.rulePlaylists.map { PlaylistEntity(id: "rules." + $0.id.uuidString, name: $0.name) }
        found += SmartPlaylist.allCases.map { PlaylistEntity(id: "smart." + $0.rawValue, name: $0.name) }
        return found
    }

    @MainActor
    func tracks() async -> [Track] {
        let library = MusicLibrary.shared
        if id == "all" { return library.tracks }
        if id == "starred" { return library.favouriteTracks }
        if id.hasPrefix("smart."), let kind = SmartPlaylist(rawValue: String(id.dropFirst(6))) {
            return library.tracks(in: kind)
        }
        if id.hasPrefix("rules."), let uuid = UUID(uuidString: String(id.dropFirst(6))),
           let playlist = library.rulePlaylists.first(where: { $0.id == uuid }) {
            return await library.ruleTracks(playlist)
        }
        if let uuid = UUID(uuidString: id), let playlist = library.playlists.first(where: { $0.id == uuid }) {
            return library.tracks(in: playlist)
        }
        return []
    }
}

struct PlaylistQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [PlaylistEntity] {
        PlaylistEntity.all().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [PlaylistEntity] {
        PlaylistEntity.all().filter { $0.name.localizedCaseInsensitiveContains(string) }
    }

    @MainActor
    func suggestedEntities() async throws -> [PlaylistEntity] {
        PlaylistEntity.all()
    }
}

struct PlayPlaylistIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play Playlist"
    static var description = IntentDescription("Plays one of your Playbox playlists.")

    @Parameter(title: "Playlist") var playlist: PlaylistEntity
    @Parameter(title: "Shuffle", default: false) var shuffle: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let tracks = await playlist.tracks()
        guard !tracks.isEmpty else { return .result(dialog: "\(playlist.name) has no songs yet.") }
        if shuffle { MusicPlayer.shared.playShuffled(tracks) } else { MusicPlayer.shared.play(tracks, startAt: 0) }
        return .result(dialog: "Playing \(playlist.name).")
    }
}

struct ShuffleLibraryIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Shuffle My Music"
    static var description = IntentDescription("Shuffles every song in your Playbox library.")

    @MainActor
    func perform() async throws -> some IntentResult {
        MusicPlayer.shared.playShuffled(MusicLibrary.shared.tracks)
        return .result()
    }
}

struct PlayPauseIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or Pause"
    static var description = IntentDescription("Pauses Playbox, or carries on playing.")

    @MainActor
    func perform() async throws -> some IntentResult {
        let player = MusicPlayer.shared
        if player.current == nil {
            player.playShuffled(MusicLibrary.shared.tracks)
        } else {
            player.togglePlayback()
        }
        return .result()
    }
}

struct NextSongIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Next Song"
    static var description = IntentDescription("Skips to the next song in Playbox.")

    @MainActor
    func perform() async throws -> some IntentResult {
        MusicPlayer.shared.next()
        return .result()
    }
}

struct ArtistRadioIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Start Artist Radio"
    static var description = IntentDescription("Plays an artist with similar songs from your library.")

    @Parameter(title: "Artist") var artist: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let library = MusicLibrary.shared
        let known = library.artists().first { $0.name.localizedCaseInsensitiveContains(artist) }?.name
        let radio = await library.radio(artist: known ?? artist, seed: nil)
        guard !radio.isEmpty else { return .result(dialog: "There are no songs by \(artist) in your library.") }
        MusicPlayer.shared.play(radio, startAt: 0)
        return .result(dialog: "Playing \(known ?? artist) radio.")
    }
}

/// Also shows in the share sheet through Shortcuts: share a song link
/// from Spotify, YouTube or Apple Music and Playbox searches for it.
struct FindSongIntent: AppIntent {
    static var title: LocalizedStringResource = "Find Song in Playbox"
    static var description = IntentDescription("Searches Playbox for a song from a link or its name.")
    static var openAppWhenRun = true

    @Parameter(title: "Song or Link") var text: String

    @MainActor
    func perform() async throws -> some IntentResult {
        await AppRouter.shared.find(text: text)
        return .result()
    }
}

struct PlayboxShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayPlaylistIntent(),
                    phrases: ["Play \(\.$playlist) in \(.applicationName)", "Play my \(\.$playlist) playlist in \(.applicationName)"],
                    shortTitle: "Play Playlist", systemImageName: "music.note.list")
        AppShortcut(intent: ShuffleLibraryIntent(),
                    phrases: ["Shuffle my music in \(.applicationName)", "Shuffle \(.applicationName)"],
                    shortTitle: "Shuffle My Music", systemImageName: "shuffle")
        AppShortcut(intent: PlayPauseIntent(),
                    phrases: ["Pause \(.applicationName)", "Resume \(.applicationName)"],
                    shortTitle: "Play or Pause", systemImageName: "playpause.fill")
        AppShortcut(intent: NextSongIntent(),
                    phrases: ["Next song in \(.applicationName)", "Skip this song in \(.applicationName)"],
                    shortTitle: "Next Song", systemImageName: "forward.fill")
        AppShortcut(intent: ArtistRadioIntent(),
                    phrases: ["Start artist radio in \(.applicationName)"],
                    shortTitle: "Artist Radio", systemImageName: "dot.radiowaves.left.and.right")
        AppShortcut(intent: FindSongIntent(),
                    phrases: ["Find a song in \(.applicationName)"],
                    shortTitle: "Find Song", systemImageName: "magnifyingglass")
    }
}
