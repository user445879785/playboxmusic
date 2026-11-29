import Foundation
import UserNotifications

/// Songs you're looking for that nobody shares yet: each one is searched
/// again every 15 minutes while Playbox is open, and new files are
/// counted (with a notification when Playbox is in the background).
@MainActor
final class Wishlist: ObservableObject {
    struct Item: Codable, Identifiable, Equatable {
        var id = UUID()
        var term: String
        var added = Date()
        var lastChecked: Date?
        /// Files already seen, so only new ones are counted.
        var seen: [String] = []
        /// New files since you last looked.
        var newCount = 0

        var due: Bool { lastChecked.map { Date().timeIntervalSince($0) > 15 * 60 } ?? true }
    }

    @Published private(set) var items: [Item] = []
    /// The latest results for each entry (kept while the app is open).
    @Published private(set) var found: [UUID: [SlskSearchResult]] = [:]

    private let key = "soulseek.wishlist"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([Item].self, from: data) {
            items = saved
        }
    }

    var unread: Int { items.reduce(0) { $0 + $1.newCount } }

    func add(_ term: String) {
        let clean = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !items.contains(where: { $0.term.caseInsensitiveCompare(clean) == .orderedSame }) else { return }
        items.insert(Item(term: clean), at: 0)
        save()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        found[id] = nil
        save()
    }

    func markRead(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].newCount > 0 else { return }
        items[index].newCount = 0
        save()
    }

    func record(_ results: [SlskSearchResult], for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let firstCheck = items[index].lastChecked == nil
        let seen = Set(items[index].seen)
        let fresh = results.filter { !seen.contains($0.id) }
        items[index].lastChecked = Date()
        items[index].seen = Array((items[index].seen + fresh.map(\.id)).suffix(3000))
        if !firstCheck { items[index].newCount += fresh.count }
        found[id] = results.sorted {
            if $0.freeSlots != $1.freeSlots { return $0.freeSlots }
            return $0.uploadSpeed > $1.uploadSpeed
        }
        save()
        if !firstCheck, !fresh.isEmpty { notify(items[index].term, count: fresh.count) }
    }

    private func notify(_ term: String, count: Int) {
        let content = UNMutableNotificationContent()
        content.title = "Found on Soulseek"
        content.body = "\(count) new file\(count == 1 ? "" : "s") for \u{201C}\(term)\u{201D}"
        content.sound = .default
        let request = UNNotificationRequest(identifier: "wishlist." + term, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: key) }
    }
}
