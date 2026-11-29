import PhotosUI
import SwiftUI

// MARK: - Rule playlist editor

/// Makes or changes a smart playlist from rules.
struct RulePlaylistEditor: View {
    @EnvironmentObject private var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    @State var playlist: RulePlaylist
    @State private var limited: Bool
    @State private var preview: Int?

    init(playlist: RulePlaylist) {
        _playlist = State(initialValue: playlist)
        _limited = State(initialValue: playlist.limit != nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Smart Playlist", text: $playlist.name)
                }
                Section {
                    Picker("Match", selection: $playlist.matchAll) {
                        Text("All rules").tag(true)
                        Text("Any rule").tag(false)
                    }
                    .pickerStyle(.segmented)
                    ForEach($playlist.rules) { $rule in
                        RuleRow(rule: $rule)
                    }
                    .onDelete { playlist.rules.remove(atOffsets: $0) }
                    Button {
                        withAnimation(.snappy) { playlist.rules.append(PlaylistRule()) }
                    } label: {
                        Label("Add Rule", systemImage: "plus.circle.fill")
                    }
                } header: {
                    Text("Rules")
                } footer: {
                    Text("Tempo and key use songs already measured (played, mixed or shown in a mix). Swipe a rule to remove it.")
                }
                Section("Order") {
                    Picker("Sort by", selection: $playlist.order) {
                        ForEach(RulePlaylist.Order.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Limit songs", isOn: $limited.animation())
                    if limited {
                        Stepper("At most \(playlist.limit ?? 50) songs",
                                value: Binding(get: { playlist.limit ?? 50 }, set: { playlist.limit = $0 }),
                                in: 5...1000, step: 5)
                    }
                }
                if let preview {
                    Section {
                        Text("\(preview) song\(preview == 1 ? "" : "s") match right now")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(library.rulePlaylists.contains { $0.id == playlist.id } ? "Edit Smart Playlist" : "New Smart Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var saved = playlist
                        saved.limit = limited ? (playlist.limit ?? 50) : nil
                        let name = saved.name.trimmingCharacters(in: .whitespaces)
                        saved.name = name.isEmpty ? "Smart Playlist" : name
                        library.saveRulePlaylist(saved)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .task(id: playlist) {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                preview = library.quickTracks(for: playlist).count
            }
        }
    }
}

private struct RuleRow: View {
    @Binding var rule: PlaylistRule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Field", selection: $rule.field) {
                    ForEach(PlaylistRule.Field.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .onChange(of: rule.field) { _, field in
                    if !field.operators.contains(rule.op) { rule.op = field.operators[0] }
                    if field.isFlag { rule.value = "" }
                }
                Spacer()
                Picker("Condition", selection: $rule.op) {
                    ForEach(rule.field.operators) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
            }
            if !rule.field.isFlag {
                TextField(placeholder, text: $rule.value)
                    .keyboardType(rule.field.isText ? .default : .decimalPad)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(8)
                    .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.vertical, 2)
    }

    private var placeholder: String {
        switch rule.field {
        case .bpm: "e.g. 120"
        case .key: "e.g. 8A"
        case .format: "e.g. FLAC"
        case .plays: "e.g. 3"
        case .addedDays, .notPlayedDays: "e.g. 30"
        case .genre: "e.g. House"
        default: "Text"
        }
    }
}

// MARK: - Tag editor

/// "Edit Details…" for menus. The sheet itself belongs to the view that
/// owns the menu: one attached inside a menu never opens.
struct EditDetailsButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) { Label("Edit Details…", systemImage: "pencil") }
    }
}

/// Songs whose details are being edited, for `.sheet(item:)`.
struct DetailsTarget: Identifiable {
    let id = UUID()
    let tracks: [Track]
}

/// Title, artist, album and cover for one song, or artist, album and
/// cover for many at once. Changes are kept by the app (the files are not
/// rewritten), so they show everywhere in Playbox.
struct TagEditorView: View {
    @EnvironmentObject private var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    let tracks: [Track]
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
    @State private var photo: PhotosPickerItem?
    @State private var cover: Data?
    @State private var saving = false

