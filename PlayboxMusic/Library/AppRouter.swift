import Foundation

/// Requests from outside the page you're on: a link shared from another
/// app, Siri or a Shortcut asking to search for something.
@MainActor
final class AppRouter: ObservableObject {
    static let shared = AppRouter()

    /// Words to search for; the Search page picks them up and clears them.
    @Published var search: String?
    /// The dock tab to show.
    @Published var tab: String?
    @Published var notice: String?

    /// Handles playbox:// links: find?url=… (a song link from another app),
    /// search?q=…, and play / shuffle shortcuts.
    func open(_ url: URL) {
        guard url.scheme == "playbox" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value }
        switch url.host {
        case "search":
            if let q = value("q"), !q.isEmpty { show(search: q) }
        case "find":
            if let link = value("url").flatMap(URL.init(string:)) {
                Task { await find(link) }
            } else if let text = value("text") {
                Task { await find(text: text) }
            }
        case "shuffle":
            let library = MusicLibrary.shared
            MusicPlayer.shared.playShuffled(library.tracks)
        default:
            break
        }
    }

    func show(search words: String) {
        tab = "search"
        search = words
    }

    /// Text shared from another app: a link if it has one, else the words.
    func find(text: String) async {
        if let link = SongLink.firstURL(in: text) {
            await find(link)
        } else {
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { show(search: words) }
        }
    }

    func find(_ link: URL) async {
        notice = "Looking up the link…"
        if let song = await SongLink.resolve(link) {
            notice = nil
            show(search: song)
        } else {
            notice = "That link couldn't be read."
        }
    }
}

/// Turns a song link from Spotify, Apple Music, YouTube, Deezer, Tidal and
/// others into "Artist Title" to search for.
enum SongLink {
    static func firstURL(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        return detector?.firstMatch(in: text, options: [], range: range)?.url
    }

    static func resolve(_ link: URL) async -> String? {
        if let found = await odesli(link) { return found }
        return await oEmbed(link)
    }

    /// song.link knows most music services.
    private static func odesli(_ link: URL) async -> String? {
        struct Response: Decodable {
            struct Entity: Decodable { let title: String?; let artistName: String? }
            let entityUniqueId: String?
            let entitiesByUniqueId: [String: Entity]?
        }
        var components = URLComponents(string: "https://api.song.link/v1-alpha.1/links")
        components?.queryItems = [URLQueryItem(name: "url", value: link.absoluteString)]
        guard let url = components?.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let id = decoded.entityUniqueId, let entity = decoded.entitiesByUniqueId?[id],
              let title = entity.title else { return nil }
        return [entity.artistName, title].compactMap { $0 }.joined(separator: " ")
    }

    /// The page's own title, for YouTube and anything song.link doesn't know.
    private static func oEmbed(_ link: URL) async -> String? {
        struct Response: Decodable { let title: String?; let author_name: String? }
        let host = link.host ?? ""
        let endpoint: String
        if host.contains("youtube") || host.contains("youtu.be") {
            endpoint = "https://www.youtube.com/oembed"
        } else if host.contains("spotify") {
            endpoint = "https://open.spotify.com/oembed"
        } else {
            return nil
        }
        var components = URLComponents(string: endpoint)
        components?.queryItems = [URLQueryItem(name: "url", value: link.absoluteString), URLQueryItem(name: "format", value: "json")]
        guard let url = components?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let title = decoded.title else { return nil }
        // "Artist - Song (Official Video)" → "Artist Song".
        let cleaned = MusicText.clean(title)
        if title.contains(" - ") { return cleaned }
        // YouTube's channel is usually the artist ("Artist - Topic", "ArtistVEVO").
        let channel = decoded.author_name?
            .replacingOccurrences(of: " - Topic", with: "")
            .replacingOccurrences(of: "VEVO", with: "")
            .trimmingCharacters(in: .whitespaces)
        return [channel, cleaned].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}
