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
        status.font = .preferredFont(forTextStyle: .headline); status.adjustsFontForContentSizeCategory = true
        status.text = "Saving recordings to Afterword…"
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
        for (index, provider) in providers.enumerated() {
            if providers.count > 1 { status.text = "Saving \(index + 1) of \(providers.count) to Afterword…" }
            guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .audio) == true }) else {
                failed += 1; continue
            }
            let suggested = provider.suggestedName
            do {
                let inbox = try SharedInbox.directory()
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                        do {
                            if let error { throw error }
                            guard let url else { throw CocoaError(.fileReadUnknown) }
                            // Copy inside the callback: provider URLs expire when it returns.
                            // Each recording gets its own folder so it keeps its Voice Memos name;
                            // the folder is published atomically so the app never sees a partial copy.
                            let folder = UUID().uuidString
                            let pending = inbox.appendingPathComponent(".\(folder)", isDirectory: true)
                            try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
                            try FileManager.default.copyItem(at: url, to: pending.appendingPathComponent(SharedInbox.filename(suggested: suggested, source: url)))
                            try FileManager.default.moveItem(at: pending, to: inbox.appendingPathComponent(folder, isDirectory: true))
                            continuation.resume()
                        } catch { continuation.resume(throwing: error) }
                    }
                }
                saved += 1
            } catch { failed += 1 }
        }
        let noun = saved == 1 ? "recording" : "recordings"
        if failed == 0, saved > 0 {
            status.text = "Saved \(saved) \(noun). \(saved == 1 ? "It'll" : "They'll") be in Afterword the next time you open it."
            done.isHidden = false
            try? await Task.sleep(for: .seconds(1.5))
            close()
        } else {
            status.text = "Saved \(saved) \(noun). \(failed) \(failed == 1 ? "item wasn't" : "items weren't") audio Afterword could save."
            done.isHidden = false
        }
    }
    @objc private func close() { extensionContext?.completeRequest(returningItems: nil) }
}
