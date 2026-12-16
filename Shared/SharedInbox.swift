import Foundation

enum SharedInbox {
    /// Set once in Signing.xcconfig (AFTERWORD_APP_GROUP), which feeds both targets' entitlements and Info.plist.
    static let groupID = Bundle.main.object(forInfoDictionaryKey: "AfterwordAppGroup") as? String ?? "group.com.afterword.app"
    static func directory() throws -> URL {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            throw NSError(domain: "Afterword", code: 1, userInfo: [NSLocalizedDescriptionKey: "The shared container is unavailable. Check App Group signing."])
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
