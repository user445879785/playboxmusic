import SwiftUI

/// Now Playing › Cues & Loops: four hot cue pads, beat loops and the
/// mix recorder.
struct CuesView: View {
    @EnvironmentObject private var player: MusicPlayer
    @Environment(\.dismiss) private var dismiss

    private static let pads: [Color] = [
        Color(red: 1, green: 0.36, blue: 0.36), Color(red: 1, green: 0.72, blue: 0.2),
        Color(red: 0.3, green: 0.85, blue: 0.5), Color(red: 0.36, green: 0.66, blue: 1)
    ]

    private static let loops: [(String, Int)] = [("1 beat", 1), ("1 bar", 4), ("2 bars", 8), ("4 bars", 16), ("8 bars", 32)]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                              spacing: 10) {
                        ForEach(0..<4, id: \.self) { slot in pad(slot) }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Hot Cues")
                } footer: {
                    Text("Tap an empty pad to mark the playing moment, tap a set pad to jump there. Hold a pad to replace or clear it. Cues are kept for each song.")
                }

                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Self.loops, id: \.1) { item in
                                Button {
                                    if player.loopBeats == item.1 { player.exitLoop() } else { player.startLoop(beats: item.1) }
                                } label: {
                                    ChipLabel(title: item.0, symbol: "repeat", selected: player.loopBeats == item.1)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    if player.loop != nil {
                        Button("Exit Loop", role: .destructive) { player.exitLoop() }
                    }
                } header: {
                    Text("Loop")
                } footer: {
                    Text(player.usesFallbackPlayer
                         ? "Loops need a file the main player can read."
                         : "Repeats from the last beat, in time with the song. Blends into the next song wait until the loop ends.")
                }
                .disabled(player.usesFallbackPlayer || player.current == nil)
                .sensoryFeedback(.impact(weight: .medium), trigger: player.loopBeats)

                Section {
                    Button {
                        player.toggleRecording()
                    } label: {
                        HStack {
                            Image(systemName: player.isRecording ? "stop.circle.fill" : "record.circle")
                                .foregroundStyle(.red)
                                .font(.title2)
                            Text(player.isRecording ? "Stop Recording" : "Record Mix")
                            Spacer()
                            if let since = player.recordingSince {
                                TimelineView(.periodic(from: since, by: 1)) { context in
                                    Text(TrackFacts.format(context.date.timeIntervalSince(since)))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Record")
                } footer: {
                    Text("Records exactly what you hear, blends, EQ and effects included, into Library › Mix Recordings.")
                }
            }
            .navigationTitle("Cues & Loops")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func pad(_ slot: Int) -> some View {
        let colour = Self.pads[slot]
        let time = player.cues[safe: slot] ?? nil
        Button {
            if time == nil { player.setCue(slot) } else { player.jumpToCue(slot) }
        } label: {
            VStack(spacing: 4) {
                Text("Cue \(slot + 1)").font(.headline)
                Text(time.map(TrackFacts.format) ?? "Set")
                    .font(.caption.monospacedDigit())
                    .opacity(0.8)
            }
            .foregroundStyle(time == nil ? colour : .black)
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(time == nil ? colour.opacity(0.14) : colour,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(colour.opacity(0.6), lineWidth: time == nil ? 1 : 0))
        }
        .buttonStyle(PressScaleStyle())
        .disabled(player.current == nil)
        .contextMenu {
            if time != nil {
                Button { player.setCue(slot) } label: { Label("Replace with Now", systemImage: "arrow.triangle.2.circlepath") }
                Button(role: .destructive) { player.clearCue(slot) } label: { Label("Clear", systemImage: "trash") }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: time)
    }
}
