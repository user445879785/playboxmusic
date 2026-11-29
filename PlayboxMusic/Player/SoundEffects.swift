import AVFoundation
import SwiftUI

/// Speed and reverb for the whole player: "Slowed + Reverb", "Sped Up",
/// "Nightcore" and anything in between. Saved between launches.
///
/// With "Keep pitch" off the speed works like a record player (slower is
/// deeper, faster is higher), which is the slowed/sped-up sound. With it on
/// the tempo changes and the voice stays where it was.
final class SoundEffects: ObservableObject {
    enum Preset: String, CaseIterable, Identifiable {
        case normal = "Normal"
        case slowedReverb = "Slowed + Reverb"
        case slowed = "Slowed"
        case spedUp = "Sped Up"
        case nightcore = "Nightcore"
        case dreamy = "Dreamy"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .normal: "circle"
            case .slowedReverb: "moon.stars.fill"
            case .slowed: "tortoise.fill"
            case .spedUp: "hare.fill"
            case .nightcore: "bolt.fill"
            case .dreamy: "cloud.fill"
            }
        }

        fileprivate var values: (speed: Double, keepPitch: Bool, reverb: Double, room: Room) {
            switch self {
            case .normal: (1, false, 0, .largeHall)
            case .slowedReverb: (0.82, false, 0.45, .largeHall)
            case .slowed: (0.85, false, 0, .largeHall)
            case .spedUp: (1.2, false, 0, .mediumRoom)
            case .nightcore: (1.3, false, 0.08, .mediumRoom)
            case .dreamy: (0.9, true, 0.6, .cathedral)
            }
        }
    }

    enum Room: String, CaseIterable, Identifiable {
        case smallRoom = "Small Room"
        case mediumRoom = "Room"
        case plate = "Plate"
        case mediumHall = "Hall"
        case largeHall = "Large Hall"
        case cathedral = "Cathedral"

        var id: String { rawValue }

        var preset: AVAudioUnitReverbPreset {
            switch self {
            case .smallRoom: .smallRoom
            case .mediumRoom: .mediumRoom
            case .plate: .plate
            case .mediumHall: .mediumHall
            case .largeHall: .largeHall2
            case .cathedral: .cathedral
            }
        }
    }

    static let speedRange: ClosedRange<Double> = 0.5...2

    /// 0.5 … 2, 1 is the song's own speed. (Read through `rate`, which is
    /// always in range.)
    @Published var speed: Double { didSet { save() } }
    @Published var keepPitch: Bool { didSet { save() } }
    /// 0 (dry) … 1 (very wet).
    @Published var reverb: Double { didSet { save() } }
    @Published var room: Room { didSet { save() } }
    /// Stereo width: 0 mono, 1 as recorded, 2 extra wide.
    @Published var width: Double { didSet { save() } }
    static let widthRange: ClosedRange<Double> = 0...2

    private let defaults = UserDefaults.standard
    private var loading = true

    init() {
        let stored = defaults.object(forKey: "effects.speed") as? Double ?? 1
        speed = stored.isFinite ? min(max(stored, Self.speedRange.lowerBound), Self.speedRange.upperBound) : 1
        keepPitch = defaults.bool(forKey: "effects.keepPitch")
        let wet = defaults.object(forKey: "effects.reverb") as? Double ?? 0
        reverb = wet.isFinite ? min(max(wet, 0), 1) : 0
        room = Room(rawValue: defaults.string(forKey: "effects.room") ?? "") ?? .largeHall
        width = defaults.object(forKey: "effects.width") as? Double ?? 1
        loading = false
    }

    /// The speed, kept in range and never NaN.
    var rate: Double {
        speed.isFinite ? min(max(speed, Self.speedRange.lowerBound), Self.speedRange.upperBound) : 1
    }

    /// The reverb amount, 0 … 1.
    var wet: Double { reverb.isFinite ? min(max(reverb, 0), 1) : 0 }

    /// The stereo width, 0 … 2.
    var stereoWidth: Double {
        width.isFinite ? min(max(width, Self.widthRange.lowerBound), Self.widthRange.upperBound) : 1
    }

    var isOn: Bool { abs(rate - 1) > 0.004 || wet > 0.004 || abs(stereoWidth - 1) > 0.004 }

    /// The preset these settings match, if any.
    var preset: Preset? {
        Preset.allCases.first { preset in
            let v = preset.values
            return abs(v.speed - speed) < 0.004 && abs(v.reverb - reverb) < 0.004
                && (v.reverb < 0.004 || v.room == room)
                && (abs(v.speed - 1) < 0.004 || v.keepPitch == keepPitch)
        }
    }

    func apply(_ preset: Preset) {
        let v = preset.values
        speed = v.speed
        keepPitch = v.keepPitch
        reverb = v.reverb
        room = v.room
    }

    private func save() {
        guard !loading else { return }
        defaults.set(speed, forKey: "effects.speed")
        defaults.set(keepPitch, forKey: "effects.keepPitch")
        defaults.set(reverb, forKey: "effects.reverb")
        defaults.set(room.rawValue, forKey: "effects.room")
        defaults.set(width, forKey: "effects.width")
    }
}

