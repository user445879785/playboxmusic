import SwiftUI

struct DownloadsView: View {
    @EnvironmentObject private var client: SoulseekClient
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: MusicPlayer
    @State private var browsing: BrowseTarget?
    @AppStorage("downloads.maxActive") private var maxActive = 0
    @AppStorage("downloads.wifiOnly") private var wifiOnly = false
    @AppStorage("downloads.autoRetry") private var autoRetry = true
    @AppStorage("downloads.autoTag") private var autoTag = true

    var body: some View {
        List {
            Section {
                NavigationLink {
                    WishlistView()
                } label: {
                    HStack {
                        Label("Wishlist", systemImage: "sparkle.magnifyingglass")
                        Spacer()
                        if client.wishlist.unread > 0 {
                            Text("\(client.wishlist.unread) new")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Color.brand, in: Capsule())
                                .foregroundStyle(.black)
                        }
                    }
                }
            } footer: {
                if wifiOnly, !client.onWiFi, client.transfers.contains(where: { if case .waiting = $0.state { true } else { false } }) {
                    Text("Downloads are waiting for Wi-Fi.")
                }
            }
            Section {
                ForEach(client.transfers) { transfer in
                    row(transfer)
                }
                .onMove { client.moveTransfers(from: $0, to: $1) }
            }
        }
        .overlay {
            if client.transfers.isEmpty {
                ContentUnavailableView(
                    "No Downloads",
                    systemImage: "arrow.down.circle",
                    description: Text("Downloads from Search appear here.")
                )
            }
        }
        .navigationTitle("Downloads")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { EditButton().disabled(client.transfers.count < 2) }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { client.pauseAll() } label: { Label("Pause All", systemImage: "pause.circle") }
                        .disabled(!client.transfers.contains { $0.state.isActive })
                    Button { client.resumeAll() } label: { Label("Resume All", systemImage: "play.circle") }
                        .disabled(!client.transfers.contains { $0.state == .paused })
                    Button { client.clearFinished() } label: { Label("Clear Finished", systemImage: "checkmark.circle") }
                        .disabled(!client.transfers.contains { !$0.state.isActive && $0.state != .paused })
                    Divider()
                    Picker(selection: $maxActive) {
                        Text("No limit").tag(0)
                        ForEach([1, 2, 3, 5, 8], id: \.self) { Text("\($0) at a time").tag($0) }
                    } label: {
                        Label("Downloads at Once", systemImage: "square.stack.3d.down.right")
                    }
                    Toggle(isOn: $wifiOnly) { Label("Wi-Fi Only", systemImage: "wifi") }
                    Toggle(isOn: $autoRetry) { Label("Retry from Another User", systemImage: "arrow.triangle.2.circlepath") }
                    Toggle(isOn: $autoTag) { Label("Find Details and Covers", systemImage: "tag") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Download options")
            }
        }
        // The client reads these settings itself; tell it to look again.
        .onChange(of: maxActive) { _, value in client.maxActive = value }
        .onChange(of: wifiOnly) { _, value in client.wifiOnly = value }
        .sheet(item: $browsing) { target in
            NavigationStack { BrowseUserView(user: target.user) }
                .environmentObject(client)
                .environmentObject(library)
                .environmentObject(player)
        }
    }

    private func row(_ transfer: SlskTransfer) -> some View {
        Button { open(transfer) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(transfer.result.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(transfer.result.username) · \(transfer.result.qualityText)")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                if case .transferring = transfer.state {
                    ProgressView(value: transfer.progress)
                } else if transfer.state == .paused, transfer.received > 0 {
                    ProgressView(value: transfer.progress).tint(.secondary)
                }
                Text(transfer.statusText)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(statusColor(transfer.state))
            }
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button("Remove", role: .destructive) { client.remove(transfer.id) }
            if transfer.state.isActive {
                Button { client.pause(transfer.id) } label: { Label("Pause", systemImage: "pause.fill") }
                    .tint(.orange)
            } else if transfer.state == .paused {
                Button { client.resume(transfer.id) } label: { Label("Resume", systemImage: "play.fill") }
                    .tint(.green)
            }
        }
        .swipeActions(edge: .leading) {
            if transfer.state.isActive || transfer.state == .paused {
                Button { client.downloadNext(transfer.id) } label: { Label("Download Next", systemImage: "arrow.up.to.line") }
                    .tint(.indigo)
            }
        }
        .contextMenu {
            Button { browsing = BrowseTarget(user: transfer.result.username) } label: {
                Label("Browse \(transfer.result.username)'s Files", systemImage: "person.crop.rectangle.stack")
            }
        }
    }

    private func open(_ transfer: SlskTransfer) {
        switch transfer.state {
        case .completed(let url):
            library.reload()
            player.play([library.track(for: url)], startAt: 0)
        case .failed:
            client.retry(transfer.id)
        case .paused:
            client.resume(transfer.id)
        default:
            break
        }
    }

    private func statusColor(_ state: SlskTransfer.State) -> Color {
        switch state {
        case .completed: .green
        case .failed: .red
        case .paused: .orange
        default: .secondary
        }
    }
}

