import SwiftUI

/// Home: what you played lately, today's mixes, radio from your top
/// artists, new and most played songs, and your listening stats.
struct HomeView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: MusicPlayer
    @State private var mixes: [DailyMix] = []
    @State private var startingRadio: String?

    enum Route: Hashable {
        case mix(DailyMix)
        case stats
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                Text(greeting)
                    .font(.largeTitle.weight(.bold))
                    .padding(.horizontal, 20)
                    .padding(.top, 8)

                if library.tracks.isEmpty, library.loaded {
                    ContentUnavailableView("Your Home Fills Up as You Listen", systemImage: "house",
                                           description: Text("Download or add songs, and mixes, radio and stats appear here."))
                        .padding(.top, 60)
                }

                let recent = library.recentlyPlayed(limit: 6)
                if !recent.isEmpty { quickPicks(recent) }

                if !mixes.isEmpty {
                    shelf("Made for You Today") {
                        ForEach(mixes) { mix in
                            NavigationLink(value: Route.mix(mix)) { MixTile(mix: mix) }
                                .buttonStyle(PressScaleStyle())
                        }
                    }
                }

                let artists = library.topArtists()
                if !artists.isEmpty {
                    shelf("Artist Radio") {
                        ForEach(artists, id: \.name) { artist in
                            Button { startRadio(artist.name) } label: {
                                VStack(spacing: 8) {
                                    ArtworkThumbnail(track: artist.track, size: 110, cornerRadius: 55)
                                        .overlay(alignment: .bottomTrailing) {
                                            Image(systemName: startingRadio == artist.name ? "hourglass" : "dot.radiowaves.left.and.right")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(.black)
                                                .frame(width: 30, height: 30)
                                                .background(Color.brand, in: Circle())
                                        }
                                    Text(artist.name).font(.footnote.weight(.semibold)).lineLimit(1)
                                        .frame(width: 110)
                                }
                            }
                            .buttonStyle(PressScaleStyle())
                            .accessibilityLabel("\(artist.name) radio")
                        }
                    }
                }

                let added = Array(library.tracks.prefix(15))
                if !added.isEmpty { songShelf("Recently Added", added) }

                let most = library.tracks(in: .mostPlayed)
                if most.count >= 3 { songShelf("On Repeat", Array(most.prefix(15))) }

                let rediscover = library.tracks(in: .rediscover)
                if rediscover.count >= 3 { songShelf("Rediscover", Array(rediscover.prefix(15))) }

                if !library.history.isEmpty {
                    NavigationLink(value: Route.stats) { statsCard }
                        .buttonStyle(PressScaleStyle())
                        .padding(.horizontal, 20)
                }
            }
            .padding(.bottom, 24)
        }
        .background { CollectionBackdrop() }
        .navigationTitle("Home")
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(for: Route.self) { route in
            switch route {
            case .mix(let mix): TrackListPage(title: mix.title, subtitle: mix.subtitle, tracks: mix.tracks)
            case .stats: StatsView()
            }
        }
        .task(id: library.tracks.count) {
            let made = await library.dailyMixes()
            if !Task.isCancelled { mixes = made }
        }
        .refreshable {
            await library.refresh()
            mixes = await library.dailyMixes()
        }
    }

    // MARK: Sections

    private func quickPicks(_ tracks: [Track]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(tracks) { track in
                Button { player.play(tracks, startAt: tracks.firstIndex(of: track) ?? 0) } label: {
                    HStack(spacing: 10) {
                        ArtworkThumbnail(track: track, size: 52, cornerRadius: 0)
                        Text(library.title(of: track))
                            .font(.footnote.weight(.semibold))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        if player.current == track { PlayingBars(active: player.isPlaying).padding(.trailing, 8) }
                    }
                    .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(PressScaleStyle())
            }
        }
        .padding(.horizontal, 20)
    }

    private func shelf<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.weight(.bold)).padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) { content() }
                    .padding(.horizontal, 20)
            }
        }
    }

    private func songShelf(_ title: String, _ tracks: [Track]) -> some View {
        shelf(title) {
            ForEach(tracks) { track in
                Button { player.play(tracks, startAt: tracks.firstIndex(of: track) ?? 0) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        ArtworkThumbnail(track: track, size: 140, cornerRadius: 8)
                        Text(library.title(of: track)).font(.footnote.weight(.semibold)).lineLimit(1)
                        Text(library.subtitle(of: track)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(width: 140, alignment: .leading)
                }
                .buttonStyle(PressScaleStyle())
                .contextMenu {
                    Button { player.playNext(track) } label: { Label("Play Next", systemImage: "text.insert") }
                    Button { startRadio(nil, seed: track) } label: { Label("Start Radio", systemImage: "dot.radiowaves.left.and.right") }
                }
            }
        }
    }

    private var statsCard: some View {
        let week = library.stats(for: .week)
        return HStack(spacing: 14) {
            Image(systemName: "chart.bar.xaxis")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.black)
                .frame(width: 56, height: 56)
                .background(Color.brand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text("Your Listening").font(.headline)
                Text("\(week.minutes) min this week · \(week.plays) plays")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func startRadio(_ artist: String?, seed: Track? = nil) {
        startingRadio = artist
        Task {
            let queue = await library.radio(artist: artist, seed: seed)
            startingRadio = nil
            guard !queue.isEmpty else { return }
            player.play(queue, startAt: 0)
            player.notice = "\(artist ?? seed.map { library.title(of: $0) } ?? "Song") Radio"
        }
    }
}

/// A daily mix's square cover: four covers under a coloured title band.
private struct MixTile: View {
    let mix: DailyMix

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PlaylistCover(tracks: mix.tracks, size: 150)
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 5) {
                        Image(systemName: mix.symbol)
                        Text(mix.title).lineLimit(1)
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Color.brand, in: Capsule())
                    .padding(8)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(mix.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .frame(width: 150, alignment: .leading)
        }
        .foregroundStyle(.primary)
    }
}

