import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Playlist artwork

/// A playlist's chosen cover, or the four-cover square when it has none.
struct PlaylistArt: View {
    @EnvironmentObject private var library: MusicLibrary
    let playlist: Playlist
    let tracks: [Track]
    let size: CGFloat

    var body: some View {
        if let url = library.coverURL(for: playlist) {
            CoverFile(url: url, size: size)
        } else {
            PlaylistCover(tracks: tracks, size: size)
        }
    }
}

/// An image file on the phone, shrunk once and kept in memory.
struct CoverFile: View {
    let url: URL
    let size: CGFloat
    @State private var image: UIImage?

    private static let cache = NSCache<NSURL, UIImage>()

    var body: some View {
        Group {
            if let image = image ?? Self.cache.object(forKey: url as NSURL) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color(white: 0.16)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.12, style: .continuous))
        .task(id: url) {
            if let hit = Self.cache.object(forKey: url as NSURL) {
                image = hit
                return
            }
            let path = url.path
            let loaded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let full = UIImage(contentsOfFile: path) else { return nil }
                return full.preparingThumbnail(of: CGSize(width: 600, height: 600)) ?? full
            }.value
            if let loaded { Self.cache.setObject(loaded, forKey: url as NSURL) }
            image = loaded
        }
    }
}

/// Menu items for a playlist's cover; the photo picker belongs to the page.
struct PlaylistCoverMenu: View {
    @EnvironmentObject private var library: MusicLibrary
    let playlist: Playlist
    let onPickPhoto: () -> Void

    var body: some View {
        Menu {
            Button(action: onPickPhoto) { Label("Choose Photo", systemImage: "photo") }
            Button { library.generateCover(for: playlist.id) } label: {
                Label("Make a Cover from the Name", systemImage: "paintpalette")
            }
            if playlist.cover != nil {
                Button(role: .destructive) { library.setCover(nil, for: playlist.id) } label: {
                    Label("Use Song Covers", systemImage: "square.grid.2x2")
                }
            }
        } label: {
            Label("Cover", systemImage: "photo.on.rectangle")
        }
    }
}

// MARK: - Importing playlists

/// Makes a playlist from a pasted list of songs ("Artist - Title", one per
/// line, as copied from many apps and sites) or an M3U file, using the
/// songs you already have. Missing ones can be searched on Soulseek.
struct ImportPlaylistView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var client: SoulseekClient
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var text = ""
    @State private var choosingFile = false
    @State private var result: (found: [Track], missing: [String])?
    @State private var searched: Set<String> = []

    private static let types: [UTType] = [
        UTType(filenameExtension: "m3u") ?? .plainText,
        UTType(filenameExtension: "m3u8") ?? .plainText,
        .plainText, .text
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Imported Playlist", text: $name)
                }
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 160)
                        .font(.callout.monospaced())
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button { choosingFile = true } label: {
                        Label("Open an M3U or Text File", systemImage: "doc.badge.plus")
                    }
                    if UIPasteboard.general.hasStrings {
                        Button {
                            text = UIPasteboard.general.string ?? text
                        } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    }
                } header: {
                    Text("Songs")
                } footer: {
                    Text("One song per line, such as \u{201C}Daft Punk - One More Time\u{201D}. M3U playlists from other players work too.")
                }
                if let result {
                    Section("\(result.found.count) found in your library") {
                        ForEach(Array(result.found.prefix(50).enumerated()), id: \.offset) { _, track in
                            Text(library.title(of: track)).lineLimit(1)
                        }
                        if result.found.count > 50 { Text("and \(result.found.count - 50) more").foregroundStyle(.secondary) }
                    }
                    if !result.missing.isEmpty {
                        Section {
                            ForEach(result.missing, id: \.self) { line in
                                HStack {
                                    Text(line).lineLimit(2)
                                    Spacer()
                                    Button(searched.contains(line) ? "Searched" : "Search") {
                                        searched.insert(line)
                                        Task { await client.search(line) }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(searched.contains(line) || !client.isConnected)
                                }
                            }
                        } header: {
                            Text("\(result.missing.count) not in your library")
                        } footer: {
                            Text("Search sends the song to Soulseek; the results show in Search › Soulseek.")
                        }
                    }
                }
            }
            .navigationTitle("Import Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        let found = result?.found ?? []
                        library.createPlaylist(name.isEmpty ? "Imported Playlist" : name, with: found)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled((result?.found ?? []).isEmpty)
                }
            }
            .task(id: text) {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                result = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : match(Self.lines(text))
            }
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: Self.types) { picked in
                guard case .success(let url) = picked else { return }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else { return }
                text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
                if name.isEmpty { name = url.deletingPathExtension().lastPathComponent }
            }
        }
    }

    /// Song lines from pasted text or an M3U file (its #EXTINF titles when
    /// it has them, else the file names).
    static func lines(_ text: String) -> [String] {
        var result: [String] = []
        var pendingTitle: String?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.uppercased().hasPrefix("#EXTINF") {
                pendingTitle = line.split(separator: ",", maxSplits: 1).dropFirst().first.map(String.init)
                continue
            }
            if line.hasPrefix("#") { continue }
            // Numbered lists: "1. Song", "01 - Song".
            let cleaned = line.replacingOccurrences(of: #"^\d{1,3}[.)]\s+"#, with: "", options: .regularExpression)
            result.append(pendingTitle ?? cleaned)
            pendingTitle = nil
        }
        return result
    }

    private func match(_ lines: [String]) -> (found: [Track], missing: [String]) {
        var found: [Track] = []
        var missing: [String] = []
        for line in lines {
            if let track = library.match(line) { found.append(track) } else { missing.append(line) }
        }
        return (found, missing)
    }
}

// MARK: - Backup and restore

/// The backup file for the system's save and open sheets.
struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = contents
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Settings › Backup: save everything you made to a file (Files, iCloud
/// Drive, AirDrop) and bring it back on this or another phone.
struct BackupSection: View {
    @EnvironmentObject private var library: MusicLibrary
    @State private var exporting = false
    @State private var importing = false
    @State private var document: BackupDocument?
    @State private var message: String?

    var body: some View {
        Section {
            Button {
                if let data = library.backupData() {
                    document = BackupDocument(data: data)
                    exporting = true
                } else {
                    message = "The backup couldn't be made."
                }
            } label: { Label("Save Backup…", systemImage: "square.and.arrow.up") }
            Button { importing = true } label: { Label("Restore from Backup…", systemImage: "square.and.arrow.down") }
            if let message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Backup")
        } footer: {
            Text("Playlists, smart playlists, song details, stars, snoozes, play counts, listening history and settings. Songs themselves stay in the Music folder. Save to iCloud Drive to keep a copy off the phone.")
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "Playbox Backup \(Date().formatted(.iso8601.year().month().day()))") { result in
            if case .success = result { message = "Backup saved." }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                message = "That file couldn't be read."
                return
            }
            message = library.restore(from: data)
                ? "Restored. Some settings apply the next time Playbox opens."
                : "That isn't a Playbox backup."
        }
    }
}
