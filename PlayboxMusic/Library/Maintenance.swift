import AVFoundation
import Foundation
import Network
import SwiftUI
import UserNotifications

// MARK: - Automatic backups

/// A backup a day, kept for a week: in iCloud Drive when the app has
/// iCloud access, otherwise in Files › Playbox Music › Backups.
enum AutoBackup {
    static let enabledKey = "backup.automatic"
    static let lastKey = "backup.last"

    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var last: Date? { UserDefaults.standard.object(forKey: lastKey) as? Date }

    /// iCloud Drive's folder for the app, if iCloud is set up for it.
    /// Asking can be slow, so it's done off the main thread.
    static func iCloudFolder() async -> URL? {
        await Task.detached(priority: .utility) {
            FileManager.default.url(forUbiquityContainerIdentifier: nil)?
                .appendingPathComponent("Documents/Backups", isDirectory: true)
        }.value
    }

    static var localFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Backups", isDirectory: true)
    }

    @MainActor
    static func runIfDue(_ library: MusicLibrary) async {
        guard isOn else { return }
        if let last, Date().timeIntervalSince(last) < 20 * 3600 { return }
        await run(library)
    }

    /// Writes a backup now; returns where it went.
    @MainActor
    @discardableResult
    static func run(_ library: MusicLibrary) async -> URL? {
        // Nothing made yet: nothing to keep.
        guard !library.playlists.isEmpty || !library.favourites.isEmpty || !library.history.isEmpty
                || !library.rulePlaylists.isEmpty, let data = library.backupData() else { return nil }
        let folder = await iCloudFolder() ?? localFolder
        let saved = await Task.detached(priority: .utility) { () -> URL? in
            let manager = FileManager.default
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            let url = folder.appendingPathComponent("Playbox Backup \(formatter.string(from: Date())).json")
            guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
            // Keep the newest seven.
            let old = ((try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.lastPathComponent.hasPrefix("Playbox Backup") }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
                .dropFirst(7)
            old.forEach { try? manager.removeItem(at: $0) }
            return url
        }.value
        if saved != nil { UserDefaults.standard.set(Date(), forKey: lastKey) }
        return saved
    }
}

// MARK: - Storage

/// What the app keeps on the phone, and how much room each part takes.
struct StorageReport {
    struct Part: Identifiable {
        let id: String
        let name: String
        let detail: String
        let bytes: Int64
        let clearable: Bool
    }

    var parts: [Part] = []
    var freeBytes: Int64?

    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]

    static func measure() async -> StorageReport {
        await Task.detached(priority: .utility) {
            let music = documents.appendingPathComponent("Music", isDirectory: true)
            var report = StorageReport()
            let songs = size(of: music) { url in
                SlskAudio.extensions.contains(url.pathExtension.lowercased())
                    && !url.path.contains("/Mix Recordings/")
            }
            let partial = size(of: music) { $0.pathExtension == "part" }
            let recordings = size(of: music.appendingPathComponent("Mix Recordings", isDirectory: true)) { _ in true }
            let artwork = size(of: caches.appendingPathComponent("Artwork", isDirectory: true)) { _ in true }
            let analysis = size(of: caches.appendingPathComponent("Analysis-v4", isDirectory: true)) { _ in true }
            let lyrics = size(of: support.appendingPathComponent("Lyrics", isDirectory: true)) { _ in true }
            let backups = size(of: documents.appendingPathComponent("Backups", isDirectory: true)) { _ in true }
            report.parts = [
                Part(id: "songs", name: "Songs", detail: "Your music, in Files › Playbox Music › Music", bytes: songs, clearable: false),
                Part(id: "recordings", name: "Mix Recordings", detail: "Mixes you recorded", bytes: recordings, clearable: false),
                Part(id: "partial", name: "Unfinished Downloads", detail: "Parts of downloads that stopped", bytes: partial, clearable: true),
                Part(id: "artwork", name: "Cover Cache", detail: "Covers found online; found again when needed", bytes: artwork, clearable: true),
                Part(id: "analysis", name: "Song Analysis", detail: "Tempo, key and waveforms; measured again when needed", bytes: analysis, clearable: true),
                Part(id: "lyrics", name: "Saved Lyrics", detail: "Lyrics kept for offline use", bytes: lyrics, clearable: true),
                Part(id: "backups", name: "Backups", detail: "Automatic backups on this phone", bytes: backups, clearable: true)
            ]
            if let values = try? documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
               let free = values.volumeAvailableCapacityForImportantUsage {
                report.freeBytes = free
            }
            return report
        }.value
    }

    /// Deletes a clearable part.
    static func clear(_ id: String) async {
        await Task.detached(priority: .utility) {
            let manager = FileManager.default
            switch id {
            case "partial":
                let music = documents.appendingPathComponent("Music", isDirectory: true)
                files(in: music).filter { $0.pathExtension == "part" }.forEach { try? manager.removeItem(at: $0) }
            case "artwork":
                let artwork = caches.appendingPathComponent("Artwork", isDirectory: true)
                try? manager.removeItem(at: artwork)
                // The cover finder writes into this folder without making it.
                try? manager.createDirectory(at: artwork.appendingPathComponent("Thumbnails", isDirectory: true),
                                             withIntermediateDirectories: true)
            case "analysis":
                try? manager.removeItem(at: caches.appendingPathComponent("Analysis-v4", isDirectory: true))
                try? manager.createDirectory(at: caches.appendingPathComponent("Analysis-v4", isDirectory: true),
                                             withIntermediateDirectories: true)
            case "lyrics":
                files(in: support.appendingPathComponent("Lyrics", isDirectory: true)).forEach { try? manager.removeItem(at: $0) }
            case "backups":
                try? manager.removeItem(at: documents.appendingPathComponent("Backups", isDirectory: true))
            default:
                break
            }
        }.value
    }

    private static func files(in folder: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return [] }
        return enumerator.compactMap { $0 as? URL }
    }

    private static func size(of folder: URL, where include: (URL) -> Bool) -> Int64 {
        files(in: folder).reduce(Int64(0)) { total, url in
            guard include(url), let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return total }
            return total + Int64(size)
        }
    }
}

