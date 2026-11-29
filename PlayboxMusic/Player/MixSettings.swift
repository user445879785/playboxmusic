import Combine
import Foundation

enum MixMode: String, Codable, CaseIterable, Identifiable {
    case off = "Off"
    case auto = "Mix"
    var id: String { rawValue }
}

/// How loud each song is through the transition (Spotify's "Volume").
enum MixVolume: String, Codable, CaseIterable, Identifiable {
    case overlap = "Overlap"
    case crossfade = "Crossfade"
    case fadeIn = "Fade in"
    case fadeOut = "Fade out"
    case cut = "Cut"
    var id: String { rawValue }

    /// Gains for the outgoing and incoming song at progress 0...1.
    func gains(_ t: Double) -> (out: Float, in: Float) {
        let p = min(max(t, 0), 1)
        switch self {
        case .overlap: // Both at full volume; quick ramps at the edges.
            return (Float(1 - smoothstep(0.85, 1, p)), Float(smoothstep(0, 0.12, p)))
        case .crossfade: // Equal power keeps loudness steady through the blend.
            return (Float(cos(p * .pi / 2)), Float(sin(p * .pi / 2)))
        case .fadeIn:
            return (Float(1 - smoothstep(0.9, 1, p)), Float(sin(p * .pi / 2)))
        case .fadeOut:
            return (Float(cos(p * .pi / 2)), Float(smoothstep(0, 0.08, p)))
        case .cut:
            return (Float(1 - smoothstep(0.49, 0.51, p)), Float(smoothstep(0.49, 0.51, p)))
        }
    }
}

/// When the basslines swap (Spotify's "EQ"). Two basslines at once clash,
/// so the incoming song plays without bass until the swap.
enum MixEQ: String, Codable, CaseIterable, Identifiable {
    case none = "None"
    case startBassSwap = "Start bass swap"
    case midBassSwap = "Mid bass swap"
    case endBassSwap = "End bass swap"
    var id: String { rawValue }

    var swapPoint: Double? {
        switch self {
        case .none: return nil
        case .startBassSwap: return 0.15
        case .midBassSwap: return 0.5
        case .endBassSwap: return 0.85
        }
    }

    /// Bass level 0 (killed) … 1 (full) for each song at progress 0...1.
    func bass(_ t: Double, beatFraction: Double) -> (out: Double, in: Double) {
        guard let point = swapPoint else { return (1, 1) }
        let half = max(0.01, beatFraction / 2)
        let swap = smoothstep(point - half, point + half, t)
        return (1 - swap, swap)
    }
}

/// Filters and echoes on top of the blend (Spotify's "Effects").
enum MixEffect: String, Codable, CaseIterable, Identifiable {
    case none = "None"
    /// The incoming song starts muffled and opens up: a rise.
    case lowPass = "Low pass"
    /// The outgoing song thins out from the bottom up.
    case highPass = "High pass"
    /// The outgoing song echoes away on the beat.
    case echo = "Echo out"
    var id: String { rawValue }

    /// Effect amount 0…1 at progress 0...1, for drawing and automation.
    func amount(_ t: Double) -> Double {
        let p = min(max(t, 0), 1)
        switch self {
        case .none: return 0
        case .lowPass: return 1 - pow(p, 2.2)
        case .highPass: return pow(p, 1.6)
        case .echo: return smoothstep(0.1, 0.5, p)
        }
    }

    /// Which song the effect is applied to.
    var onIncoming: Bool { self == .lowPass }
}

/// One-tap transition recipes, as in Spotify's mix editor.
enum MixPreset: String, Codable, CaseIterable, Identifiable {
    case auto = "Auto"
    case fade = "Fade"
    case rise = "Rise"
    case blend = "Blend"
    case echo = "Echo"
    case cut = "Cut"
    /// A long, gentle crossfade with an early bass swap.
    case smooth = "Smooth"
    /// A DJ-style 16-bar overlap that thins the old song out from below.
    case club = "Club"
    /// A quick radio hand-over: the old song fades, the new one is right there.
    case radio = "Radio"
    var id: String { rawValue }

    var symbol: String? {
        switch self {
        case .auto: "sparkles"
        case .smooth: "water.waves"
        case .club: "music.note.house.fill"
        case .radio: "dot.radiowaves.left.and.right"
        default: nil
        }
    }

    /// The preset's own length in bars, when it has one.
    var bars: Int? {
        switch self {
        case .smooth: 8
        case .club: 16
        case .radio: 2
        default: nil
        }
    }