/// Now Playing › Speed & Reverb.
struct SoundEffectsView: View {
    @EnvironmentObject private var player: MusicPlayer

    var body: some View {
        SoundEffectsForm(effects: player.effects, usesVLC: player.usesFallbackPlayer)
            .presentationDetents([.medium, .large])
            .presentationBackground(.regularMaterial)
    }
}

private struct SoundEffectsForm: View {
    @ObservedObject var effects: SoundEffects
    let usesVLC: Bool
    @Environment(\.dismiss) private var dismiss

    private var widthLabel: String {
        let value = effects.stereoWidth
        if value < 0.01 { return "Mono" }
        if abs(value - 1) < 0.01 { return "Normal" }
        return "\((value * 100).rounded().safeInt)%"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(SoundEffects.Preset.allCases) { preset in
                                Button {
                                    withAnimation(.snappy) { effects.apply(preset) }
                                } label: {
                                    ChipLabel(title: preset.rawValue, symbol: preset.symbol,
                                              selected: effects.preset == preset)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    .sensoryFeedback(.selection, trigger: effects.preset)
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Speed")
                            Spacer()
                            Text(String(format: "%.2f×", effects.speed))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        HStack {
                            Image(systemName: "tortoise.fill").foregroundStyle(.secondary)
                            Slider(value: $effects.speed, in: SoundEffects.speedRange, step: 0.01)
                            Image(systemName: "hare.fill").foregroundStyle(.secondary)
                        }
                        HStack(spacing: 8) {
                            ForEach([0.75, 0.85, 1.0, 1.15, 1.25, 1.5], id: \.self) { value in
                                Button("\(value.formatted())×") {
                                    withAnimation(.snappy) { effects.speed = value }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .tint(abs(effects.speed - value) < 0.004 ? Color.brand : Color.secondary)
                            }
                        }
                    }
                    Toggle("Keep pitch", isOn: $effects.keepPitch)
                        .disabled(usesVLC)
                } header: {
                    Text("Speed")
                } footer: {
                    Text(usesVLC
                         ? "This file plays through the fallback player, which changes speed but keeps the pitch and has no reverb."
                         : effects.keepPitch
                            ? "The tempo changes and voices stay at their own pitch."
                            : "Like a record player: slower sounds deeper, faster sounds higher. This is the slowed and sped-up sound.")
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Reverb")
                            Spacer()
                            Text(effects.reverb < 0.005 ? "Off" : "\((effects.reverb * 100).rounded().safeInt)%")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $effects.reverb, in: 0...1, step: 0.01)
                    }
                    Picker("Space", selection: $effects.room) {
                        ForEach(SoundEffects.Room.allCases) { Text($0.rawValue).tag($0) }
                    }
                } header: {
                    Text("Reverb")
                }
                .disabled(usesVLC)

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Stereo width")
                            Spacer()
                            Text(widthLabel).monospacedDigit().foregroundStyle(.secondary)
                        }
                        HStack {
                            Text("Mono").font(.caption).foregroundStyle(.secondary)
                            Slider(value: $effects.width, in: SoundEffects.widthRange, step: 0.05)
                            Text("Wide").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 8) {
                        ForEach([("Mono", 0.0), ("Normal", 1.0), ("Wide", 1.5), ("Extra wide", 2.0)], id: \.0) { item in
                            Button(item.0) { withAnimation(.snappy) { effects.width = item.1 } }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(abs(effects.stereoWidth - item.1) < 0.01 ? Color.brand : Color.secondary)
                        }
                    }
                } header: {
                    Text("Stereo")
                } footer: {
                    Text("Mono sends the whole song to both ears, handy with one earbud. Wide spreads instruments further apart.")
                }
                .disabled(usesVLC)

                Section {
                    Button("Reset to Normal") {
                        withAnimation(.snappy) {
                            effects.apply(.normal)
                            effects.width = 1
                        }
                    }
                    .disabled(!effects.isOn)
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Speed & Reverb")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