struct StorageView: View {
    @State private var report: StorageReport?
    @State private var clearing: String?

    var body: some View {
        List {
            if let report {
                if let free = report.freeBytes {
                    Section {
                        LabeledContent("Free on this phone", value: ByteCountFormatter.string(fromByteCount: free, countStyle: .file))
                    }
                }
                Section {
                    ForEach(report.parts) { part in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(part.name)
                                Text(part.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: part.bytes, countStyle: .file))
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            if part.clearable, part.bytes > 0 {
                                Button("Clear", role: .destructive) { clear(part.id) }
                            }
                        }
                        .contextMenu {
                            if part.clearable, part.bytes > 0 {
                                Button(role: .destructive) { clear(part.id) } label: { Label("Clear", systemImage: "trash") }
                            }
                        }
                    }
                } footer: {
                    Text("Swipe a cache to clear it. Songs are removed from the Library page or the Files app.")
                }
            }
        }
        .overlay { if report == nil { ProgressView("Measuring…") } }
        .navigationTitle("Storage")
        .task { report = await StorageReport.measure() }
        .refreshable { report = await StorageReport.measure() }
    }

    private func clear(_ id: String) {
        clearing = id
        Task {
            await StorageReport.clear(id)
            report = await StorageReport.measure()
            clearing = nil
        }
    }
}

// MARK: - Self-check

/// One line of the self-check: what was looked at and how it went.
struct HealthCheck: Identifiable {
    enum Status { case good, warning, problem }
    let id = UUID()
    let name: String
    let status: Status
    let detail: String
}

/// Settings › Self-Check: connection, ports, audio, files and permissions
/// in one place, with what to do about each problem.
struct SelfCheckView: View {
    @EnvironmentObject private var client: SoulseekClient
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: MusicPlayer
    @State private var checks: [HealthCheck] = []
    @State private var running = false