    /// Volume, EQ and effect for a fixed preset (Auto is planned per pair).
    var recipe: (volume: MixVolume, eq: MixEQ, effect: MixEffect)? {
        switch self {
        case .auto: return nil
        case .fade: return (MixVolume.crossfade, MixEQ.none, MixEffect.none)
        case .rise: return (MixVolume.overlap, MixEQ.endBassSwap, MixEffect.lowPass)
        case .blend: return (MixVolume.crossfade, MixEQ.midBassSwap, MixEffect.none)
        case .echo: return (MixVolume.cut, MixEQ.none, MixEffect.echo)
        case .cut: return (MixVolume.cut, MixEQ.none, MixEffect.none)
        case .smooth: return (MixVolume.crossfade, MixEQ.startBassSwap, MixEffect.none)
        case .club: return (MixVolume.overlap, MixEQ.midBassSwap, MixEffect.highPass)
        case .radio: return (MixVolume.fadeOut, MixEQ.none, MixEffect.none)
        }
    }

    static func matching(_ volume: MixVolume, _ eq: MixEQ, _ effect: MixEffect) -> MixPreset? {
        allCases.first { preset in
            guard let recipe = preset.recipe else { return false }
            return recipe.volume == volume && recipe.eq == eq && recipe.effect == effect
        }
    }
}

/// A saved transition for one specific song pair (Spotify-style editor).
/// Unset fields fall back to the automatic plan.
struct TransitionOverride: Codable, Equatable {
    var preset: MixPreset?
    var bars: Int?
    var volume: MixVolume?
    var eq: MixEQ?
    var effect: MixEffect?
    /// Seconds into the outgoing song where the blend starts.
    var mixStart: Double?
    /// Seconds into the incoming song where it enters.
    var entry: Double?

    var isEmpty: Bool { self == TransitionOverride() }
}

/// The concrete plan for one transition.
struct TransitionPlan: Equatable {
    var mixStart: Double
    var entry: Double
    var length: Double
    var bars: Int
    var volume: MixVolume
    var eq: MixEQ
    var effect: MixEffect
    /// The preset this plan matches, if any (Auto when nothing was edited).
    var preset: MixPreset?
    /// Gain trims in dB to even out loudness.
    var outGain: Float
    var inGain: Float
    /// Playback rate for the incoming song during the blend (beat matching).
    var inRate: Float
    /// Length of one beat of the outgoing song, in seconds.
    var beat: Double

    var mixEnd: Double { mixStart + length }

    /// No blend at all: the next song starts on the exact sample the current
    /// one ends, so albums that run together have no gap (used when Mix is off).
    static func gapless(at end: Double, inGain: Float) -> TransitionPlan {
        TransitionPlan(mixStart: end, entry: 0, length: 0, bars: 0, volume: .cut, eq: .none, effect: .none,
                       preset: nil, outGain: 0, inGain: inGain, inRate: 1, beat: 0.5)
    }

    var isGapless: Bool { length <= 0 }
}

func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
    guard edge1 > edge0 else { return x < edge0 ? 0 : 1 }
    let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
    return t * t * (3 - 2 * t)
}

@MainActor
final class MixSettings: ObservableObject {
    @Published var mode: MixMode { didSet { save() } }
    /// Preset used for transitions you have not edited.
    @Published var defaultPreset: MixPreset { didSet { save() } }
    @Published var skipSilence: Bool { didSet { save() } }
    @Published var matchVolume: Bool { didSet { save() } }
    @Published var matchBeats: Bool { didSet { save() } }
    @Published private(set) var overrides: [String: TransitionOverride]

    static let barChoices = [1, 2, 4, 8, 16, 32]

    private let defaults = UserDefaults.standard

    init() {
        mode = MixMode(rawValue: defaults.string(forKey: "mix.v2.mode") ?? "") ?? .auto
        defaultPreset = MixPreset(rawValue: defaults.string(forKey: "mix.v2.preset") ?? "") ?? .auto
        skipSilence = defaults.object(forKey: "mix.skipSilence") as? Bool ?? true
        matchVolume = defaults.object(forKey: "mix.matchVolume") as? Bool ?? true
        matchBeats = defaults.object(forKey: "mix.matchBeats") as? Bool ?? true
        if let data = defaults.data(forKey: "mix.v2.overrides"),
           let saved = try? JSONDecoder().decode([String: TransitionOverride].self, from: data) {
            overrides = saved
        } else {
            overrides = [:]
        }
    }