/// A plain list page for a set of songs that isn't saved anywhere (a
/// daily mix), with play, shuffle and save-as-playlist.
struct TrackListPage: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: MusicPlayer
    let title: String
    var subtitle: String = ""
    let tracks: [Track]
    @State private var saved = false

    var body: some View {
        List {
            CollectionHeader(title: title, tracks: tracks)
            if !subtitle.isEmpty {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            ForEach(Array(tracks.enumerated()), id: \.element.id) { offset, track in
                Button { player.play(tracks, startAt: offset) } label: {
                    HStack(spacing: 12) {
                        ArtworkThumbnail(track: track, size: 46)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(library.title(of: track)).font(.subheadline.weight(.semibold)).lineLimit(1)
                                .foregroundStyle(player.current == track ? Color.brand : .primary)
                            Text(library.subtitle(of: track)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if player.current == track { PlayingBars(active: player.isPlaying) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background { CollectionBackdrop() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    library.createPlaylist(title, with: tracks)
                    saved = true
                } label: {
                    Image(systemName: saved ? "checkmark.circle.fill" : "plus.circle")
                }
                .disabled(saved)
                .accessibilityLabel(saved ? "Saved as a playlist" : "Save as playlist")
            }
        }
        .sensoryFeedback(.success, trigger: saved)
    }
}

/// Listening stats: minutes, plays, top songs and artists, by period,
/// plus a yearly recap.
struct StatsView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: MusicPlayer
    @State private var period: StatsPeriod = .month

    var body: some View {
        let stats = library.stats(for: period)
        List {
            Section {
                Picker("Period", selection: $period) {
                    ForEach(StatsPeriod.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
            }
            Section {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    figure("\(stats.minutes)", "minutes")
                    figure("\(stats.plays)", "plays")
                    figure("\(stats.distinctSongs)", "different songs")
                    figure("\(stats.topArtists.count)", stats.topArtists.count == 5 ? "top artists" : "artists")
                }
                .listRowBackground(Color.clear)
            }
            if period == .year || period == .all, let artist = stats.topArtists.first, let song = stats.topSongs.first {
                Section("\(period == .year ? String(Calendar.current.component(.year, from: Date())) : "All-Time") Recap") {
                    recap
                    Label { Text("Top artist: **\(artist.name)**, \((artist.seconds / 60).safeInt) min") } icon: {
                        Image(systemName: "person.fill")
                    }
                    Label { Text("Top song: **\(library.title(of: song.track))**, \(song.plays) plays") } icon: {
                        Image(systemName: "music.note")
                    }
                    if let day = stats.busiestDay {
                        Label {
                            Text("Biggest day: **\(day.date.formatted(date: .abbreviated, time: .omitted))**, \((day.seconds / 60).safeInt) min")
                        } icon: { Image(systemName: "calendar") }
                    }
                }
            }
            if !stats.topSongs.isEmpty {
                Section("Top Songs") {
                    ForEach(Array(stats.topSongs.enumerated()), id: \.offset) { rank, item in
                        Button { player.play(stats.topSongs.map(\.track), startAt: rank) } label: {
                            HStack(spacing: 12) {
                                Text("\(rank + 1)").font(.headline.monospacedDigit()).frame(width: 24)
                                ArtworkThumbnail(track: item.track, size: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(library.title(of: item.track)).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text(library.subtitle(of: item.track)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Text("\(item.plays)×").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !stats.topArtists.isEmpty {
                Section("Top Artists") {
                    ForEach(Array(stats.topArtists.enumerated()), id: \.offset) { rank, artist in
                        HStack {
                            Text("\(rank + 1)").font(.headline.monospacedDigit()).frame(width: 24)
                            Text(artist.name).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(artist.plays) plays · \((artist.seconds / 60).safeInt) min")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if stats.plays == 0 {
                Text("Nothing played in this period yet. A song counts once half of it is heard.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Your Listening")
        .animation(.snappy, value: period)
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 34, weight: .heavy, design: .rounded)).monospacedDigit()
                .foregroundStyle(Color.brand)
            Text(label).font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var recap: some View {
        LinearGradient(colors: [Color.brand, Color.brand.opacity(0.3), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .frame(height: 6)
            .clipShape(Capsule())
            .listRowBackground(Color.clear)
    }
}
