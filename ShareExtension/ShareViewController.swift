import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let status = UILabel()
    private let done = UIButton(type: .system)
    private var started = false
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        status.numberOfLines = 0; status.textAlignment = .center
        status.text = "Saving recordings to Euno…"
        done.setTitle("Done", for: .normal)
        done.addTarget(self, action: #selector(close), for: .touchUpInside)
        done.isHidden = true
        let stack = UIStackView(arrangedSubviews: [status, done])
        stack.axis = .vertical; stack.spacing = 24; stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
        ])
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }; started = true
        Task { await receive() }
    }
    @MainActor private func receive() async {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        var saved = 0, failed = 0
        for provider in providers {
            guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .audio) == true }) else {
                failed += 1; continue
            }
            do {
                let inbox = try SharedInbox.directory()
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                        do {
                            if let error { throw error }
                            guard let url else { throw CocoaError(.fileReadUnknown) }
                            // Copy inside the callback: provider URLs expire when it returns.
                            let name = "\(UUID().uuidString)-\(url.lastPathComponent)"
                            let pending = inbox.appendingPathComponent(".\(name)")
                            try FileManager.default.copyItem(at: url, to: pending)
                            try FileManager.default.moveItem(at: pending, to: inbox.appendingPathComponent(name))
                            continuation.resume()
                        } catch { continuation.resume(throwing: error) }
                    }
                }
                saved += 1
            } catch { failed += 1 }
        }
        status.text = "Saved \(saved) recordings.\(failed > 0 ? " \(failed) attachments could not be saved." : "") Open Euno to import them."
        done.isHidden = false
    }
    @objc private func close() { extensionContext?.completeRequest(returningItems: nil) }
}