    var isOn: Bool { mode != .off }

    nonisolated static func pairKey(_ from: Track, _ to: Track) -> String {
        from.url.lastPathComponent + "→" + to.url.lastPathComponent
    }

    func transitionOverride(from: Track, to: Track) -> TransitionOverride {
        overrides[Self.pairKey(from, to)] ?? TransitionOverride()
    }

    func setOverride(_ value: TransitionOverride?, from: Track, to: Track) {
        overrides[Self.pairKey(from, to)] = (value?.isEmpty ?? true) ? nil : value
        save()
    }

    /// Plans a transition. `force` plans even when mixing is off (editor).
    func plan(from: Track, _ out: TrackAnalysis?, to: Track, _ incoming: TrackAnalysis?,
              outDuration: Double, force: Bool = false) -> TransitionPlan? {
        guard isOn || force else { return nil }
        let custom = transitionOverride(from: from, to: to)
        let end = (skipSilence ? out?.musicEnd : nil) ?? outDuration
        let gains = loudnessTrims(out, incoming)
        let ratio = tempoRatio(out, incoming)
        let beat = out?.beatLength ?? 0.5
        let bar = beat * 4
        let keysMatch = keysCompatible(out, incoming)

        // Spotify's Auto: a long overlapping blend with a bass swap when the
        // beats can be matched, a shorter filtered one when the keys clash,
        // and a plain crossfade when the tempos are too far apart.
        var volume = MixVolume.crossfade
        var eq = MixEQ.none
        var effect = MixEffect.none
        var bars = 4
        let preset = custom.preset ?? defaultPreset
        if ratio != nil, out?.firstBeat != nil {
            let outro = out.map { max(0, end - $0.outroStart) } ?? 8 * bar
            bars = Self.powerOfTwoBars(outro / bar, within: 8...16)
            volume = .overlap
            eq = .midBassSwap
            if !keysMatch {
                bars = min(bars, 8)
                eq = .endBassSwap
                effect = .lowPass
            }
        } else {
            bars = 4
            volume = .crossfade
        }
        if let recipe = preset.recipe {
            volume = recipe.volume
            eq = recipe.eq
            effect = recipe.effect
        }
        if let value = preset.bars { bars = value }
        if let value = custom.bars { bars = value }
        if let value = custom.volume { volume = value }
        if let value = custom.eq { eq = value }
        if let value = custom.effect { effect = value }

        let length = Double(bars) * bar
        // End the blend on a bar line just before the music ends.
        var start = max(0, end - length)
        if ratio != nil, let first = out?.firstBeat {
            start = first + ((start - first) / bar).rounded(.down) * bar
        }
        var entry = (skipSilence ? incoming?.leadIn : nil) ?? 0
        if ratio != nil, let inBeat = incoming?.firstBeat, inBeat >= entry - 0.05 { entry = inBeat }
        if let value = custom.mixStart { start = value }
        if let value = custom.entry { entry = value }
        // Moved past the end of the first song: it plays to its last sample,
        // then the next one waits for the rest (a gap you chose).
        let latest = max(0, outDuration - 0.02)
        if start > latest {
            entry -= (start - latest) * Double(ratio ?? 1)
            start = latest
        }

        let edited = custom.volume != nil || custom.eq != nil || custom.effect != nil
        let shownPreset: MixPreset? = edited ? MixPreset.matching(volume, eq, effect) : preset
        return TransitionPlan(
            // A negative entry means the next song starts that much after the
            // blend begins, so it can be pushed past where it would normally fit.
            mixStart: max(0, start), entry: max(-60, entry),
            length: length, bars: bars, volume: volume, eq: eq, effect: effect, preset: shownPreset,
            outGain: gains.0, inGain: gains.1, inRate: ratio ?? 1, beat: beat
        )
    }

    private static func powerOfTwoBars(_ value: Double, within range: ClosedRange<Int>) -> Int {
        var bars = range.lowerBound
        while bars * 2 <= range.upperBound, Double(bars * 2) <= value { bars *= 2 }
        return bars
    }

