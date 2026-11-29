import SwiftUI
import Combine
import CryptoKit
import Foundation
import Network
import UIKit

/// A minimal Soulseek client: server login, file search, and downloads.
///
/// Peer connections are made directly when possible. Phones are usually
/// behind NAT, so most peers reach us through the server-brokered
/// "ConnectToPeer" path, where we dial out and send PierceFireWall.
/// Playbox Music shares no files; uploads are always declined.
@MainActor
final class SoulseekClient: ObservableObject {
    static let shared = SoulseekClient()
    enum ConnectionState: Equatable {
        case disconnected
        case connecting
        case connected(String)
        case failed(String)
    }

    @Published private(set) var connectionState: ConnectionState = .disconnected {
        didSet { checks.connected = isConnected }
    }
    /// Catalogue availability lives in its own object, so catalogue rows
    /// redraw only when a check finishes, not on every download update.
    let checks = CatalogChecks()
    @Published private(set) var results: [SlskSearchResult] = []
    @Published private(set) var isSearching = false
    @Published private(set) var transfers: [SlskTransfer] = [] {
        didSet {
            let active = transfers.filter(\.state.isActive).count
            if badge.active != active { badge.active = active }
            pumpSoon()
        }
    }

    // MARK: Download settings (Downloads › settings)

