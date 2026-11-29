import SwiftUI

struct MusicSearchView: View {
    @EnvironmentObject private var client: SoulseekClient
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: MusicPlayer
    @StateObject private var voice = VoiceSearch()
    @ObservedObject private var router = AppRouter.shared
    @State private var libraryHits: [LibraryHit] = []
    /// Soulseek filters (format, bit rate, size, free slots).
    @AppStorage("search.format") private var formatFilter = ""
    @AppStorage("search.minBitrate") private var minBitrate = 0
    @AppStorage("search.maxMB") private var maxMB = 0
    @AppStorage("search.freeOnly") private var freeOnly = false
    @State private var query = ""
    @State private var audioOnly = true
    @State private var sort: Sort = .best
    @State private var mode: Mode = .all
    @State private var field: Field = .title
    @State private var quality: SlskQuality?
    @AppStorage("search.exactWords") private var exactWords = true
    /// What was sent to Soulseek, which the filters match against.
    @State private var submitted = ""
    @State private var albums: [ITunesItem] = []
    @State private var songs: [ITunesItem] = []
    /// The artist the words name, shown first like Spotify's top result.
    @State private var topArtist: ITunesItem?
    @State private var catalogLoading = false
    /// Set when a typo was fixed: what the results are really for.
    @State private var correction: String?
    @AppStorage("music.recentSearches") private var recentStore = ""
    @ObservedObject private var addOns = AddOnStore.shared
    @ObservedObject private var sources = SourceAddOnStore.shared

    private var hasMore: Bool { addOns.isOn(.internetArchive) || !sources.enabled.isEmpty }

    private var recentSearches: [String] {
        recentStore.split(separator: "\n").map(String.init)
    }

    private func remember(_ term: String) {
        let list = [term] + recentSearches.filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        recentStore = list.prefix(10).joined(separator: "\n")
    }

    enum Mode: String, CaseIterable, Identifiable {
        /// Library, catalog and Soulseek together.
        case all = "All"
        case catalog = "Catalog"
        case soulseek = "Soulseek"
        /// Internet Archive and your source add-ons, when any is on.
        case archive = "More"
        var id: String { rawValue }
    }

    /// What the words should match: the song's file name, its album
    /// folder, or anywhere (artist folders and names).
    enum Field: String, CaseIterable, Identifiable {
        case title = "Title"
        case album = "Album"
        case artist = "Artist"
        var id: String { rawValue }
    }

    enum Sort: String, CaseIterable, Identifiable {
        case best = "Best match"
        case quality = "Quality"
        case size = "Size"
        var id: String { rawValue }
    }

    static let formats: [(name: String, extensions: Set<String>)] = [
        ("FLAC", ["flac"]), ("MP3", ["mp3"]), ("AAC / M4A", ["m4a", "aac", "alac"]),
        ("WAV / AIFF", ["wav", "aif", "aiff"]), ("Ogg / Opus", ["ogg", "oga", "opus"])
    ]

    private var filtersOn: Bool { !formatFilter.isEmpty || minBitrate > 0 || maxMB > 0 || freeOnly }

    private func matches(_ result: SlskSearchResult) -> Bool {
        if let quality, SlskQuality.of(result) != quality { return false }
        if freeOnly, !result.freeSlots { return false }
        if maxMB > 0, result.size > UInt64(maxMB) * 1_048_576 { return false }
        if minBitrate > 0 {
            // Lossless files carry no bit rate and always pass.
            let lossless = ["flac", "wav", "aif", "aiff", "alac", "ape", "wv"].contains(result.fileExtension.lowercased())
            if !lossless, Int(result.bitrate ?? 0) < minBitrate { return false }
        }
        if !formatFilter.isEmpty, let wanted = Self.formats.first(where: { $0.name == formatFilter }),
           !wanted.extensions.contains(result.fileExtension.lowercased()) { return false }
        let words = submitted
        guard !words.isEmpty else { return true }
        switch field {
        case .title:
            return SlskMatch.containsAll(words, in: result.title, exact: exactWords)
        case .album:
            let folders = result.filename.split(whereSeparator: { $0 == "\\" || $0 == "/" }).dropLast().joined(separator: " ")
            return SlskMatch.containsAll(words, in: folders, exact: exactWords)
        case .artist:
            return SlskMatch.containsAll(words, in: result.filename, exact: exactWords)
        }
    }