    /// The name shown on a transition chip: the preset, or Custom once
    /// you've changed volume, EQ or effects yourself.
    func label(from: Track, to: Track) -> String {
        let custom = transitionOverride(from: from, to: to)
        if custom.volume != nil || custom.eq != nil || custom.effect != nil {
            if let volume = custom.volume, let eq = custom.eq, let effect = custom.effect,
               let preset = MixPreset.matching(volume, eq, effect) {
                return preset.rawValue
            }
            return "Custom"
        }
        if custom.mixStart != nil || custom.entry != nil || custom.bars != nil { return "Custom" }
        return (custom.preset ?? defaultPreset).rawValue
    }

    func keysCompatible(_ out: TrackAnalysis?, _ incoming: TrackAnalysis?) -> Bool {
        guard let a = out?.key, let b = incoming?.key else { return true }
        return a.isCompatible(with: b)
    }

    /// Playback rate that brings the incoming song to the outgoing tempo,
    /// when the two are within ±8% (also tries half/double time).
    func tempoRatio(_ out: TrackAnalysis?, _ incoming: TrackAnalysis?) -> Float? {
        guard matchBeats, let a = out?.bpm, let b = incoming?.bpm else { return nil }
        for candidate in [a / b, a / (b * 2), (a * 2) / b] where candidate > 0.92 && candidate < 1.08 {
            return Float(candidate)
        }
        return nil
    }

    /// Gain trims (dB) that bring both songs toward a common loudness.
    func loudnessTrims(_ out: TrackAnalysis?, _ incoming: TrackAnalysis?) -> (Float, Float) {
        guard matchVolume else { return (0, 0) }
        let target = -16.0
        let trim: (TrackAnalysis?) -> Float = { analysis in
            guard let analysis else { return 0 }
            return Float(min(6, max(-9, target - analysis.loudness)))
        }
        return (trim(out), trim(incoming))
    }

    private func save() {
        defaults.set(mode.rawValue, forKey: "mix.v2.mode")
        defaults.set(defaultPreset.rawValue, forKey: "mix.v2.preset")
        defaults.set(skipSilence, forKey: "mix.skipSilence")
        defaults.set(matchVolume, forKey: "mix.matchVolume")
        defaults.set(matchBeats, forKey: "mix.matchBeats")
        if let data = try? JSONEncoder().encode(overrides) { defaults.set(data, forKey: "mix.v2.overrides") }
    }
}

