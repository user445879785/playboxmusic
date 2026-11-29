import AppIntents
import Combine
import Foundation

/// Connects the player, library and Soulseek client. Done once at launch
/// (not when the window appears), so Siri and controls that start the app
/// in the background find everything ready.
@MainActor
enum PlayboxWiring {
    private static var done = false
    private static var watchers: Set<AnyCancellable> = []

    static func connect() {
        guard !done else { return }
        done = true
        let client = SoulseekClient.shared
        let library = MusicLibrary.shared
        let player = MusicPlayer.shared
        // Siri learns playlist names ("Play Gym in Playbox") as they change.
        library.$playlists.combineLatest(library.$rulePlaylists)
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { _ in PlayboxShortcuts.updateAppShortcutParameters() }
            .store(in: &watchers)
        player.metaProvider = { [library] track in library.meta(for: track) }
        player.similarProvider = { [library] track, played in library.similar(to: track, excluding: played) }
        player.skipProvider = { [library] track in library.isSkipped(track) }
        player.playedProvider = { [library] track in library.recordPlay(track) }
        player.onRecordingSaved = { [library] _ in Task { await library.refresh() } }
        client.onDownloadFinished = { [library, player] url, play, meta in
            if let meta { library.setMeta(meta, for: url) }
            Task { await library.autoTag(url, meta: meta) }
            Task {
                await library.refresh()
                guard play else { return }
                let tracks = library.tracks
                if let start = tracks.firstIndex(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
                    player.play(tracks, startAt: start)
                } else {
                    player.play([library.track(for: url)], startAt: 0)
                }
            }
        }
    }
}
