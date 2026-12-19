import SwiftUI

extension VoiceNote {
    /// Transcribed, measured, and still at its original size.
    var canShrink: Bool { originalName != nil && status == .ready && compacted != true }
}

extension LibraryStore {
    /// How many recordings are waiting to be made smaller.
    var shrinkable: Int { notes.reduce(0) { $0 + ($1.canShrink ? 1 : 0) } }
}

/// What Afterword keeps on the phone, in bytes.
struct StorageUse: Equatable {
    var recordings = 0, deleted = 0, waiting = 0, other = 0
    var total: Int { recordings + deleted + waiting + other }

    static func measure(root: URL, audio: URL, inboxes: [URL], temporary: URL, trashFiles: Set<String>) -> StorageUse {
        var use = StorageUse()
        for file in files(in: audio) {
            if trashFiles.contains(file.url.lastPathComponent) { use.deleted += file.size } else { use.recordings += file.size }
        }
        use.waiting = inboxes.reduce(0) { $0 + files(in: $1).reduce(0) { $0 + $1.size } }
        let everything = files(in: root).reduce(0) { $0 + $1.size }
        let inRoot = inboxes.filter { $0.path.hasPrefix(root.path) }.reduce(0) { $0 + files(in: $1).reduce(0) { $0 + $1.size } }
        use.other = max(0, everything - use.recordings - use.deleted - inRoot) + files(in: temporary).reduce(0) { $0 + $1.size }
        return use
    }

    static func files(in folder: URL) -> [(url: URL, size: Int)] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return [] }
        return walk.compactMap { item in
            guard let url = item as? URL, let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            return (url, values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
    }

    /// Removes what an interrupted run left behind: uncompressed transcription pieces (earlier versions wrote a
    /// whole recording's worth, about 690 MB an hour, and lost track of them if iOS closed the app) and half-made
    /// small copies. Nothing else is touched: a folder holding anything but pieces may be an unsaved recording.
    @discardableResult static func removeLeftovers(temporary: URL, audio: URL, olderThan age: TimeInterval = 60) -> Int {
        let fm = FileManager.default
        // Anything newer may be in use right now.
        func old(_ url: URL) -> Bool {
            guard let changed = try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date else { return false }
            return Date().timeIntervalSince(changed) >= age
        }
        var freed = 0
        func remove(_ url: URL, _ size: Int) { if (try? fm.removeItem(at: url)) != nil { freed += size } }
        for entry in (try? fm.contentsOfDirectory(at: temporary, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
            let name = entry.deletingPathExtension().lastPathComponent
            guard UUID(uuidString: name) != nil, old(entry) else { continue }
            let inside = files(in: entry)
            if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                guard inside.allSatisfy({ $0.url.pathExtension == "caf" && old($0.url) }) else { continue }
                remove(entry, inside.reduce(0) { $0 + $1.size })
            } else if entry.pathExtension == "caf" {
                remove(entry, (try? entry.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        for file in files(in: audio) where file.url.lastPathComponent.hasSuffix(".compact.m4a") && old(file.url) { remove(file.url, file.size) }
        return freed
    }

    /// Once per launch.
    @MainActor private static var cleaned = false
    @MainActor static func cleanUp(_ library: LibraryStore) async {
        guard !cleaned else { return }
        cleaned = true
        let audio = library.audioDirectory
        await Task.detached(priority: .userInitiated) {
            _ = removeLeftovers(temporary: FileManager.default.temporaryDirectory, audio: audio)
        }.value
    }
}

/// Settings → Storage: what takes up space, and what's still to be made smaller.
struct StorageView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var use: StorageUse?

    var body: some View {
        CardList {
            Section {
                row("Recordings", use?.recordings)
                if let deleted = use?.deleted, deleted > 0 { row("Recently deleted", deleted) }
                if let waiting = use?.waiting, waiting > 0 { row("Waiting to be imported", waiting) }
                row("Transcripts and everything else", use?.other)
                row("Total", use?.total).fontWeight(.semibold)
            } footer: {
                Text(footer).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: library.shrinkable) { use = await library.storageUse() }
    }

    private var footer: String {
        let left = library.shrinkable
        let queued = library.notes.filter { $0.status == .queued || $0.status == .processing }.count
        if left > 0 { return "Making \(left) \(left == 1 ? "recording" : "recordings") smaller while Afterword is open." }
        if queued > 0 { return "Recordings are made smaller once they're transcribed. \(queued) still to go." }
        return "Recordings are kept at voice quality, about 18 MB an hour."
    }

    private func row(_ title: String, _ bytes: Int?) -> some View {
        HStack {
            Text(title)
            Spacer()
            if let bytes { Text(Int64(bytes).formatted(.byteCount(style: .file))).foregroundStyle(.secondary).monospacedDigit() }
            else { ProgressView() }
        }
    }
}