    private var single: Bool { tracks.count == 1 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        Group {
                            if let cover, let image = UIImage(data: cover) {
                                Image(uiImage: image).resizable().scaledToFill()
                            } else if let first = tracks.first {
                                ArtworkThumbnail(track: first, size: 88)
                            }
                        }
                        .frame(width: 88, height: 88)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 8) {
                            PhotosPicker(selection: $photo, matching: .images) {
                                Label(cover == nil ? "Choose Cover" : "Change Cover", systemImage: "photo")
                            }
                            if !single {
                                Text("\(tracks.count) songs").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section {
                    if single {
                        TextField("Title", text: $title)
                    }
                    TextField(single ? "Artist" : "Artist (leave empty to keep each song's)", text: $artist)
                    TextField(single ? "Album" : "Album (leave empty to keep each song's)", text: $album)
                } footer: {
                    Text("Saved in Playbox; the files themselves aren't changed.")
                }
            }
            .navigationTitle(single ? "Edit Details" : "Edit \(tracks.count) Songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(saving)
                }
            }
            .onAppear(perform: fill)
            .task(id: photo) {
                guard let photo, let data = try? await photo.loadTransferable(type: Data.self) else { return }
                cover = data
            }
        }
    }

    private func fill() {
        guard let first = tracks.first else { return }
        let meta = library.meta(for: first)
        if single {
            title = meta?.title ?? first.title
            artist = meta?.artist ?? ""
            album = meta?.album ?? ""
        } else {
            // Shown only when every song shares it.
            let artists = Set(tracks.map { library.meta(for: $0)?.artist ?? "" })
            let albums = Set(tracks.map { library.meta(for: $0)?.album ?? "" })
            artist = artists.count == 1 ? (artists.first ?? "") : ""
            album = albums.count == 1 ? (albums.first ?? "") : ""
        }
    }

    private func save() {
        saving = true
        let title = title.trimmingCharacters(in: .whitespaces)
        let artist = artist.trimmingCharacters(in: .whitespaces)
        let album = album.trimmingCharacters(in: .whitespaces)
        Task {
            await library.editDetails(
                of: tracks,
                title: single ? title : nil,
                // With many songs an empty field keeps what each one has.
                artist: single || !artist.isEmpty ? artist : nil,
                album: single || !album.isEmpty ? album : nil,
                cover: cover)
            dismiss()
        }
    }
}

// MARK: - Duplicates

/// Songs downloaded more than once, with the best copy marked to keep.
struct DuplicatesView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: MusicPlayer
    @State private var groups: [[DuplicateCopy]]?
    @State private var confirming = false

    private var extras: [DuplicateCopy] { (groups ?? []).flatMap { $0.dropFirst() } }

    var body: some View {
        List {
            if let groups {
                if !groups.isEmpty {
                    Section {
                        Button(role: .destructive) { confirming = true } label: {
                            Label("Keep Best Copy of Each (remove \(extras.count))", systemImage: "wand.and.stars")
                        }
                    } footer: {
                        Text("The best copy is lossless if there is one, otherwise the highest bit rate.")
                    }
                }
                ForEach(groups, id: \.first?.id) { copies in
                    Section(library.title(of: copies[0].track)) {
                        ForEach(Array(copies.enumerated()), id: \.element.id) { offset, copy in
                            row(copy, best: offset == 0)
                                .swipeActions {
                                    Button("Delete", role: .destructive) { remove([copy]) }
                                }
                        }
                    }
                }
            }
        }
        .overlay {
            if groups == nil {
                ProgressView("Looking for duplicates…")
            } else if groups?.isEmpty == true {
                ContentUnavailableView("No Duplicates", systemImage: "checkmark.seal",
                                       description: Text("Every song is in your library once."))
            }
        }
        .navigationTitle("Duplicates")
        .task { groups = await library.duplicates() }
        .confirmationDialog("Remove \(extras.count) extra copies?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Remove \(extras.count) Files", role: .destructive) { remove(extras) }
        } message: {
            Text("The files are deleted from your phone. Playlists keep the copy that stays.")
        }
    }

    private func row(_ copy: DuplicateCopy, best: Bool) -> some View {
        Button {
            player.play([copy.track], startAt: 0)
        } label: {
            HStack(spacing: 12) {
                ArtworkThumbnail(track: copy.track, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(copy.track.url.lastPathComponent).font(.subheadline).lineLimit(1)
                    Text([copy.track.fileExtension,
                          copy.kbps.map { "\($0) kbps" },
                          ByteCountFormatter.string(fromByteCount: Int64(copy.bytes), countStyle: .file),
                          copy.track.folder].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if best {
                    Text("Best").font(.caption.weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.brand, in: Capsule())
                        .foregroundStyle(.black)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func remove(_ copies: [DuplicateCopy]) {
        for copy in copies { library.delete(copy.track) }
        let gone = Set(copies.map(\.id))
        groups = groups?.map { $0.filter { !gone.contains($0.id) } }.filter { $0.count > 1 }
    }
}
