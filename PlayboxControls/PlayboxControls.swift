import AppIntents
import SwiftUI
import WidgetKit

/// Control Center, Lock Screen and Action button controls (iOS 18).
@main
struct PlayboxControlsBundle: WidgetBundle {
    var body: some Widget {
        PlayPauseControl()
        MixControl()
        SearchControl()
    }
}

struct PlayPauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.playboxapp.music.controls.playpause") {
            ControlWidgetButton(action: ControlPlayPauseIntent()) {
                Label("Playbox", systemImage: "playpause.fill")
            }
        }
        .displayName("Play or Pause")
        .description("Plays or pauses Playbox Music.")
    }
}

struct MixControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.playboxapp.music.controls.mix") {
            ControlWidgetButton(action: ControlMixIntent()) {
                Label("Playbox Mix", systemImage: "sparkles")
            }
        }
        .displayName("Play a Mix")
        .description("Shuffles your favourites as a seamless mix.")
    }
}

struct SearchControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.playboxapp.music.controls.search") {
            ControlWidgetButton(action: ControlSearchIntent()) {
                Label("Search Playbox", systemImage: "magnifyingglass")
            }
        }
        .displayName("Search")
        .description("Opens Playbox Music on Search.")
    }
}