    /// How many downloads ask at once; 0 for no limit.
    var maxActive: Int {
        get { UserDefaults.standard.integer(forKey: "downloads.maxActive") }
        set { UserDefaults.standard.set(newValue, forKey: "downloads.maxActive"); pumpSoon() }
    }
    var wifiOnly: Bool {
        get { UserDefaults.standard.bool(forKey: "downloads.wifiOnly") }
        set { UserDefaults.standard.set(newValue, forKey: "downloads.wifiOnly"); pumpSoon() }
    }
    var autoRetry: Bool {
        get { UserDefaults.standard.object(forKey: "downloads.autoRetry") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "downloads.autoRetry") }
    }
    @Published private(set) var onWiFi = true
    private let pathMonitor = NWPathMonitor()
    private let stopFlags = StopFlags()
    private var pumpScheduled = false
    /// How often each transfer has been moved to another user.
    private var retried: [UUID: Int] = [:]
    /// The Downloads tab's badge, on its own so the tab bar isn't redrawn
    /// for every progress update.
    let badge = DownloadBadge()
    /// Searches to repeat until something turns up.
    let wishlist = Wishlist()
    @Published private(set) var listenPort: UInt16?
    /// How the router was asked to open our port, if it worked.
    @Published private(set) var portMapping: String?

    /// Catalog-driven lookups ("GET" buttons), keyed by song or album.
    enum FetchState: Equatable {
        case searching
        case downloading([UUID])
        case notFound
    }

    @Published private(set) var fetches: [String: FetchState] = [:]

    /// Whether a catalog song or album can be found on Soulseek, checked in
    /// the background before it's offered, keyed like `fetches`.
    enum Availability: Equatable {
        case checking
        /// The qualities on offer, best first.
        case available([SlskQuality])
        case unavailable
    }

    var availability: [String: Availability] {
        get { checks.states }
        set { checks.states = newValue }
    }
    /// Ranked sources per quality for each available song (one file each)…
    private var songSources: [String: [SlskQuality: [SlskSearchResult]]] = [:]
    /// …and for each album (one shared folder each).
    private var albumSources: [String: [SlskQuality: [[SlskSearchResult]]]] = [:]
    private var checkedAt: [String: Date] = [:]
    private var probeSlots = 3
    private var probeWaiters: [CheckedContinuation<Void, Never>] = []

    /// Called with the finished file, whether to play it, and catalog details.
    var onDownloadFinished: ((URL, Bool, TrackMeta?) -> Void)?

    let downloadsDirectory: URL

    private static let serverHost = "server.slsknet.org"
    private static let serverPort: UInt16 = 2242
    private static let clientVersion: UInt32 = 160
    private static let maxResults = 2000

    private var server: SlskSocket?
    private var serverTask: Task<Void, Never>?
    private var keepAliveTask: Task<Void, Never>?
    private var listener: NWListener?
    private var username = ""
    private var searchToken: UInt32?
    private var searchTimeout: Task<Void, Never>?
    private var collectors: [UInt32: [SlskSearchResult]] = [:]
    private var transferMeta: [UUID: TrackMeta] = [:]
    private var resumeAttempts: [UUID: Int] = [:]
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    /// iOS said our background time is up; don't ask again until the app is back.
    private var backgroundExpired = false
    /// Search answers and download progress arrive dozens of times a
    /// second; they are collected here and shown a few times a second.
    private var pendingResults: [SlskSearchResult] = []
    private var resultsFlush: Task<Void, Never>?
    private var pendingProgress: [UUID: (received: UInt64, speed: Double)] = [:]
    private var progressFlush: Task<Void, Never>?
    /// For signing back in by itself after the connection drops.
    private var credentials: (name: String, password: String)?
    private var wantsConnection = false
    private var reconnectTask: Task<Void, Never>?
    private var peers: [String: SlskSocket] = [:]
    private var addressWaiters: [String: [CheckedContinuation<(String, UInt16)?, Never>]] = [:]
    private var pierceWaiters: [UInt32: CheckedContinuation<SlskSocket?, Never>] = [:]

    private enum ClientError: LocalizedError {
        case login(String)
        case offline
        case unreachable

        var errorDescription: String? {
            switch self {
            case .login(let reason): reason
            case .offline: "That user is offline."
            case .unreachable: "Couldn't connect to that user."
            }
        }
    }

    var isConnected: Bool {
        if case .connected = connectionState { return true }
        return false
    }

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        downloadsDirectory = documents.appendingPathComponent("Music", isDirectory: true)
        try? FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.status == .satisfied && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
            Task { @MainActor in
                guard let self, self.onWiFi != wifi else { return }
                self.onWiFi = wifi
                self.pumpSoon()
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "playbox.network.path"))
    }

    // MARK: Browsing a user

    /// One folder of a user's shares.
    struct SharedFolder: Identifiable, Sendable {
        let path: String
        let files: [SlskSearchResult]
        var id: String { path }
        var name: String {
            path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).suffix(2).joined(separator: " / ")
        }
    }

    enum BrowseState {
        case loading
        case loaded([SharedFolder])
        case failed(String)
    }

    @Published private(set) var browses: [String: BrowseState] = [:]

    /// Asks a user for the list of everything they share (audio only kept).
    func browse(_ user: String) async {
        if case .loading = browses[user] { return }
        browses[user] = .loading
        do {
            let peer = try await peerSocket(for: user)
            try await peer.send(SlskWriter.message(code: 4))
        } catch {
            browses[user] = .failed(error.localizedDescription)
            return
        }
        // Big shares take a while to arrive.
        try? await Task.sleep(for: .seconds(60))
        if case .loading = browses[user] { browses[user] = .failed("\(user) didn't send their file list.") }
    }

    /// Parses a SharedFileListResponse off the main thread.
    nonisolated private static func sharedFolders(_ data: Data, user: String) -> [SharedFolder] {
        guard let inflated = try? SlskZlib.inflate(data) else { return [] }
        var reader = SlskReader(inflated)
        guard let count = try? reader.u32() else { return [] }
        var folders: [SharedFolder] = []
        var total = 0
        for _ in 0..<min(count, 50_000) {
            guard let path = try? reader.string(), let fileCount = try? reader.u32() else { break }
            var files: [SlskSearchResult] = []
            for _ in 0..<min(fileCount, 10_000) {
                guard (try? reader.u8()) != nil, let name = try? reader.string(), let size = try? reader.u64(),
                      (try? reader.string()) != nil, let attributeCount = try? reader.u32() else { break }
                var attributes: [UInt32: UInt32] = [:]
                for _ in 0..<min(attributeCount, 64) {
                    guard let key = try? reader.u32(), let value = try? reader.u32() else { break }
                    attributes[key] = value
                }
                let file = SlskSearchResult(username: user, filename: path + "\\" + name, size: size,
                                            bitrate: attributes[0], duration: attributes[1], sampleRate: attributes[4],
                                            bitDepth: attributes[5], freeSlots: true, uploadSpeed: 0, queueLength: 0)
                if file.isAudio { files.append(file) }
            }
            total += files.count
            if !files.isEmpty {
                folders.append(SharedFolder(path: path, files: files.sorted {
                    $0.filename.localizedStandardCompare($1.filename) == .orderedAscending
                }))
            }
            if total > 200_000 { break }
        }
        return folders.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private func receivedShares(_ data: Data, from user: String) {
        Task {
            let folders = await Task.detached(priority: .userInitiated) { Self.sharedFolders(data, user: user) }.value
            browses[user] = .loaded(folders)
            // Everything seen can be offered as a source later.
            remember(folders.flatMap(\.files))
        }
    }

    // MARK: Wishlist

    /// Searches every wishlist entry again and notes files not seen before.
    func checkWishlist(_ wishlist: Wishlist) async {
        guard isConnected else { return }
        for item in wishlist.items where item.due {
            let found = await gather(query: item.term, seconds: 8).filter(\.isAudio)
            wishlist.record(found, for: item.id)
            await Self.pause(2)
        }
    }

    /// Searches one entry now.
    func checkWishlistItem(_ id: UUID, in wishlist: Wishlist) async {
        guard isConnected, let item = wishlist.items.first(where: { $0.id == id }) else { return }
        let found = await gather(query: item.term, seconds: 8).filter(\.isAudio)
        wishlist.record(found, for: id)
    }

    // MARK: Download queue

    /// Starts waiting downloads after the current change has settled.
    private func pumpSoon() {
        guard !pumpScheduled else { return }
        pumpScheduled = true
        Task { @MainActor [weak self] in
            self?.pumpScheduled = false
            self?.pump()
        }
    }

    /// Starts waiting downloads, top of the list first, as slots allow.
    private func pump() {
        let busy = transfers.filter {
            switch $0.state {
            case .connecting, .requested, .transferring: true
            default: false
            }
        }.count
        let limit = maxActive
        var free = limit > 0 ? max(0, limit - busy) : Int.max
        let blocked = wifiOnly && !onWiFi
        for index in transfers.indices {
            guard case .waiting = transfers[index].state else { continue }
            if blocked {
                if transfers[index].state != .waiting("Waiting for Wi-Fi") { transfers[index].state = .waiting("Waiting for Wi-Fi") }
                continue
            }
            guard free > 0 else {
                if transfers[index].state != .waiting("Waiting for a free slot") {
                    transfers[index].state = .waiting("Waiting for a free slot")
                }
                continue
            }
            free -= 1
            transfers[index].state = .connecting
            let id = transfers[index].id
            Task { await requestDownload(id) }
        }
    }

    /// Moves downloads in the list; waiting ones start from the top.
    func moveTransfers(from source: IndexSet, to destination: Int) {
        let source = IndexSet(source.filter { transfers.indices.contains($0) })
        guard !source.isEmpty else { return }
        transfers.move(fromOffsets: source, toOffset: min(max(0, destination), transfers.count))
    }

    /// Puts a download at the top, so it is the next to start.
    func downloadNext(_ id: UUID) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        let transfer = transfers.remove(at: index)
        transfers.insert(transfer, at: 0)
    }

    func pause(_ id: UUID) {
        guard let transfer = transfers.first(where: { $0.id == id }), transfer.state.isActive else { return }
        stopFlags.insert(id)
        update(id) {
            $0.state = .paused
            $0.token = nil
        }
    }

    func resume(_ id: UUID) {
        guard transfers.first(where: { $0.id == id })?.state == .paused else { return }
        stopFlags.remove(id)
        resumeAttempts[id] = nil
        update(id) { $0.state = .waiting("Waiting to resume") }
    }

    func pauseAll() {
        for transfer in transfers where transfer.state.isActive { pause(transfer.id) }
    }

    func resumeAll() {
        for transfer in transfers where transfer.state == .paused { resume(transfer.id) }
    }

    /// Marks a download failed and, if Auto-retry is on, moves it to
    /// another user sharing the same file.
    private func fail(_ id: UUID, _ reason: String) {
        update(id) { if $0.state.isActive { $0.state = .failed(reason) } }
        retryElsewhere(id)
    }

    private func retryElsewhere(_ id: UUID) {
        guard autoRetry, let transfer = transfers.first(where: { $0.id == id }),
              case .failed = transfer.state else { return }
        // Catalogue fetches pick their own next source.
        for state in fetches.values {
            if case .downloading(let ids) = state, ids.contains(id) { return }
        }
        let tries = retried[id, default: 0]
        guard tries < 3 else { return }
        let original = transfer.result
        let tried = Set(transfers.filter { $0.result.title == original.title }.map(\.result.username))
        let alternative = pool.last { candidate in
            candidate.title.caseInsensitiveCompare(original.title) == .orderedSame
                && candidate.fileExtension == original.fileExtension
                && !tried.contains(candidate.username)
                && abs(Double(candidate.size) - Double(original.size)) <= Double(original.size) * 0.03
        }
        guard let alternative else { return }
        let meta = transferMeta.removeValue(forKey: id)
        let newID = download(alternative, play: transfer.playWhenFinished, meta: meta)
        retried[newID] = tries + 1
        update(id) { $0.state = .failed("Moved to \(alternative.username)") }
    }

    // MARK: Session

    func connect(username rawUsername: String, password: String, automatic: Bool = false) async {
        if !automatic {
            reconnectTask?.cancel()
            reconnectTask = nil
        }
        tearDown()
        let name = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !password.isEmpty else {
            connectionState = .failed("Enter a Soulseek username and password.")
            return
        }

        connectionState = .connecting
        credentials = (name, password)
        wantsConnection = true
        let socket = SlskSocket(host: Self.serverHost, port: Self.serverPort)
        do {
            try await socket.open(timeout: 15)
            let port = await startListener()
            try await socket.send(SlskWriter.message(code: 1) { writer in
                writer.string(name)
                writer.string(password)
                writer.u32(Self.clientVersion)
                writer.string(Self.md5Hex(name + password))
                writer.u32(1)
            })

            var greeting = ""
            while true {
                var reader = SlskReader(try await socket.readFrame())
                guard try reader.u32() == 1 else { continue }
                guard try reader.bool() else {
                    throw ClientError.login(Self.describeLoginFailure((try? reader.string()) ?? ""))
                }
                greeting = (try? reader.string()) ?? ""
                break
            }

            server = socket
            username = name
            try await socket.send(SlskWriter.message(code: 2) { $0.u32(UInt32(port)) })
            try await socket.send(SlskWriter.message(code: 28) { $0.u32(2) })
            try await socket.send(SlskWriter.message(code: 35) { $0.u32(0); $0.u32(0) })
            // Opt out of the distributed search network.
            try await socket.send(SlskWriter.message(code: 71) { $0.bool(true) })

            connectionState = .connected(greeting)
            serverTask = Task { [weak self] in await self?.readServer(socket) }
            keepAliveTask = Task { [weak self] in
                var elapsed = 0
                await self?.mapPort(port)
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(120)) } catch { return }
                    try? await self?.server?.send(SlskWriter.message(code: 32))
                    elapsed += 120
                    // Router mappings last an hour; renew every 30 minutes.
                    if elapsed % 1800 == 0 { await self?.mapPort(port) }
                }
            }
        } catch {
            socket.close()
            if server === socket { server = nil }
            stopListener()
            // A refused login won't get better by trying again.
            if error is ClientError { wantsConnection = false }
            connectionState = .failed(error.localizedDescription)
        }
    }

    /// The server connection drops whenever iOS suspends the app. Sign back
    /// in quietly, waiting a little longer after each failed try.
    private func scheduleReconnect() {
        guard wantsConnection, reconnectTask == nil, let credentials else { return }
        reconnectTask = Task { [weak self] in
            for delay in [1, 3, 8, 20, 60] {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled, self.wantsConnection else { return }
                // In the background there's no one to search for; wait for the app to return.
                if UIApplication.shared.applicationState == .background { break }
                if self.isConnected || self.connectionState == .connecting { break }
                await self.connect(username: credentials.name, password: credentials.password, automatic: true)
                if self.isConnected { break }
            }
            self?.reconnectTask = nil
        }
    }

    /// Call when the app comes back on screen.
    func sceneActive() {
        backgroundExpired = false
        updateBackgroundTime()
        guard let server, isConnected else {
            scheduleReconnect()
            return
        }
        // A socket that died while suspended can still look connected;
        // a ping finds out.
        Task {
            do { try await server.send(SlskWriter.message(code: 32)) } catch { serverLost(server) }
        }
    }

    private func serverLost(_ socket: SlskSocket) {
        guard server === socket else { return }
        tearDown()
        connectionState = .failed("Disconnected from the Soulseek server.")
        scheduleReconnect()
    }

    private func mapPort(_ port: UInt16) async {
        guard port != 0 else { return }
        let mapping = await PortMapper.map(port: port)
        portMapping = mapping.map { "\($0.method), port \($0.externalPort)" }
        // Peers dial the external port the router gave us.
        if let external = mapping?.externalPort, external != port {
            try? await server?.send(SlskWriter.message(code: 2) { $0.u32(UInt32(external)) })
        }
    }

    func disconnect() {
        wantsConnection = false
        reconnectTask?.cancel()
        reconnectTask = nil
        tearDown()
        connectionState = .disconnected
    }

    private func tearDown() {
        serverTask?.cancel()
        serverTask = nil
        keepAliveTask?.cancel()
        keepAliveTask = nil
        searchTimeout?.cancel()
        server?.close()
        server = nil
        peers.values.forEach { $0.close() }
        peers = [:]
        stopListener()
        portMapping = nil
        addressWaiters.values.joined().forEach { $0.resume(returning: nil) }
        addressWaiters = [:]
        pierceWaiters.values.forEach { $0.resume(returning: nil) }
        pierceWaiters = [:]
        isSearching = false
    }

    // MARK: Search

    func search(_ query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let server, !trimmed.isEmpty else { return }
        let token = UInt32.random(in: 1...UInt32.max)
        searchToken = token
        results = []
        pendingResults = []
        isSearching = true
        do {
            try await server.send(SlskWriter.message(code: 26) { $0.u32(token); $0.string(trimmed) })
        } catch {
            isSearching = false
            return
        }
        searchTimeout?.cancel()
        searchTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard let self, self.searchToken == token else { return }
            self.isSearching = false
        }
    }

    // MARK: Downloads

    @discardableResult
    func download(_ result: SlskSearchResult, play: Bool, meta: TrackMeta? = nil) -> UUID {
        if let index = transfers.firstIndex(where: { $0.result.id == result.id && $0.state.isActive }) {
            transfers[index].playWhenFinished = transfers[index].playWhenFinished || play
            return transfers[index].id
        }
        var transfer = SlskTransfer(result: result, size: result.size, playWhenFinished: play)
        transfer.state = .waiting("Waiting to start")
        if let meta { transferMeta[transfer.id] = meta }
        // Inserting starts it (or queues it) through the download queue.
        transfers.insert(transfer, at: 0)
        return transfer.id
    }

    @discardableResult
    func retry(_ id: UUID) -> UUID? {
        guard let transfer = transfers.first(where: { $0.id == id }) else { return nil }
        transfers.removeAll { $0.id == id }
        let newID = download(transfer.result, play: transfer.playWhenFinished, meta: transferMeta.removeValue(forKey: id))
        for (key, state) in fetches {
            if case .downloading(let ids) = state, ids.contains(id) {
                fetches[key] = .downloading(ids.map { $0 == id ? newID : $0 })
            }
        }
        return newID
    }

    // MARK: Catalog availability

    /// Looks for a catalog song on Soulseek in the background (three
    /// searches at a time), so the catalog only offers what can be fetched.
    func checkSong(key: String, artist: String?, title: String, durationSeconds: Int?) async {
        guard shouldCheck(key) else { return }
        let name = MusicText.clean(title)
        let by = artist.map(MusicText.clean)
        // The song's own words must be in the file's name; the artist may be
        // in the folders above it.
        func matches(_ results: [SlskSearchResult], needArtist: Bool) -> [SlskSearchResult] {
            Self.rankedSongs(in: results, durationSeconds: durationSeconds).filter { file in
                SlskMatch.containsAll(name, in: file.title, exact: false)
                    && (!needArtist || by == nil || SlskMatch.containsAll(by!, in: file.filename, exact: false))
            }
        }
        func publish(_ ranked: [SlskSearchResult]) {
            let grouped = Dictionary(grouping: ranked, by: SlskQuality.of)
            songSources[key] = grouped
            checkedAt[key] = Date()
            availability[key] = grouped.isEmpty ? .unavailable : .available(grouped.keys.sorted())
        }

        // Seen in a recent search (yours, an artist page, an album): show it now.
        let known = matches(pool, needArtist: true)
        if known.isEmpty { availability[key] = .checking } else { publish(known) }

        await acquireProbe()
        defer { releaseProbe() }
        let query = Self.queryWords([artist, title].compactMap { $0 }.joined(separator: " "))
        var found = await gather(query: query, seconds: 9) { matches($0, needArtist: true).count >= 8 }
        var ranked = matches(found + pool, needArtist: true)
        if ranked.isEmpty {
            // Shared under the title only, or with a differently spelled artist.
            found = await gather(query: Self.queryWords(title), seconds: 7) { matches($0, needArtist: false).count >= 8 }
            let titled = matches(found, needArtist: false)
            ranked = titled.filter { by == nil || SlskMatch.containsAll(by!, in: $0.filename, exact: false) }
            if ranked.isEmpty { ranked = titled }
        }
        publish(ranked)
    }

    func checkAlbum(key: String, artist: String?, album: String, trackCount: Int?) async {
        guard shouldCheck(key) else { return }
        availability[key] = .checking
        await acquireProbe()
        defer { releaseProbe() }
        let query = Self.queryWords([artist, Self.albumCore(album)].compactMap { $0 }.joined(separator: " "))
        let results = await gather(query: query, seconds: 8)
        let folders = Self.rankedFolders(in: results, trackCount: trackCount)
            .filter { files in
                let path = files[0].filename.split(whereSeparator: { $0 == "\\" || $0 == "/" }).dropLast().joined(separator: " ")
                return SlskMatch.containsAll(Self.albumCore(album), in: path)
            }
        // A folder's quality is its most common file quality.
        let grouped = Dictionary(grouping: folders) { files -> SlskQuality in
            let counts = Dictionary(grouping: files, by: SlskQuality.of).mapValues(\.count)
            return counts.max { $0.value < $1.value }?.key ?? .standard
        }
        albumSources[key] = grouped
        checkedAt[key] = Date()
        availability[key] = grouped.isEmpty ? .unavailable : .available(grouped.keys.sorted())
    }

    /// Answers for an album's songs from the album's own folders, so its
    /// page doesn't need one search per song.
    func adoptAlbumSongs(albumKey: String, songs: [(key: String, title: String)]) {
        guard let folders = albumSources[albumKey] else { return }
        for song in songs where availability[song.key] == nil {
            var grouped: [SlskQuality: [SlskSearchResult]] = [:]
            for (_, list) in folders {
                for files in list {
                    for file in files where SlskMatch.containsAll(MusicText.clean(song.title), in: file.title) {
                        grouped[SlskQuality.of(file), default: []].append(file)
                    }
                }
            }
            guard !grouped.isEmpty else { continue }
            songSources[song.key] = grouped
            checkedAt[song.key] = Date()
            availability[song.key] = .available(grouped.keys.sorted())
        }
    }

    /// One quality on offer: its best source (one file for a song, a whole
    /// folder for an album) and how many sources share it.
    struct SourceOption: Identifiable {
        let quality: SlskQuality
        let files: [SlskSearchResult]
        let sources: Int
        var id: SlskQuality { quality }
    }

    /// The best source for each quality, to show before downloading.
    func songOptions(_ key: String) -> [SourceOption] {
        (songSources[key] ?? [:]).sorted { $0.key < $1.key }.compactMap { quality, files in
            files.first.map { SourceOption(quality: quality, files: [$0], sources: files.count) }
        }
    }

    func albumOptions(_ key: String) -> [SourceOption] {
        (albumSources[key] ?? [:]).sorted { $0.key < $1.key }.compactMap { quality, folders in
            // An empty folder would leave the sheet nothing to show (and crash it).
            folders.first(where: { !$0.isEmpty }).map {
                SourceOption(quality: quality, files: $0, sources: folders.filter { !$0.isEmpty }.count)
            }
        }
    }

    /// Downloads a checked song in the chosen quality, moving to the next
    /// user offering that quality if one doesn't send it.
    func downloadSong(key: String, quality: SlskQuality, meta: TrackMeta, play: Bool) async {
        let candidates = songSources[key]?[quality] ?? []
        guard !candidates.isEmpty else {
            fetches[key] = .notFound
            return
        }
        for candidate in candidates.prefix(5) {
            let id = download(candidate, play: play, meta: meta)
            fetches[key] = .downloading([id])
            if await supervise([id]) { return }
            cancelTransfer(id, reason: "Skipped: \(candidate.username) didn't send the file.")
        }
        fetches[key] = .notFound
    }

    func downloadAlbum(key: String, quality: SlskQuality, meta: TrackMeta, play: Bool) async {
        let folders = albumSources[key]?[quality] ?? []
        guard !folders.isEmpty else {
            fetches[key] = .notFound
            return
        }
        for files in folders.prefix(3) {
            let ids = files.enumerated().map { index, file in
                var trackMeta = meta
                trackMeta.title = ""
                return download(file, play: play && index == 0, meta: trackMeta)
            }
            fetches[key] = .downloading(ids)
            if await supervise(Array(ids.prefix(1))) { return }
            ids.forEach { cancelTransfer($0, reason: "Skipped: trying another source.") }
        }
        fetches[key] = .notFound
    }

    /// An album title without catalogue extras ("- EP", "Deluxe Edition",
    /// "Remastered") that shared folders usually don't include.
    static func albumCore(_ title: String) -> String {
        let extras: Set<String> = ["ep", "single", "deluxe", "edition", "version", "remastered", "remaster",
                                   "expanded", "explicit", "bonus", "track", "tracks", "exclusive",
                                   "anniversary", "special", "complete", "the", "album"]
        let words = MusicText.clean(title).split(separator: " ").map(String.init)
        let core = words.filter { !extras.contains($0.lowercased()) }
        return (core.isEmpty ? words : core).joined(separator: " ")
    }

    /// Forgets a check so the next one searches again.
    func forgetCheck(_ key: String) {
        checkedAt[key] = nil
        availability[key] = nil
    }

    /// Checks again after 20 minutes, since sharers come and go.
    private func shouldCheck(_ key: String) -> Bool {
        guard isConnected else { return false }
        if availability[key] == .checking { return false }
        // Found sources are trusted for 20 minutes; "not shared" is asked again
        // every time, since sharers come and go.
        if let at = checkedAt[key], Date().timeIntervalSince(at) < 20 * 60,
           case .available = availability[key] { return false }
        return true
    }

    private func acquireProbe() async {
        if probeSlots > 0 {
            probeSlots -= 1
            return
        }
        await withCheckedContinuation { probeWaiters.append($0) }
    }

    private func releaseProbe() {
        if probeWaiters.isEmpty { probeSlots += 1 } else { probeWaiters.removeFirst().resume() }
    }

    /// One background search, without touching the visible results. Stops
    /// early once `enough` is happy (after a short minimum wait). It is not
    /// stopped by a closed sheet: an answer cut short would be remembered as
    /// "not shared".
    private func gather(query: String, seconds: Double = 5,
                        enough: (([SlskSearchResult]) -> Bool)? = nil) async -> [SlskSearchResult] {
        guard let server, !query.isEmpty else { return [] }
        let token = UInt32.random(in: 1...UInt32.max)
        collectors[token] = []
        try? await server.send(SlskWriter.message(code: 26) { $0.u32(token); $0.string(query) })
        let started = Date()
        while Date().timeIntervalSince(started) < seconds {
            await Self.pause(0.3)
            if let enough, Date().timeIntervalSince(started) > 2.5, enough(collectors[token] ?? []) { break }
        }
        return collectors.removeValue(forKey: token) ?? []
    }

    /// A wait that isn't cut short when the screen that asked goes away.
    private static func pause(_ seconds: Double) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { done.resume() }
        }
    }

    // MARK: Recent answers

    /// Audio files heard in recent searches (newest last), so a GET for a
    /// song that a search already turned up answers instantly.
    private var pool: [SlskSearchResult] = []
    private var poolIDs = Set<String>()
    private var prefetched: [String: Date] = [:]

    private func remember(_ files: [SlskSearchResult]) {
        for file in files where poolIDs.insert(file.id).inserted { pool.append(file) }
        if pool.count > 8000 {
            pool.removeFirst(pool.count - 6000)
            poolIDs = Set(pool.map(\.id))
        }
    }

    /// Searches quietly so an artist's or album's songs are ready before
    /// you tap GET. Each query once every 20 minutes at most.
    func prefetch(_ query: String) {
        let words = Self.queryWords(query)
        guard isConnected, !words.isEmpty else { return }
        if let at = prefetched[words], Date().timeIntervalSince(at) < 20 * 60 { return }
        prefetched[words] = Date()
        Task { _ = await gather(query: words, seconds: 8) }
    }

    /// Words to send to Soulseek: no brackets, no apostrophes, no single
    /// letters ("Don't" → "Don"), which its word matching trips on.
    static func queryWords(_ text: String) -> String {
        MusicText.clean(text)
            .replacingOccurrences(of: "'", with: " ")
            .split(separator: " ")
            .filter { $0.count > 1 }
            .joined(separator: " ")
    }

    // MARK: Catalog fetches

    /// Searches Soulseek for one song and downloads the best matching file.
    /// If a source fails, is denied or doesn't start, the next best user is
    /// tried automatically (up to five).
    func fetchSong(key: String, artist: String?, title: String, durationSeconds: Int?, meta: TrackMeta, play: Bool) async {
        let query = MusicText.clean([artist, title].compactMap { $0 }.joined(separator: " "))
        let candidates = await collect(key: key, query: query) { results in
            !Self.rankedSongs(in: results, durationSeconds: durationSeconds).isEmpty && results.count > 30
        }
        let ranked = Self.rankedSongs(in: candidates, durationSeconds: durationSeconds)
        guard !ranked.isEmpty else {
            fetches[key] = .notFound
            return
        }
        for candidate in ranked.prefix(5) {
            let id = download(candidate, play: play, meta: meta)
            fetches[key] = .downloading([id])
            if await supervise([id]) { return }
            cancelTransfer(id, reason: "Skipped: \(candidate.username) didn't send the file.")
        }
    }

    /// Finds the shared folder that best matches an album and downloads all
    /// of it, moving on to the next folder if the first user doesn't respond.
    func fetchAlbum(key: String, artist: String?, album: String, trackCount: Int?, meta: TrackMeta, play: Bool) async {
        let query = MusicText.clean([artist, album].compactMap { $0 }.joined(separator: " "))
        let candidates = await collect(key: key, query: query) { _ in false }
        let folders = Self.rankedFolders(in: candidates, trackCount: trackCount)
        guard !folders.isEmpty else {
            fetches[key] = .notFound
            return
        }
        for files in folders.prefix(3) {
            let ids = files.enumerated().map { index, file in
                var trackMeta = meta
                // Filled from the file's own tags once downloaded.
                trackMeta.title = ""
                return download(file, play: play && index == 0, meta: trackMeta)
            }
            fetches[key] = .downloading(ids)
            if await supervise(Array(ids.prefix(1))) { return }
            ids.forEach { cancelTransfer($0, reason: "Skipped: trying another source.") }
        }
    }

    /// Waits until a transfer is receiving data (true) or has failed, been
    /// denied or not started in time (false).
    private func supervise(_ ids: [UUID]) async -> Bool {
        var started = Date()
        while true {
            try? await Task.sleep(for: .seconds(2))
            let watched = transfers.filter { ids.contains($0.id) }
            guard !watched.isEmpty else { return false }
            // Time waiting in our own queue (or for Wi-Fi) doesn't count.
            if watched.allSatisfy({ if case .waiting = $0.state { return true } else { return false } }) {
                started = Date()
                continue
            }
            if watched.contains(where: {
                if case .completed = $0.state { return true }
                return $0.received > 0
            }) {
                return true
            }
            if watched.allSatisfy({ !$0.state.isActive }) { return false }
            let waited = Date().timeIntervalSince(started)
            let queued = watched.contains { if case .queued = $0.state { return true } else { return false } }
            let accepted = watched.contains { $0.token != nil }
            // Connecting/requested: 35 s. Accepted or queued: up to 60 s.
            if waited > (queued || accepted ? 60 : 35) { return false }
        }
    }

    private func collect(key: String, query: String, enough: ([SlskSearchResult]) -> Bool) async -> [SlskSearchResult] {
        guard let server, !query.isEmpty else {
            fetches[key] = .notFound
            return []
        }
        fetches[key] = .searching
        let token = UInt32.random(in: 1...UInt32.max)
        collectors[token] = []
        try? await server.send(SlskWriter.message(code: 26) { $0.u32(token); $0.string(query) })
        let started = Date()
        while Date().timeIntervalSince(started) < 9 {
            try? await Task.sleep(for: .milliseconds(400))
            if Date().timeIntervalSince(started) > 3, enough(collectors[token] ?? []) { break }
        }
        return collectors.removeValue(forKey: token) ?? []
    }

    private static func score(_ result: SlskSearchResult) -> Double {
        var score = result.freeSlots ? 1000.0 : 0
        score -= Double(min(result.queueLength, 100)) * 5
        switch result.fileExtension {
        case "flac", "alac", "wav", "aiff", "aif":
            // Prefer lossless only from users fast enough to send it quickly.
            score += result.uploadSpeed >= 150_000 ? 200 : 40
        case "mp3", "m4a", "aac", "ogg", "opus":
            let bitrate = Double(result.bitrate ?? 0)
            score += bitrate >= 320 ? 160 : bitrate >= 256 ? 120 : bitrate >= 192 ? 60 : 0
        default: score -= 100
        }
        return score + log10(Double(max(result.uploadSpeed, 1))) * 20
    }

    /// Matching files, best first, one per user.
    private static func rankedSongs(in results: [SlskSearchResult], durationSeconds: Int?) -> [SlskSearchResult] {
        var seenUsers = Set<String>()
        return results
            .filter(\.isAudio)
            .filter { result in
                guard let expected = durationSeconds, let actual = result.duration, actual > 0 else { return true }
                return abs(Int(actual) - expected) <= 10
            }
            .sorted { score($0) > score($1) }
            .filter { seenUsers.insert($0.username).inserted }
    }

    private static func rankedFolders(in results: [SlskSearchResult], trackCount: Int?) -> [[SlskSearchResult]] {
        let folders = Dictionary(grouping: results.filter(\.isAudio)) { result -> String in
            let path = result.filename.split(whereSeparator: { $0 == "\\" || $0 == "/" }).dropLast().joined(separator: "/")
            return result.username + "\u{1F}" + path
        }
        // Half the songs is enough: a deluxe edition in the catalogue often
        // has more tracks than the standard copy people share.
        let count = trackCount ?? 1
        let minimum = count < 2 ? 1 : max(2, min(Int(Double(count) * 0.5), 8))
        let rank: ([SlskSearchResult]) -> Double = { files in
            Double(min(files.count, trackCount ?? files.count)) * 50 + score(files[0])
        }
        return folders.values
            .filter { $0.count >= minimum }
            .sorted { rank($0) > rank($1) }
            .map { $0.sorted { $0.filename.localizedStandardCompare($1.filename) == .orderedAscending } }
    }

    func remove(_ id: UUID) {
        transfers.removeAll { $0.id == id }
    }

    func clearFinished() {
        transfers.removeAll { !$0.state.isActive && $0.state != .paused }
    }

    private func requestDownload(_ id: UUID) async {
        guard let transfer = transfers.first(where: { $0.id == id }) else { return }
        let user = transfer.result.username
        let filename = transfer.result.filename
        do {
            let peer = try await peerSocket(for: user)
            update(id) { $0.state = .requested }
            try await peer.send(SlskWriter.message(code: 43) { $0.string(filename) })
            try? await peer.send(SlskWriter.message(code: 51) { $0.string(filename) })
            // Without a TransferRequest shortly after, the uploader has queued us.
            try? await Task.sleep(for: .seconds(5))
            update(id) { if $0.state == .requested { $0.state = .queued(position: nil) } }
        } catch {
            guard transfers.first(where: { $0.id == id })?.state.isActive == true else { return }
            fail(id, error.localizedDescription)
        }
    }

    private func update(_ id: UUID, _ change: (inout SlskTransfer) -> Void) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        change(&transfers[index])
        updateBackgroundTime()
    }

    /// Progress from every active download, published together.
    private func noteProgress(_ id: UUID, received: UInt64, speed: Double) {
        pendingProgress[id] = (received, speed)
        guard progressFlush == nil else { return }
        progressFlush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            self?.flushProgress()
        }
    }

    private func flushProgress() {
        progressFlush = nil
        guard !pendingProgress.isEmpty else { return }
        var next = transfers
        for index in next.indices where next[index].state == .transferring {
            guard let progress = pendingProgress[next[index].id] else { continue }
            next[index].received = progress.received
            next[index].bytesPerSecond = progress.speed
        }
        pendingProgress = [:]
        transfers = next
    }

    /// Asks iOS for extra time so transfers survive briefly leaving the app.
    private func updateBackgroundTime() {
        let active = transfers.contains { $0.state.isActive }
        if active, backgroundTask == .invalid, !backgroundExpired {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Soulseek downloads") { [weak self] in
                // iOS calls this on the main thread and expects the task to
                // be ended before it returns, or it may stop the app.
                MainActor.assumeIsolated {
                    self?.backgroundExpired = true
                    self?.endBackgroundTime()
                }
            }
        } else if !active {
            endBackgroundTime()
        }
    }

    private func endBackgroundTime() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// Gives up on a transfer (used when switching to another source).
    func cancelTransfer(_ id: UUID, reason: String) {
        update(id) { if $0.state.isActive { $0.state = .failed(reason) } }
    }

    private func destinationURL(for result: SlskSearchResult) -> URL {
        let parts = result.filename.split(whereSeparator: { $0 == "\\" || $0 == "/" }).map(String.init)
        let clean: (String) -> String = {
            $0.replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces)
        }
        var url = downloadsDirectory
        if let folder = parts.dropLast().last, !folder.isEmpty {
            url.appendPathComponent(clean(folder), isDirectory: true)
        }
        return url.appendingPathComponent(clean(parts.last ?? "track"))
    }

    // MARK: Server messages

    private func readServer(_ socket: SlskSocket) async {
        while !Task.isCancelled {
            guard let frame = try? await socket.readFrame() else { break }
            handleServerMessage(frame)
        }
        serverLost(socket)
    }

    private func handleServerMessage(_ frame: Data) {
        var reader = SlskReader(frame)
        guard let code = try? reader.u32() else { return }
        switch code {
        case 3: // GetPeerAddress
            guard let user = try? reader.string(), let ip = try? reader.u32(), let port = try? reader.u32() else { return }
            let address: (String, UInt16)? = ip == 0 || port == 0
                ? nil
                : (SlskAddress.string(from: ip), UInt16(truncatingIfNeeded: port))
            addressWaiters.removeValue(forKey: user)?.forEach { $0.resume(returning: address) }

        case 18: // ConnectToPeer: a peer couldn't reach us and asks us to dial out.
            guard let user = try? reader.string(), let type = try? reader.string(),
                  let ip = try? reader.u32(), let port = try? reader.u32(),
                  let token = try? reader.u32() else { return }
            let host = SlskAddress.string(from: ip)
            Task { await answerConnectRequest(username: user, type: type, host: host, port: UInt16(truncatingIfNeeded: port), token: token) }

        case 41: // Relogged
            wantsConnection = false
            tearDown()
            connectionState = .failed("Signed out because this account logged in elsewhere.")

        case 1001: // CantConnectToPeer
            if let token = try? reader.u32() {
                pierceWaiters.removeValue(forKey: token)?.resume(returning: nil)
            }

        default:
            break
        }
    }

    // MARK: Peer connections

    private func startListener() async -> UInt16 {
        stopListener()
        for candidate: UInt16 in [2234, 2235, 2236, 0] {
            let port = candidate == 0 ? NWEndpoint.Port.any : NWEndpoint.Port(rawValue: candidate) ?? .any
            guard let listener = try? NWListener(using: .tcp, on: port) else { continue }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.acceptIncoming(connection) }
            }
            let ready: UInt16? = await withCheckedContinuation { continuation in
                let once = OnceFlag()
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if once.claim() { continuation.resume(returning: listener.port?.rawValue) }
                    // "Waiting" is what a denied Local Network permission
                    // looks like; sign-in used to hang on it forever.
                    case .failed, .cancelled, .waiting:
                        if once.claim() { continuation.resume(returning: nil) }
                    default:
                        break
                    }
                }
                listener.start(queue: .global(qos: .userInitiated))
                DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
                    if once.claim() { continuation.resume(returning: nil) }
                }
            }
            if let ready {
                self.listener = listener
                listenPort = ready
                return ready
            }
            listener.cancel()
        }
        return 0
    }

    private func stopListener() {
        listener?.cancel()
        listener = nil
        listenPort = nil
    }

    private func acceptIncoming(_ connection: NWConnection) {
        let socket = SlskSocket(accepted: connection)
        Task {
            do {
                try await socket.open(timeout: 10)
                var reader = SlskReader(try await socket.readFrame(limit: 4096))
                switch try reader.u8() {
                case 0: // PierceFireWall answering our indirect request
                    let token = try reader.u32()
                    if let waiter = pierceWaiters.removeValue(forKey: token) {
                        waiter.resume(returning: socket)
                    } else {
                        socket.close()
                    }
                case 1: // PeerInit
                    let user = try reader.string()
                    let type = try reader.string()
                    route(socket, username: user, type: type)
                default:
                    socket.close()
                }
            } catch {
                socket.close()
            }
        }
    }

    private func answerConnectRequest(username user: String, type: String, host: String, port: UInt16, token: UInt32) async {
        guard type == "P" || type == "F" else { return }
        let socket = SlskSocket(host: host, port: port)
        do {
            try await socket.open(timeout: 10)
            try await socket.send(SlskWriter.initMessage(code: 0) { $0.u32(token) })
        } catch {
            socket.close()
            return
        }
        route(socket, username: user, type: type)
    }

    private func route(_ socket: SlskSocket, username user: String, type: String) {
        switch type {
        case "P": registerPeer(socket, username: user)
        case "F": Task { await handleFileConnection(socket, username: user) }
        default: socket.close() // Distributed connections are not supported.
        }
    }

    private func registerPeer(_ socket: SlskSocket, username user: String) {
        peers[user] = socket
        Task { await readPeer(socket, username: user) }
    }

    /// Connects to a peer by dialling them and, at the same time, asking the
    /// server to have them dial us. Whichever works first wins.
    private func peerSocket(for user: String) async throws -> SlskSocket {
        if let existing = peers[user], case .ready = existing.connection.state {
            return existing
        }
        let token = UInt32.random(in: 1...UInt32.max)
        let race = ConnectRace()
        let socket: SlskSocket? = await withCheckedContinuation { continuation in
            race.continuation = continuation
            Task {
                let direct = await self.directConnect(to: user)
                if race.deliver(direct) { self.abandonPierce(token) }
            }
            Task {
                let pierced = await self.indirectConnect(to: user, token: token)
                race.deliver(pierced)
            }
        }
        guard let socket else { throw ClientError.unreachable }
        registerPeer(socket, username: user)
        return socket
    }

    /// Resolves with the first socket that connects, or nil once both fail.
    @MainActor
    private final class ConnectRace {
        var continuation: CheckedContinuation<SlskSocket?, Never>?
        private var pending = 2

        @discardableResult
        func deliver(_ socket: SlskSocket?) -> Bool {
            pending -= 1
            if let socket {
                guard let continuation else {
                    socket.close() // The other route already won.
                    return false
                }
                self.continuation = nil
                continuation.resume(returning: socket)
                return true
            }
            if pending == 0, let continuation {
                self.continuation = nil
                continuation.resume(returning: nil)
            }
            return false
        }
    }

    private func directConnect(to user: String) async -> SlskSocket? {
        guard let address = await peerAddress(user) else { return nil }
        let socket = SlskSocket(host: address.0, port: address.1)
        do {
            try await socket.open(timeout: 10)
            try await socket.send(SlskWriter.initMessage(code: 1) { writer in
                writer.string(username)
                writer.string("P")
                writer.u32(0)
            })
            return socket
        } catch {
            socket.close()
            return nil
        }
    }

    private func indirectConnect(to user: String, token: UInt32) async -> SlskSocket? {
        guard let server else { return nil }
        return await withCheckedContinuation { continuation in
            pierceWaiters[token] = continuation
            Task {
                try? await server.send(SlskWriter.message(code: 18) { writer in
                    writer.u32(token)
                    writer.string(user)
                    writer.string("P")
                })
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                self?.abandonPierce(token)
            }
        }
    }

    private func abandonPierce(_ token: UInt32) {
        pierceWaiters.removeValue(forKey: token)?.resume(returning: nil)
    }

    private func peerAddress(_ user: String) async -> (String, UInt16)? {
        guard let server else { return nil }
        return await withCheckedContinuation { continuation in
            addressWaiters[user, default: []].append(continuation)
            Task { try? await server.send(SlskWriter.message(code: 3) { $0.string(user) }) }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                self?.addressWaiters.removeValue(forKey: user)?.forEach { $0.resume(returning: nil) }
            }
        }
    }

    private func readPeer(_ socket: SlskSocket, username user: String) async {
        while true {
            guard let frame = try? await socket.readFrame() else { break }
            await handlePeerMessage(frame, from: user, socket: socket)
        }
        if peers[user] === socket { peers[user] = nil }
        socket.close()
    }

    private func handlePeerMessage(_ frame: Data, from user: String, socket: SlskSocket) async {
        var reader = SlskReader(frame)
        guard let code = try? reader.u32() else { return }
        switch code {
        case 9: // FileSearchResponse (zlib)
            if let inflated = try? SlskZlib.inflate(reader.rest()) {
                acceptSearchResponse(inflated)
            }

        case 5: // SharedFileListResponse, after we asked to browse.
            if case .loading = browses[user] { receivedShares(reader.rest(), from: user) }

        case 4: // GetSharedFileList: we share nothing.
            var body = SlskWriter()
            body.u32(0)
            body.u32(0)
            body.u32(0)
            if let compressed = try? SlskZlib.deflate(body.data) {
                try? await socket.send(SlskWriter.message(code: 5) { $0.raw(compressed) })
            }

        case 15: // UserInfoRequest
            try? await socket.send(SlskWriter.message(code: 16) { writer in
                writer.string("Playbox Music")
                writer.bool(false)
                writer.u32(0)
                writer.u32(0)
                writer.bool(false)
                writer.u32(0)
            })

        case 40: // TransferRequest
            guard let direction = try? reader.u32(), let token = try? reader.u32(),
                  let filename = try? reader.string() else { return }
            var size: UInt64?
            if direction == 1 { size = try? reader.u64() }
            if direction == 1, let index = transfers.firstIndex(where: {
                $0.result.username == user && $0.result.filename == filename && $0.state.isActive && $0.token == nil
            }) {
                transfers[index].token = token
                if let size, size > 0 { transfers[index].size = size }
                transfers[index].state = .transferring
                try? await socket.send(SlskWriter.message(code: 41) { $0.u32(token); $0.bool(true) })
            } else {
                try? await socket.send(SlskWriter.message(code: 41) { writer in
                    writer.u32(token)
                    writer.bool(false)
                    writer.string("Cancelled")
                })
            }

        case 43: // QueueUpload: decline, nothing is shared.
            guard let filename = try? reader.string() else { return }
            try? await socket.send(SlskWriter.message(code: 50) { $0.string(filename); $0.string("File not shared.") })

        case 44: // PlaceInQueueResponse
            guard let filename = try? reader.string(), let place = try? reader.u32() else { return }
            updateTransfers(user: user, filename: filename) {
                if case .queued = $0.state { $0.state = .queued(position: place) }
                if $0.state == .requested { $0.state = .queued(position: place) }
            }

        case 46: // UploadFailed
            guard let filename = try? reader.string() else { return }
            failTransfers(user: user, filename: filename, "\(user) couldn't send the file.")

        case 50: // UploadDenied
            guard let filename = try? reader.string() else { return }
            let reason = (try? reader.string()) ?? "Denied"
            failTransfers(user: user, filename: filename, "Denied: \(reason)")

        default:
            break
        }
    }

    private func failTransfers(user: String, filename: String, _ reason: String) {
        let ids = transfers.filter {
            $0.result.username == user && $0.result.filename == filename && $0.state.isActive
        }.map(\.id)
        ids.forEach { fail($0, reason) }
    }

    private func updateTransfers(user: String, filename: String, _ change: (inout SlskTransfer) -> Void) {
        for index in transfers.indices
        where transfers[index].result.username == user
            && transfers[index].result.filename == filename
            && transfers[index].state.isActive {
            change(&transfers[index])
        }
    }

    private func acceptSearchResponse(_ data: Data) {
        var reader = SlskReader(data)
        guard let user = try? reader.string(), let token = try? reader.u32(),
              let count = try? reader.u32() else { return }
        let collecting = collectors[token] != nil
        let shown = results.count + pendingResults.count
        guard collecting || (token == searchToken && shown < Self.maxResults) else { return }

        var files: [(String, UInt64, [UInt32: UInt32])] = []
        for _ in 0..<min(count, 5000) {
            guard (try? reader.u8()) != nil,
                  let name = try? reader.string(),
                  let size = try? reader.u64(),
                  (try? reader.string()) != nil,
                  let attributeCount = try? reader.u32() else { break }
            var attributes: [UInt32: UInt32] = [:]
            for _ in 0..<min(attributeCount, 64) {
                guard let key = try? reader.u32(), let value = try? reader.u32() else { break }
                attributes[key] = value
            }
            files.append((name, size, attributes))
        }
        let freeSlots = (try? reader.bool()) ?? false
        let speed = (try? reader.u32()) ?? 0
        let queue = (try? reader.u32()) ?? 0

        let parsed = files.map { name, size, attributes in
            SlskSearchResult(
                username: user,
                filename: name,
                size: size,
                bitrate: attributes[0],
                duration: attributes[1],
                sampleRate: attributes[4],
                bitDepth: attributes[5],
                freeSlots: freeSlots,
                uploadSpeed: speed,
                queueLength: queue
            )
        }
        // Every audio answer, from any search, is kept for a while so GET can
        // offer sources at once for songs that were already seen.
        remember(parsed.filter(\.isAudio))
        if collecting {
            collectors[token]?.append(contentsOf: parsed.prefix(3000))
        } else {
            pendingResults.append(contentsOf: parsed.prefix(Self.maxResults - shown))
            guard resultsFlush == nil else { return }
            resultsFlush = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard let self else { return }
                self.resultsFlush = nil
                guard !self.pendingResults.isEmpty else { return }
                self.results.append(contentsOf: self.pendingResults)
                self.pendingResults = []
            }
        }
    }

    // MARK: File transfers

    private func handleFileConnection(_ socket: SlskSocket, username user: String) async {
        var transferID: UUID?
        do {
            let token = try await socket.readU32()
            guard let transfer = transfers.first(where: {
                $0.token == token && $0.result.username == user && $0.state.isActive
            }) else {
                socket.close()
                return
            }
            transferID = transfer.id
            let id = transfer.id
            let destination = destinationURL(for: transfer.result)

            // Resume after an interruption from what is already on disk.
            let partial = destination.appendingPathExtension("part")
            let existing = (try? FileManager.default.attributesOfItem(atPath: partial.path)[.size] as? UInt64) ?? 0
            let resumeFrom = existing < transfer.size ? existing : 0
            var offset = SlskWriter()
            offset.u64(resumeFrom)
            try await socket.send(offset.data)
            update(id) {
                $0.state = .transferring
                $0.received = resumeFrom
            }

            let flags = stopFlags
            try await Self.receiveFile(from: socket, size: transfer.size, offset: resumeFrom, to: destination,
                                       shouldStop: { flags.contains(id) }) { [weak self] received, speed in
                Task { @MainActor in self?.noteProgress(id, received: received, speed: speed) }
            }
            socket.close()
            pendingProgress[id] = nil
            update(id) {
                $0.received = $0.size
                $0.state = .completed(destination)
            }
            let play = transfers.first(where: { $0.id == id })?.playWhenFinished ?? false
            resumeAttempts[id] = nil
            onDownloadFinished?(destination, play, transferMeta.removeValue(forKey: id))
        } catch {
            socket.close()
            guard let transferID else { return }
            // Paused by you: keep the partial file and wait.
            if transfers.first(where: { $0.id == transferID })?.state == .paused { return }
            // Ask the uploader again and continue from the partial file.
            let attempts = resumeAttempts[transferID, default: 0]
            if attempts < 3, transfers.first(where: { $0.id == transferID })?.state.isActive == true {
                resumeAttempts[transferID] = attempts + 1
                update(transferID) {
                    $0.state = .connecting
                    $0.token = nil
                }
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    await requestDownload(transferID)
                }
            } else {
                fail(transferID, "The transfer was interrupted. Tap to retry.")
            }
        }
    }

    nonisolated private static func receiveFile(
        from socket: SlskSocket,
        size: UInt64,
        offset: UInt64,
        to destination: URL,
        shouldStop: @escaping @Sendable () -> Bool,
        progress: @escaping @Sendable (UInt64, Double) -> Void
    ) async throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = destination.appendingPathExtension("part")
        if offset == 0 || !fileManager.fileExists(atPath: partial.path) {
            fileManager.createFile(atPath: partial.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: partial)
        try handle.truncate(atOffset: offset)
        try handle.seek(toOffset: offset)

        var received: UInt64 = offset
        var reportedAt = Date()
        var bytesSinceReport: UInt64 = 0
        var smoothedSpeed: Double?
        do {
            while received < size {
                if shouldStop() { throw CancellationError() }
                let wanted = Int(min(UInt64(256 * 1024), size - received))
                let chunk = try await socket.receiveSome(maximum: wanted)
                guard !chunk.isEmpty else { continue }
                try handle.write(contentsOf: chunk)
                received += UInt64(chunk.count)
                bytesSinceReport += UInt64(chunk.count)
                let elapsed = Date().timeIntervalSince(reportedAt)
                // Report 4 times a second: every report redraws the screens
                // that show downloads. The speed is an exponential moving
                // average (roughly the last second).
                if elapsed >= 0.25 {
                    let sample = Double(bytesSinceReport) / elapsed
                    let speed = smoothedSpeed.map { $0 + (sample - $0) * min(1, elapsed / 1.0) } ?? sample
                    smoothedSpeed = speed
                    progress(received, speed)
                    reportedAt = Date()
                    bytesSinceReport = 0
                }
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: partial, to: destination)
    }

    // MARK: Helpers

    private static func md5Hex(_ value: String) -> String {
        Insecure.MD5.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func describeLoginFailure(_ reason: String) -> String {
        switch reason {
        case "INVALIDPASS": "Wrong password for this Soulseek username."
        case "INVALIDUSERNAME": "That username isn't allowed on Soulseek."
        case "SVRFULL": "The Soulseek server is full. Try again shortly."
        case "": "Soulseek rejected the login."
        default: "Soulseek rejected the login: \(reason)"
        }
    }
}

/// How many downloads are running, for the tab bar's badge.
@MainActor
final class DownloadBadge: ObservableObject {
    @Published var active = 0
}

/// What catalogue rows watch: each check's result and whether we're signed in.
@MainActor
final class CatalogChecks: ObservableObject {
    @Published var states: [String: SoulseekClient.Availability] = [:]
    @Published var connected = false
}

/// The client without observing it (for rows that only start checks).
private struct SoulseekKey: EnvironmentKey {
    static let defaultValue: SoulseekClient? = nil
}

extension EnvironmentValues {
    var soulseek: SoulseekClient? {
        get { self[SoulseekKey.self] }
        set { self[SoulseekKey.self] = newValue }
    }
}
