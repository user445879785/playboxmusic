import UIKit
import UniformTypeIdentifiers

/// "Playbox Music" in the share sheet: share a song link (Spotify, Apple
/// Music, YouTube…) or a song's name, and Playbox opens and searches for it.
final class ShareViewController: UIViewController {
    private let label = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        label.text = "Opening Playbox Music…"
        label.font = .preferredFont(forTextStyle: .headline)
        label.textAlignment = .center
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24)
        ])
        Task { await handle() }
    }

    private func handle() async {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        var link: URL?
        var text: String?
        for provider in providers {
            if link == nil, provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                link = url
            } else if text == nil, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                      let value = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                text = value
            }
        }
        var components = URLComponents()
        components.scheme = "playbox"
        components.host = "find"
        if let link {
            components.queryItems = [URLQueryItem(name: "url", value: link.absoluteString)]
        } else if let text, !text.isEmpty {
            components.queryItems = [URLQueryItem(name: "text", value: text)]
        } else {
            finish(message: "There's no song or link to look for.")
            return
        }
        guard let url = components.url else { return finish(message: "That couldn't be read.") }
        if openContainingApp(url) {
            extensionContext?.completeRequest(returningItems: nil)
        } else {
            finish(message: "Open Playbox Music to search for it.")
        }
    }

    /// Extensions can't open apps directly; the share sheet's application
    /// object, found up the responder chain, can.
    private func openContainingApp(_ url: URL) -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:], completionHandler: nil)
                return true
            }
            responder = current.next
        }
        return false
    }

    private func finish(message: String) {
        label.text = message
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            extensionContext?.completeRequest(returningItems: nil)
        }
    }
}