/// Ten-band equalizer state (32 Hz – 16 kHz) with presets, Auto EQ and a
/// headphone correction layer.
@MainActor
final class EqualizerSettings: ObservableObject {
    static let frequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let presets: [(String, [Float])] = [
        ("Flat", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ("Warm (soft highs)", [4, 4, 3, 1, 0, 0, -1, -2, -3, -1]),
        ("Bass Boost", [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        ("Treble Boost", [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]),
        ("Vocal", [-2, -2, -1, 1, 3, 4, 3, 1, 0, -1]),
        ("Rock", [5, 4, 2, -1, -2, -1, 2, 3, 4, 4]),
        ("Pop", [-1, 1, 3, 4, 3, 0, -1, -1, 1, 2]),
        ("Hip-Hop", [5, 5, 3, 1, -1, -1, 1, 0, 2, 3]),
        ("Electronic", [4, 4, 1, 0, -2, 1, 0, 1, 4, 5]),
        ("Jazz", [3, 2, 1, 2, -1, -1, 0, 1, 2, 3]),
        ("Classical", [4, 3, 2, 1, -1, -1, 0, 2, 3, 4]),
        ("Loudness", [6, 4, 0, 0, -2, 0, -1, -2, 5, 2])
    ]

    enum Mode: String, CaseIterable, Identifiable {
        case manual = "Manual"
        case auto = "Auto"
        var id: String { rawValue }
    }

    @Published var enabled: Bool { didSet { save() } }
    @Published var gains: [Float] { didSet { save() } }
    @Published var presetName: String { didSet { save() } }
    @Published var mode: Mode { didSet { save() } }
    /// How strongly Auto EQ applies its curve, 0…1.
    @Published var autoIntensity: Double { didSet { save() } }
    @Published var headphone: HeadphoneProfile { didSet { save() } }
    /// Auto EQ's curve for the playing song, before intensity.
    @Published var autoResult: AutoEQResult?
    /// Switch the headphone profile when matching earbuds connect.
    @Published var autoDetectHeadphones: Bool { didSet { save() } }
    /// Curves remembered for a song, an album or a genre (key → gains).
    @Published private(set) var saved: [String: [Float]] { didSet { save() } }
    /// What is playing, used to find a remembered curve.
    @Published var context: SongContext?

    /// Where a remembered curve applies. The most specific one wins:
    /// song, then album, then genre (like AAEQ's priority list).
    enum Scope: String, CaseIterable, Identifiable {
        case song = "This Song", album = "This Album", genre = "This Genre"
        var id: String { rawValue }
    }

    struct SongContext: Equatable {
        var song: String
        var album: String?
        var genre: MusicGenre

        func key(_ scope: Scope) -> String? {
            switch scope {
            case .song: "song:" + song
            case .album: album.map { "album:" + $0.lowercased() }
            case .genre: genre == .unknown ? nil : "genre:" + genre.rawValue
            }
        }
    }

    struct SavedMatch: Equatable {
        var scope: Scope
        var key: String
        var gains: [Float]
    }

    /// The remembered curve for the playing song, if there is one.
    var savedMatch: SavedMatch? {
        guard let context else { return nil }
        for scope in Scope.allCases {
            if let key = context.key(scope), let gains = saved[key], gains.count == 10 {
                return SavedMatch(scope: scope, key: key, gains: gains)
            }
        }
        return nil
    }

    func canRemember(_ scope: Scope) -> Bool { context?.key(scope) != nil }

    /// Remembers what you hear now for the song, album or genre.
    func remember(_ scope: Scope) {
        guard let key = context?.key(scope) else { return }
        saved[key] = activeCurve
        enabled = true
    }

    func forgetSaved() {
        guard let match = savedMatch else { return }
        saved[match.key] = nil
    }

    /// Edits one band of whatever curve is in use.
    func setBand(_ band: Int, _ gain: Float) {
        if let match = savedMatch {
            var gains = match.gains
            gains[band] = gain
            saved[match.key] = gains
        } else {
            // Dragging a band in Auto starts a manual curve from what you hear.
            if mode == .auto {
                gains = activeCurve
                mode = .manual
            }
            gains[band] = gain
            presetName = "Custom"
        }
        enabled = true
    }

    init() {
        let defaults = UserDefaults.standard
        enabled = defaults.object(forKey: "eq.enabled") as? Bool ?? false
        gains = (defaults.array(forKey: "eq.gains") as? [Float]).flatMap { $0.count == 10 ? $0 : nil }
            ?? Array(repeating: 0, count: 10)
        presetName = defaults.string(forKey: "eq.preset") ?? "Flat"
        mode = defaults.string(forKey: "eq.mode").flatMap(Mode.init) ?? .manual
        autoIntensity = defaults.object(forKey: "eq.autoIntensity") as? Double ?? 1
        headphone = defaults.string(forKey: "eq.headphone").flatMap(HeadphoneProfile.init) ?? .off
        autoDetectHeadphones = defaults.object(forKey: "eq.autoDetectHeadphones") as? Bool ?? true
        saved = defaults.dictionary(forKey: "eq.saved") as? [String: [Float]] ?? [:]
    }

    /// The curve the user sees and edits (manual) or Auto EQ chose.
    var activeCurve: [Float] {
        if let savedMatch { return savedMatch.gains }
        switch mode {
        case .manual: return gains
        case .auto: return (autoResult?.gains ?? Array(repeating: 0, count: 10)).map { $0 * Float(autoIntensity) }
        }
    }

    /// Everything summed: the curve plus the headphone correction.
    var finalGains: [Float] {
        zip(activeCurve, headphone.gains).map { min(12, max(-12, $0 + $1)) }
    }

    /// Lowers the whole signal by the biggest boost (plus a little margin)
    /// so boosted bass can never clip and distort.
    var preamp: Float {
        guard let peak = finalGains.max(), peak > 0 else { return 0 }
        return -(peak + 0.5)
    }

    func apply(preset name: String) {
        guard let preset = Self.presets.first(where: { $0.0 == name }) else { return }
        presetName = name
        gains = preset.1
        mode = .manual
        enabled = true
    }

    private func save() {
        let defaults = UserDefaults.standard
        defaults.set(enabled, forKey: "eq.enabled")
        defaults.set(gains, forKey: "eq.gains")
        defaults.set(presetName, forKey: "eq.preset")
        defaults.set(mode.rawValue, forKey: "eq.mode")
        defaults.set(autoIntensity, forKey: "eq.autoIntensity")
        defaults.set(headphone.rawValue, forKey: "eq.headphone")
        defaults.set(autoDetectHeadphones, forKey: "eq.autoDetectHeadphones")
        defaults.set(saved, forKey: "eq.saved")
    }
}