    /// Type-ahead: past searches, then artists, albums and songs in your library.
    private var suggestions: [String] {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return Array(recentSearches.prefix(6)) }
        var found: [String] = recentSearches.filter { $0.localizedCaseInsensitiveContains(term) && $0.caseInsensitiveCompare(term) != .orderedSame }
        let names = library.artists().map(\.name) + library.albums().map(\.name)
        for name in names where name.localizedCaseInsensitiveContains(term) && !found.contains(name) {
            found.append(name)
            if found.count >= 8 { break }
        }
        return Array(found.prefix(8))
    }

    private var librarySection: some View {
        Section("In Your Library") {
            ForEach(libraryHits, id: \.track.id) { hit in
                Button {
                    let tracks = libraryHits.map(\.track)
                    player.play(tracks, startAt: tracks.firstIndex(of: hit.track) ?? 0)
                } label: {
                    HStack(spacing: 12) {
                        ArtworkThumbnail(track: hit.track, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(library.title(of: hit.track)).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(hit.lyric ?? library.subtitle(of: hit.track))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "play.circle.fill").foregroundStyle(Color.brand).font(.title3)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var soulseekPreview: some View {
        Section {
            ForEach(Array(visibleResults.prefix(5))) { result in ResultRow(result: result) }
            Button {
                mode = .soulseek
            } label: {
                Label("See All \(client.results.count) Soulseek Files", systemImage: "arrow.right.circle")
            }
        } header: {
            HStack {
                Text("On Soulseek")
                if client.isSearching {
                    Spacer()
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    private func listen() {
        let wasPlaying = player.isPlaying
        if wasPlaying { player.togglePlayback() }
        Task {
            await voice.start { text in
                if wasPlaying, !player.isPlaying { player.togglePlayback() }
                let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !term.isEmpty else { return }
                if mode == .soulseek || mode == .archive { mode = .all }
                query = term
                remember(term)
            }
            if !voice.listening, wasPlaying, !player.isPlaying { player.togglePlayback() }
        }
    }

    private var visibleResults: [SlskSearchResult] {
        let base = audioOnly ? client.results.filter(\.isAudio) : client.results
        let filtered = base.filter(matches)
        let sorted: [SlskSearchResult]
        switch sort {
        case .best:
            // Prefer users who can start immediately, then fast, short queues.
            sorted = filtered.sorted {
                if $0.freeSlots != $1.freeSlots { return $0.freeSlots }
                if $0.queueLength != $1.queueLength { return $0.queueLength < $1.queueLength }
                return $0.uploadSpeed > $1.uploadSpeed
            }
        case .quality:
            sorted = filtered.sorted { Self.qualityScore($0) > Self.qualityScore($1) }
        case .size:
            sorted = filtered.sorted { $0.size > $1.size }
        }
        return Array(sorted.prefix(400))
    }

    var body: some View {
        // Filtered and sorted once per redraw (it used to be done three times).
        let visible = mode == .soulseek ? visibleResults : []
        let groups = mode == .soulseek && field == .album ? folderGroups(visible) : []
        List {
            Section {
                Picker("Search", selection: $mode) {
                    ForEach(Mode.allCases.filter { $0 != .archive || hasMore }) {
                        Text($0.rawValue).tag($0)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            if !client.isConnected, mode != .archive {
                Section {
                    NavigationLink {
                        MusicAccountView()
                    } label: {
                        Label("Sign in to Soulseek to download", systemImage: "person.crop.circle.badge.exclamationmark")
                    }
                }
            }

            if let correction, query.trimmingCharacters(in: .whitespaces).count >= 2 {
                Section {
                    Label("Showing results for “\(correction)”", systemImage: "wand.and.stars")
                        .font(.footnote).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            }
            if mode == .all {
                if query.trimmingCharacters(in: .whitespaces).count < 2 {
                    CatalogHomeView(recentSearches: recentSearches) { term in query = term }
                } else {
                    if !libraryHits.isEmpty { librarySection }
                    CatalogResultsView(artist: topArtist, albums: albums, songs: songs)
                    if !submitted.isEmpty, !client.results.isEmpty || client.isSearching { soulseekPreview }
                }
            } else if mode == .archive {
                if addOns.isOn(.internetArchive) { ArchiveResultsSection(query: query) }
                ForEach(sources.enabled) { SourceResultsSection(manifest: $0, query: query) }
            } else if mode == .catalog {
                if query.trimmingCharacters(in: .whitespaces).count < 2 {
                    CatalogHomeView(recentSearches: recentSearches) { term in query = term }
                } else {
                    CatalogResultsView(artist: topArtist, albums: albums, songs: songs)
                }
            } else {
                Section {
                    VStack(spacing: 10) {
                        Picker("Match", selection: $field) {
                            ForEach(Field.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        QualityChips(selection: $quality, counts: qualityCounts)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
                if !client.results.isEmpty || client.isSearching {
                    Section {
                        if field == .album {
                            ForEach(groups.filter { !$0.files.isEmpty }) { group in
                                FolderRow(files: group.files)
                            }
                        } else {
                            ForEach(visible) { result in
                                ResultRow(result: result)
                            }
                        }
                    } header: {
                        HStack {
                            Text(field == .album
                                 ? "\(groups.count) albums · \(visible.count) files"
                                 : "\(visible.count) of \(client.results.count) files")
                            if client.isSearching {
                                Spacer()
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                }
            }
        }
        .overlay {
            if voice.listening {
                VoiceOverlay(voice: voice)
            } else if mode == .catalog || mode == .all {
                if query.trimmingCharacters(in: .whitespaces).count >= 2 {
                    if catalogLoading && albums.isEmpty && songs.isEmpty && libraryHits.isEmpty {
                        ProgressView()
                    } else if !catalogLoading && albums.isEmpty && songs.isEmpty && libraryHits.isEmpty {
                        ContentUnavailableView.search(text: query)
                    }
                }
            } else if client.isConnected && client.results.isEmpty && !client.isSearching {
                if !submitted.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing Found Yet", systemImage: "music.magnifyingglass")
                    } description: {
                        Text("Nobody shares \u{201C}\(submitted)\u{201D} right now.")
                    } actions: {
                        Button("Add to Wishlist") { client.wishlist.add(submitted) }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                ContentUnavailableView(
                    "Search Soulseek",
                    systemImage: "music.magnifyingglass",
                    description: Text("Try an artist and album or track title. Results arrive from peers over a few seconds.")
                )
                }
            }
        }
        .navigationTitle("Search")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Artist, album or track")
        .searchSuggestions {
            ForEach(suggestions, id: \.self) { term in
                Label(term, systemImage: recentSearches.contains(term) ? "clock.arrow.circlepath" : "magnifyingglass")
                    .searchCompletion(term)
            }
            if query.isEmpty, !recentSearches.isEmpty {
                Button("Clear Search History", role: .destructive) { recentStore = "" }
            }
        }
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        // Soulseek is never searched on its own, not even when switching to
        // its tab: only when you press Search on the keyboard.
        .onChange(of: mode) { _, _ in
            quality = nil
            correction = nil
        }
        // Pressing Search asks the catalogue and Soulseek together, whichever
        // tab you're on, so switching tabs shows results at once and GET
        // finds the songs it already heard about.
        .onSubmit(of: .search) {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { return }
            if mode != .soulseek { remember(term) }
            submitted = term
            if mode == .soulseek { correction = nil }
            Task {
                await client.search(term)
                // Soulseek only matches exact words. If nothing comes back,
                // the spelling is fixed and it is asked once more.
                try? await Task.sleep(for: .seconds(6))
                guard submitted == term, client.results.isEmpty else { return }
                let hits = await SearchHelper.popular(term)
                guard submitted == term, client.results.isEmpty,
                      let fixed = SearchHelper.corrected(term, from: hits) else { return }
                submitted = fixed
                if mode == .soulseek { correction = fixed }
                await client.search(fixed)
            }
        }
        // The catalog is fast, so it searches as you type.
        // Your own songs answer at once, in the All tab.
        .task(id: mode == .all ? "library|" + query : "") {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard mode == .all, term.count >= 2 else {
                libraryHits = []
                return
            }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            let found = await library.search(term)
            if !Task.isCancelled { libraryHits = Array(found.prefix(5)) }
        }
        .task(id: mode == .catalog || mode == .all ? "catalog|" + query : "soulseek") {
            guard mode == .catalog || mode == .all else { return }
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            correction = nil
            guard term.count >= 2 else {
                albums = []
                songs = []
                topArtist = nil
                return
            }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            catalogLoading = true
            defer { catalogLoading = false }
            async let foundAlbums = try? ITunesCatalog.search(term, entity: "album", limit: 20)
            async let foundSongs = try? ITunesCatalog.search(term, entity: "song", limit: 40)
            async let foundHits = SearchHelper.popular(term)
            let found = await (foundAlbums ?? [], foundSongs ?? [], foundHits)
            var newAlbums = found.0
            var newSongs = found.1
            let hits = found.2
            guard !Task.isCancelled else { return }
            // A typo finds little or nothing: search again for what was meant.
            if newSongs.count < 3, let fixed = SearchHelper.corrected(term, from: hits) {
                async let fixedAlbums = try? ITunesCatalog.search(fixed, entity: "album", limit: 20)
                async let fixedSongs = try? ITunesCatalog.search(fixed, entity: "song", limit: 40)
                let (moreAlbums, moreSongs) = await (fixedAlbums ?? [], fixedSongs ?? [])
                guard !Task.isCancelled else { return }
                if moreSongs.count > newSongs.count {
                    newAlbums = moreAlbums
                    newSongs = moreSongs
                    correction = fixed
                }
            }
            let artists = (try? await ITunesCatalog.search(correction ?? term, entity: "musicArtist", limit: 8)) ?? []
            guard !Task.isCancelled else { return }
            topArtist = SearchHelper.topArtist(correction ?? term, artists: artists, hits: hits)
            // The named artist's albums first, then the rest.
            if let name = topArtist?.artistName {
                let theirs = newAlbums.filter { SearchHelper.fold($0.artistName ?? "") == SearchHelper.fold(name) }
                newAlbums = theirs + newAlbums.filter { SearchHelper.fold($0.artistName ?? "") != SearchHelper.fold(name) }
            }
            albums = newAlbums
            // Most played first, like Spotify.
            songs = SearchHelper.byPopularity(newSongs, hits: hits)
            catalogLoading = false
            // Remember searches the user settled on.
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            if !newAlbums.isEmpty || !newSongs.isEmpty { remember(term) }
        }
        // A link shared from another app, Siri or a Shortcut.
        .onChange(of: router.search, initial: true) { _, words in
            guard let words else { return }
            router.search = nil
            if mode == .archive { mode = .all }
            query = words
            remember(words)
        }
        .navigationDestination(for: InternetArchive.Item.self) { ArchiveItemView(item: $0) }
        // Turning the Archive add-on off while on its tab goes back to the catalogue.
        .onChange(of: hasMore) { _, on in
            if !on, mode == .archive { mode = .catalog }
        }
        .navigationDestination(for: ITunesItem.self) { item in
            if item.wrapperType == "artist" { ArtistView(artist: item) } else { AlbumDetailView(album: item) }
        }
        .navigationDestination(for: GenreRoute.self) { GenreView(route: $0) }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    if voice.listening { voice.stop() } else { listen() }
                } label: {
                    Image(systemName: voice.listening ? "mic.fill" : "mic")
                        .foregroundStyle(voice.listening ? Color.brand : .primary)
                }
                .accessibilityLabel(voice.listening ? "Stop listening" : "Search by voice")
            }
            // Only in Soulseek mode. Hiding it with opacity left iOS 26's
            // glass bubble on screen with no icon in it.
            if mode == .soulseek {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Toggle("Audio files only", isOn: $audioOnly)
                        Toggle("Whole words only", isOn: $exactWords)
                        Toggle("Free slots only", isOn: $freeOnly)
                        Picker("Sort", selection: $sort) {
                            ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Picker("Format", selection: $formatFilter) {
                            Text("Any format").tag("")
                            ForEach(Self.formats, id: \.name) { Text($0.name).tag($0.name) }
                        }
                        Picker("Bit rate", selection: $minBitrate) {
                            Text("Any bit rate").tag(0)
                            ForEach([192, 256, 320], id: \.self) { Text("\($0) kbps and up").tag($0) }
                        }
                        Picker("Size", selection: $maxMB) {
                            Text("Any size").tag(0)
                            ForEach([10, 25, 50, 100, 500], id: \.self) { Text("Up to \($0) MB").tag($0) }
                        }
                        if !submitted.isEmpty {
                            Button {
                                client.wishlist.add(submitted)
                            } label: { Label("Add \u{201C}\(submitted)\u{201D} to Wishlist", systemImage: "sparkle.magnifyingglass") }
                        }
                        if filtersOn {
                            Button("Clear Filters", role: .destructive) {
                                formatFilter = ""
                                minBitrate = 0
                                maxMB = 0
                                freeOnly = false
                            }
                        }
                    } label: {
                        Image(systemName: filtersOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                    }
                    .accessibilityLabel("Filter and sort")
                }
            }
        }
        .alert("Voice Search", isPresented: Binding(get: { voice.error != nil }, set: { if !$0 { voice.error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(voice.error ?? "")
        }
    }

    private var qualityCounts: [SlskQuality: Int] {
        let base = (audioOnly ? client.results.filter(\.isAudio) : client.results)
        return Dictionary(grouping: base, by: SlskQuality.of).mapValues(\.count)
    }

    /// Album tab: matching files grouped into shared folders, biggest first.
    private struct FolderGroup: Identifiable {
        let id: String
        let files: [SlskSearchResult]
    }

    private func folderGroups(_ results: [SlskSearchResult]) -> [FolderGroup] {
        let groups = Dictionary(grouping: results) { result -> String in
            result.username + "\u{1F}" + result.filename.split(whereSeparator: { $0 == "\\" || $0 == "/" }).dropLast().joined(separator: "/")
        }
        return groups.map { FolderGroup(id: $0.key, files: $0.value.sorted { $0.filename.localizedStandardCompare($1.filename) == .orderedAscending }) }
            .sorted { $0.files.count > $1.files.count }
            .prefix(100)
            .map { $0 }
    }

    private static func qualityScore(_ result: SlskSearchResult) -> Double {
        let lossless: Set<String> = ["flac", "alac", "wav", "aif", "aiff", "ape", "wv"]
        if lossless.contains(result.fileExtension) {
            return 10_000 + Double(result.bitDepth ?? 16) * 100 + Double(result.sampleRate ?? 44_100) / 1000
        }
        return Double(result.bitrate ?? 0)
    }
}

private struct ResultRow: View {
    @EnvironmentObject private var client: SoulseekClient
    let result: SlskSearchResult
    @State private var browsing: BrowseTarget?

    private var transfer: SlskTransfer? {
        client.transfers.first { $0.result.id == result.id }
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(result.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    if let transfer, case .completed = transfer.state { DownloadedMark() }
                }
                Text(result.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 6) {
                    Circle()
                        .fill(result.freeSlots ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                        .accessibilityLabel(result.freeSlots ? "Free upload slot" : "Queued uploads")
                    Text(result.username).lineLimit(1)
                    Text("·")
                    Text(result.qualityText).lineLimit(1)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                if let transfer, transfer.state.isActive {
                    Text(transfer.statusText).font(.caption2).foregroundStyle(.tint)
                }
            }
            Spacer(minLength: 0)
            Button { client.download(result, play: true) } label: {
                Image(systemName: "play.circle.fill").font(.title2)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Download and play")
            Button { client.download(result, play: false) } label: {
                Image(systemName: "arrow.down.circle").font(.title2)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Download")
        }
        .contextMenu {
            Button { browsing = BrowseTarget(user: result.username) } label: {
                Label("Browse \(result.username)'s Files", systemImage: "person.crop.rectangle.stack")
            }
        }
        .sheet(item: $browsing) { target in
            NavigationStack { BrowseUserView(user: target.user) }.environmentObject(client)
        }
    }
}

/// "All" plus each quality that has results, with counts.
private struct QualityChips: View {
    @Binding var selection: SlskQuality?
    let counts: [SlskQuality: Int]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All", count: counts.values.reduce(0, +), on: selection == nil) { selection = nil }
                ForEach(SlskQuality.allCases) { quality in
                    if let count = counts[quality], count > 0 {
                        chip(quality.rawValue, count: count, on: selection == quality) {
                            selection = selection == quality ? nil : quality
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .sensoryFeedback(.selection, trigger: selection)
        .animation(.snappy, value: selection)
    }

    private func chip(_ title: String, count: Int, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).font(.caption.weight(.semibold))
                if count > 0 { Text("\(count)").font(.caption2).monospacedDigit().opacity(0.7) }
            }
            .padding(.horizontal, 11).padding(.vertical, 7)
            .background(on ? Color.brand.opacity(0.9) : Color.primary.opacity(0.1), in: Capsule())
            .foregroundStyle(on ? .black : .primary)
        }
        .buttonStyle(PressScaleStyle())
    }
}

/// One shared album folder: name, sharer, quality, and Download All.
private struct FolderRow: View {
    @EnvironmentObject private var client: SoulseekClient
    let files: [SlskSearchResult]
    @State private var expanded = false
    @State private var browsing: BrowseTarget?

    private var first: SlskSearchResult { files[0] }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ForEach(files) { ResultRow(result: $0) }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(first.folder.isEmpty ? first.title : first.folder)
                        .font(.subheadline.weight(.semibold)).lineLimit(2)
                    HStack(spacing: 6) {
                        Circle().fill(first.freeSlots ? Color.green : Color.orange).frame(width: 7, height: 7)
                        Text(first.username).lineLimit(1)
                        Text("· \(files.count) files · \(SlskQuality.of(first).rawValue)")
                        Text("· " + ByteCountFormatter.string(fromByteCount: Int64(clamping: files.map(\.size).reduce(0, +)),
                                                             countStyle: .file))
                    }
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button {
                    for file in files { client.download(file, play: false) }
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } label: {
                    Image(systemName: "arrow.down.circle.fill").font(.title2)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Download all \(files.count) files")
            }
        }
        .contextMenu {
            Button { browsing = BrowseTarget(user: first.username) } label: {
                Label("Browse \(first.username)'s Files", systemImage: "person.crop.rectangle.stack")
            }
        }
        .sheet(item: $browsing) { target in
            NavigationStack { BrowseUserView(user: target.user) }.environmentObject(client)
        }
    }
}
