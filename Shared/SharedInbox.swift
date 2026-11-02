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
}

