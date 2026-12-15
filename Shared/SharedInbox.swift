import Foundation

enum SharedInbox {
    // Change in BOTH entitlements when registering your own App Group.
    static let groupID = "group.com.euno.app"
    static func directory() throws -> URL {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            throw NSError(domain: "Euno", code: 1, userInfo: [NSLocalizedDescriptionKey: "The shared container is unavailable. Check App Group signing."])
        }
        let url = container.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The name a shared recording is staged under: the sharing app's suggested name
    /// (Voice Memos passes the recording's title) with the source file's extension.
    static func filename(suggested: String?, source: URL) -> String {
        let ext = source.pathExtension
        let fallback = source.lastPathComponent
        guard var name = suggested?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return fallback }
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if ext.isEmpty || name.lowercased().hasSuffix(".\(ext.lowercased())") { return name }
        return "\(name).\(ext)"
    }
}
