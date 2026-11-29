import SwiftUI

@main
struct PlayboxMusicApp: App {
    // Shared, so Siri, Shortcuts and controls reach the same player.
    @StateObject private var client = SoulseekClient.shared
    @StateObject private var library = MusicLibrary.shared
    @StateObject private var player = MusicPlayer.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        CrashLog.install()
        MainActor.assumeIsolated { PlayboxWiring.connect() }
    }

    var body: some Scene {
        WindowGroup {
            MusicContentView(client: client, library: library, player: player)
                .environmentObject(client)
                .environmentObject(client.checks)
                .environmentObject(client.badge)
                .environment(\.soulseek, client)
                .environmentObject(library)
                .environmentObject(player)
        }
        .onChange(of: scenePhase) { _, phase in CrashLog.phase(phase) }
    }
}