/// Which user's files to show.
struct BrowseTarget: Identifiable {
    let user: String
    var id: String { user }
}

// MARK: - Browse a user

/// Everything one user shares, folder by folder, with a filter.
struct BrowseUserView: View {
    @EnvironmentObject private var client: SoulseekClient
    @Environment(\.dismiss) private var dismiss
    let user: String
    @State private var filter = ""

    var body: some View {
        Group {
            switch client.browses[user] {
            case .loaded(let folders):
                let shown = filter.isEmpty ? folders : folders.filter { folder in
                    folder.path.localizedCaseInsensitiveContains(filter)
                        || folder.files.contains { $0.title.localizedCaseInsensitiveContains(filter) }
                }
                List {
                    Section {
                        ForEach(shown.prefix(500)) { folder in
                            DisclosureGroup {
                                ForEach(folder.files) { file in SharedFileRow(file: file) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(folder.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                                        Text("\(folder.files.count) files · \(SlskQuality.of(folder.files[0]).rawValue)")
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button {
                                        for file in folder.files { client.download(file, play: false) }
                                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                                    } label: { Image(systemName: "arrow.down.circle.fill").font(.title2) }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Download folder")
                                }
                            }
                        }
                    } header: {
                        Text("\(folders.count) folders · \(folders.reduce(0) { $0 + $1.files.count }) songs")
                    }
                }
                .searchable(text: $filter, prompt: "Filter folders and songs")
                .overlay {
                    if folders.isEmpty {
                        ContentUnavailableView("Nothing Shared", systemImage: "folder",
                                               description: Text("\(user) doesn't share any music."))
                    }
                }
            case .failed(let reason):
                ContentUnavailableView {
                    Label("Couldn't Browse", systemImage: "person.crop.circle.badge.exclamationmark")
                } description: {
                    Text(reason)
                } actions: {
                    Button("Try Again") { Task { await client.browse(user) } }
                }
            case .loading, nil:
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Asking \(user) for their files…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(user)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
        }
        .task {
            if case .loaded = client.browses[user] { return }
            await client.browse(user)
        }
    }
}

private struct SharedFileRow: View {
    @EnvironmentObject private var client: SoulseekClient
    let file: SlskSearchResult

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(file.title).font(.subheadline).lineLimit(2)
                Text(file.qualityText).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button { client.download(file, play: true) } label: { Image(systemName: "play.circle.fill").font(.title3) }
                .buttonStyle(.borderless)
                .accessibilityLabel("Download and play")
            Button { client.download(file, play: false) } label: { Image(systemName: "arrow.down.circle").font(.title3) }
                .buttonStyle(.borderless)
                .accessibilityLabel("Download")
        }
    }
}

// MARK: - Wishlist

struct WishlistView: View {
    @EnvironmentObject private var client: SoulseekClient
    @State private var term = ""

    var body: some View {
        WishlistList(wishlist: client.wishlist, term: $term)
    }
}

private struct WishlistList: View {
    @EnvironmentObject private var client: SoulseekClient
    @ObservedObject var wishlist: Wishlist
    @Binding var term: String

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Artist and song or album", text: $term)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit(add)
                    Button("Add", action: add).disabled(term.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } footer: {
                Text("Each search is repeated every 15 minutes while Playbox is open, and you're told when new files turn up.")
            }
            ForEach(wishlist.items) { item in
                NavigationLink {
                    WishlistResults(wishlist: wishlist, id: item.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.term).font(.subheadline.weight(.semibold))
                            Text(item.lastChecked.map { "Checked \($0.formatted(.relative(presentation: .named)))" } ?? "Not checked yet")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if item.newCount > 0 {
                            Text("\(item.newCount) new")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Color.brand, in: Capsule())
                                .foregroundStyle(.black)
                        }
                    }
                }
            }
            .onDelete { offsets in offsets.map { wishlist.items[$0].id }.forEach(wishlist.remove) }
        }
        .navigationTitle("Wishlist")
        .overlay {
            if wishlist.items.isEmpty {
                ContentUnavailableView("Nothing Wished For", systemImage: "sparkle.magnifyingglass",
                                       description: Text("Add a song nobody shares yet, and Playbox keeps looking."))
            }
        }
    }

    private func add() {
        let clean = term.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return }
        wishlist.add(clean)
        term = ""
        if let id = wishlist.items.first?.id { Task { await client.checkWishlistItem(id, in: wishlist) } }
    }
}