    var body: some View {
        List {
            Section {
                ForEach(checks) { check in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: symbol(check.status))
                            .foregroundStyle(colour(check.status))
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(check.name).font(.subheadline.weight(.semibold))
                            Text(check.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            Section {
                Button { Task { await run() } } label: { Label("Check Again", systemImage: "arrow.clockwise") }
                    .disabled(running)
                Button {
                    UIPasteboard.general.string = checks.map { "\($0.status == .good ? "✓" : $0.status == .warning ? "!" : "✗") \($0.name): \($0.detail)" }
                        .joined(separator: "\n")
                } label: { Label("Copy Results", systemImage: "doc.on.doc") }
                    .disabled(checks.isEmpty)
            }
        }
        .overlay { if checks.isEmpty { ProgressView("Checking…") } }
        .navigationTitle("Self-Check")
        .task { await run() }
    }

    private func run() async {
        running = true
        defer { running = false }
        var found: [HealthCheck] = []
        switch client.connectionState {
        case .connected:
            found.append(HealthCheck(name: "Soulseek", status: .good, detail: "Signed in."))
        case .connecting:
            found.append(HealthCheck(name: "Soulseek", status: .warning, detail: "Signing in…"))
        case .disconnected:
            found.append(HealthCheck(name: "Soulseek", status: .warning, detail: "Not signed in. Sign in under Settings to search and download."))
        case .failed(let reason):
            found.append(HealthCheck(name: "Soulseek", status: .problem, detail: reason))
        }
        if let port = client.listenPort {
            found.append(HealthCheck(name: "Incoming connections", status: client.portMapping == nil ? .warning : .good,
                                     detail: client.portMapping.map { "Port \(port), opened on the router (\($0))." }
                                        ?? "Port \(port) is open on the phone, but the router didn't open it; some users can't send files. Downloads still work from most."))
        }
        found.append(HealthCheck(name: "Network", status: client.onWiFi ? .good : .warning,
                                 detail: client.onWiFi ? "On Wi-Fi." : "Not on Wi-Fi; downloads use mobile data unless Wi-Fi Only is on."))
        let route = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portName).joined(separator: ", ")
        found.append(HealthCheck(name: "Sound output", status: route.isEmpty ? .problem : .good,
                                 detail: route.isEmpty ? "No output found." : route))
        if player.current != nil {
            found.append(HealthCheck(name: "Player", status: .good,
                                     detail: player.usesFallbackPlayer ? "Playing through the fallback player (no mixing or EQ for this file)." : "Playing normally."))
        }
        let report = await StorageReport.measure()
        if let free = report.freeBytes {
            found.append(HealthCheck(name: "Free space", status: free < 1_000_000_000 ? .problem : free < 5_000_000_000 ? .warning : .good,
                                     detail: ByteCountFormatter.string(fromByteCount: free, countStyle: .file) + " free"
                                        + (free < 1_000_000_000 ? ". Downloads may fail; clear caches in Storage." : ".")))
        }
        if let partial = report.parts.first(where: { $0.id == "partial" }), partial.bytes > 50_000_000 {
            found.append(HealthCheck(name: "Unfinished downloads", status: .warning,
                                     detail: ByteCountFormatter.string(fromByteCount: partial.bytes, countStyle: .file) + " of stopped downloads can be cleared in Storage."))
        }
        let empty = await Task.detached(priority: .utility) { [tracks = library.tracks] in
            tracks.filter { ((try? $0.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) < 1024 }.count
        }.value
        found.append(HealthCheck(name: "Song files", status: empty > 0 ? .warning : .good,
                                 detail: empty > 0 ? "\(empty) song file\(empty == 1 ? " is" : "s are") empty or broken; delete and download again."
                                    : "\(library.tracks.count) songs, all with content."))
        let notifications = await UNUserNotificationCenter.current().notificationSettings()
        found.append(HealthCheck(name: "Notifications", status: notifications.authorizationStatus == .authorized ? .good : .warning,
                                 detail: notifications.authorizationStatus == .authorized ? "On, for wishlist finds."
                                    : "Off; turn on in the Settings app to hear about wishlist finds."))
        if CrashLog.lastReport != nil {
            found.append(HealthCheck(name: "Last crash", status: .warning, detail: "A crash report is saved in Settings › Last Crash."))
        }
        found.append(HealthCheck(name: "Backups", status: AutoBackup.isOn ? .good : .warning,
                                 detail: AutoBackup.last.map { "Last backup \($0.formatted(.relative(presentation: .named)))." }
                                    ?? (AutoBackup.isOn ? "The first backup is made once you have playlists or stars." : "Automatic backups are off.")))
        checks = found
    }

    private func symbol(_ status: HealthCheck.Status) -> String {
        switch status {
        case .good: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .problem: "xmark.octagon.fill"
        }
    }

    private func colour(_ status: HealthCheck.Status) -> Color {
        switch status {
        case .good: .green
        case .warning: .orange
        case .problem: .red
        }
    }
}

/// Settings › Upkeep: the daily automatic backup.
struct AutoBackupToggle: View {
    @EnvironmentObject private var library: MusicLibrary
    @AppStorage(AutoBackup.enabledKey) private var on = true
    @State private var place = ""
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Back Up Every Day", isOn: $on)
            Text(place).font(.caption).foregroundStyle(.secondary)
        }
        .task(id: on) {
            let cloud = await AutoBackup.iCloudFolder() != nil
            let last = AutoBackup.last.map { " Last: \($0.formatted(.relative(presentation: .named)))." } ?? ""
            place = (cloud ? "To iCloud Drive, keeping a week." : "To Files › Playbox Music › Backups, keeping a week.") + last
        }
        Button(working ? "Backing Up…" : "Back Up Now") {
            working = true
            Task {
                let url = await AutoBackup.run(library)
                working = false
                place = url == nil ? "Nothing to back up yet." : "Backed up just now."
            }
        }
        .disabled(working)
    }
}
