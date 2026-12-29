import EditDayInboxKit
import UIKit
import UniformTypeIdentifiers

/// EditDay in the share sheet. It only copies the files to where the app finds them: no network and no key in here.
final class ShareViewController: UIViewController {
    private let label = UILabel()
    private let button = UIButton(configuration: .borderedProminent())

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textAlignment = .center
        label.text = "Adding"
        button.setTitle("Done", for: .normal)
        button.isEnabled = false
        button.addAction(UIAction { [weak self] _ in self?.extensionContext?.completeRequest(returningItems: nil) }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [label, button])
        stack.axis = .vertical
        stack.spacing = 24
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
        ])
        Task { await add() }
    }

    private func add() async {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        guard let name = Bundle.main.object(forInfoDictionaryKey: "EditDayGroup") as? String,
              let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: name) else {
            return finish("EditDay is not installed correctly.")
        }
        let queue = InboxQueue(folder: group.appendingPathComponent("queue", isDirectory: true))
        var added = 0, problem: String?
        // One after the other: an extension has little memory.
        let start = Date()
        for (i, provider) in providers.enumerated() {
            // A moment apart, so the order they were chosen in stays, whatever copying takes.
            do {
                try await Self.copy(provider, to: queue, at: start.addingTimeInterval(Double(i) / 1000))
                added += 1
            } catch { problem = (error as? InboxError)?.message ?? "A file could not be read." }
            label.text = "Added \(added) of \(providers.count)"
        }
        let files = added == 1 ? "1 file" : "\(added) files"
        finish(added == 0 ? problem ?? "There is nothing EditDay can take." : "Added \(files). Open EditDay to choose the project and send."
            + (problem.map { "\n\($0)" } ?? ""))
    }

    private func finish(_ text: String) {
        label.text = text
        button.isEnabled = true
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    /// The file as it is in the library. It exists only until the handler returns, so it is copied there.
    private static func copy(_ provider: NSItemProvider, to queue: InboxQueue, at time: Date) async throws {
        let type = [UTType.movie, .image].first { provider.hasItemConformingToTypeIdentifier($0.identifier) }
        guard let type else { throw InboxError.file("EditDay takes photos and videos only.") }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                guard let url else { return done.resume(throwing: error ?? InboxError.file("A file could not be read.")) }
                do { try queue.add(url, now: time); done.resume() } catch { done.resume(throwing: error) }
            }
        }
    }
}