private struct WishlistResults: View {
    @EnvironmentObject private var client: SoulseekClient
    @ObservedObject var wishlist: Wishlist
    let id: UUID
    @State private var checking = false

    var body: some View {
        let item = wishlist.items.first { $0.id == id }
        let results = wishlist.found[id] ?? []
        List {
            ForEach(results.prefix(200)) { SharedFileRow(file: $0) }
        }
        .overlay {
            if results.isEmpty {
                ContentUnavailableView(checking ? "Searching…" : "No Files Yet", systemImage: "magnifyingglass",
                                       description: Text("Pull down to search again now."))
            }
        }
        .navigationTitle(item?.term ?? "Wishlist")
        .refreshable {
            checking = true
            await client.checkWishlistItem(id, in: wishlist)
            checking = false
        }
        .task {
            wishlist.markRead(id)
            if results.isEmpty {
                checking = true
                await client.checkWishlistItem(id, in: wishlist)
                checking = false
            }
        }
    }
}

// MARK: - Album completer

/// Compares an album in your library with the catalogue's track list and
/// fetches only the songs that are missing.
struct AlbumCompleterView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var client: SoulseekClient
    @Environment(\.dismiss) private var dismiss
    let album: String
    let tracks: [Track]
    @State private var missing: [ITunesItem]?
    @State private var catalogAlbum: ITunesItem?
    @State private var requested: Set<Int> = []

    var body: some View {
        NavigationStack {
            List {
                if let catalogAlbum {
                    Section {
                        Text("\(catalogAlbum.collectionName ?? album) by \(catalogAlbum.artistName ?? "")")
                            .font(.subheadline)
                        Text("\(tracks.count) of \(catalogAlbum.trackCount ?? tracks.count) songs in your library")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let missing, !missing.isEmpty {
                    Section {
                        Button {
                            missing.forEach(get)
                        } label: { Label("Get All \(missing.count) Missing Songs", systemImage: "arrow.down.circle.fill") }
                        .disabled(!client.isConnected || missing.allSatisfy { requested.contains($0.id) })
                        ForEach(missing) { song in
                            HStack {
                                Text("\(song.trackNumber.map { "\($0). " } ?? "")\(song.trackName ?? "")").lineLimit(1)
                                Spacer()
                                Button(requested.contains(song.id) ? "Getting" : "Get") { get(song) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(requested.contains(song.id) || !client.isConnected)
                            }
                        }
                    } header: {
                        Text("Missing")
                    } footer: {
                        if !client.isConnected { Text("Sign in to Soulseek to download.") }
                    }
                }
            }
            .overlay {
                if missing == nil {
                    ProgressView("Looking up the album…")
                } else if missing?.isEmpty == true {
                    ContentUnavailableView(catalogAlbum == nil ? "Album Not Found" : "Album Complete",
                                           systemImage: catalogAlbum == nil ? "questionmark.square" : "checkmark.seal",
                                           description: Text(catalogAlbum == nil
                                                              ? "The catalogue doesn't know this album."
                                                              : "Every song is already in your library."))
                }
            }
            .navigationTitle("Complete Album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await look() }
        }
    }

    private func look() async {
        let artist = tracks.compactMap { library.meta(for: $0)?.artist }.first
        let term = MusicText.clean([artist, album].compactMap { $0 }.joined(separator: " "))
        let wanted = MusicText.clean(album).lowercased()
        guard let albums = try? await ITunesCatalog.search(term, entity: "album", limit: 10),
              let best = albums.first(where: { MusicText.clean($0.collectionName ?? "").lowercased() == wanted }) ?? albums.first,
              let id = best.collectionId,
              let songs = try? await ITunesCatalog.albumTracks(id) else {
            missing = []
            return
        }
        catalogAlbum = best
        let have = Set(tracks.map { MusicText.clean(library.title(of: $0)).lowercased() })
        missing = songs.filter { song in
            let name = MusicText.clean(song.trackName ?? "").lowercased()
            return !name.isEmpty && !have.contains(name) && !have.contains { ($0.contains(name) || name.contains($0)) && $0.count > 3 && name.count > 3 }
        }
    }

    private func get(_ song: ITunesItem) {
        guard !requested.contains(song.id) else { return }
        requested.insert(song.id)
        let key = SearchHelper.key(artist: song.artistName, title: song.trackName)
        let seconds = song.trackTimeMillis.map { $0 / 1000 }
        Task {
            await client.fetchSong(key: key, artist: song.artistName, title: song.trackName ?? "",
                                   durationSeconds: seconds, meta: song.trackMeta(), play: false)
        }
    }
}
