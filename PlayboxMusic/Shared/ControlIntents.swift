import AppIntents
import Foundation

// Compiled into the app and the controls extension. Audio-playback and
// open-the-app intents run in the app's own process, so the extension's
// copies never do anything themselves.

struct ControlPlayPauseIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or Pause Playbox"
    static var description = IntentDescription("Plays or pauses Playbox Music.")

    func perform() async throws -> some IntentResult {
        #if !PLAYBOX_EXTENSION
        await MainActor.run {
            let player = MusicPlayer.shared
            if player.current == nil {
                player.playShuffled(MusicLibrary.shared.tracks)
            } else {
                player.togglePlayback()
            }
        }
        #endif
        return .result()
    }
}

struct ControlMixIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play a Playbox Mix"
    static var description = IntentDescription("Shuffles your favourites and most played songs as a mix.")

    func perform() async throws -> some IntentResult {
        #if !PLAYBOX_EXTENSION
        await MainActor.run {
            let library = MusicLibrary.shared
            let player = MusicPlayer.shared
            let loved = library.tracks.filter { library.isFavourite($0) || (library.playStat(for: $0)?.count ?? 0) >= 2 }
            player.mix.mode = .auto
            player.playShuffled(loved.count >= 5 ? loved : library.tracks)
        }
        #endif
        return .result()
    }
}

struct ControlSearchIntent: AppIntent {
    static var title: LocalizedStringResource = "Search Playbox"
    static var description = IntentDescription("Opens Playbox Music on Search.")
    static var openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        #if !PLAYBOX_EXTENSION
        await MainActor.run { AppRouter.shared.tab = "search" }
        #endif
        return .result()
    }
}
