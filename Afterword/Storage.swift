import SwiftUI

extension VoiceNote {
    /// Transcribed, measured, and still at its original size.
    var canShrink: Bool { originalName != nil && status == .ready && compacted != true && hasAudio }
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

/// Settings → Storage: the total, what it's made of, and the longest recordings, any of which can be kept as words only.
struct StorageView: View {
    @EnvironmentObject private var library: LibraryStore
    @StateObject private var player = AudioPlayer()
    @State private var use: StorageUse?
    @State private var sizes: [UUID: Int] = [:]
    @State private var letting: VoiceNote?
    @State private var emptying = false

    private var longest: [VoiceNote] {
        Array(library.notes.filter { $0.hasAudio && $0.hasWords && $0.status == .ready }.sorted { $0.duration > $1.duration }.prefix(8))
    }

    var body: some View {
        let longest = self.longest
        CardList(top: 0) {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text(use.map { size($0.total) } ?? " ").font(Theme.Fonts.display).contentTransition(.numericText())
                    bar
                    if let note = progressLine { Text(note).font(.footnote).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 14).padding(.bottom, 14).padding(.horizontal, 2)
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            if !longest.isEmpty {
                Section {
                    ForEach(longest) { note in
                        HStack(spacing: 12) {
                            PlayButton(url: library.audioURL(note), size: 36, quiet: true, player: player)
                            Button { letting = note } label: {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        NoteTitle(note: note).lineLimit(2)
                                        Text("\(note.recordedAt.formatted(.dateTime.month(.abbreviated).day())), \(note.duration.clock)")
                                            .font(.footnote).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 4)
                                    if let bytes = sizes[note.id] { Text(size(bytes)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary) }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Offers to keep only its words")
                        }
                    }
                } header: { SectionLabel("Longest") } footer: { Text("Tap one to keep only its words.").foregroundStyle(.secondary) }
            }
            if !library.trash.isEmpty {
                Section {
                    Button { emptying = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "trash").foregroundStyle(Theme.accent)
                            Text("Empty Recently deleted").foregroundStyle(Theme.ink)
                            Spacer()
                            if let deleted = use?.deleted { Text(size(deleted)).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }
        .edgeFades()
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { player.stop() }
        .task(id: "\(library.shrinkable)|\(library.trash.count)|\(library.notes.filter(\.hasAudio).count)") { await measure() }
        .confirmationDialog("Keep only the words of \u{201C}\(letting?.title ?? "")\u{201D}?", isPresented: Binding(get: { letting != nil }, set: { if !$0 { letting = nil } }),
                            titleVisibility: .visible, presenting: letting) { note in
            Button("Delete the recording", role: .destructive) { player.stop(); Task { await library.keepOnlyWords(note.id) } }
        } message: { note in
            Text("The transcript, topics and your thoughts stay. The recording is deleted from this iPhone and can't be brought back.")
        }
        .confirmationDialog("Delete \(library.trash.count) \(library.trash.count == 1 ? "note" : "notes") for good?", isPresented: $emptying, titleVisibility: .visible) {
            Button("Delete for good", role: .destructive) { library.purge(Set(library.trash.map(\.id))) }
        } message: { Text("Their recordings, transcripts and reflections can't be brought back.") }
    }

    private var parts: [(name: String, bytes: Int, color: Color)] {
        guard let use else { return [] }
        return [("Recordings", use.recordings + use.waiting, Theme.accentFill), ("Words", use.other, Theme.accent.opacity(0.45)), ("Deleted", use.deleted, Theme.ink3.opacity(0.5))]
            .filter { $0.1 > 0 }
    }

    private var bar: some View {
        let total = Double(max(1, parts.reduce(0) { $0 + $1.bytes }))
        return VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.name) { part in
                        part.color.frame(width: max(5, (geo.size.width - 2 * Double(parts.count - 1)) * Double(part.bytes) / total))
                    }
                }
            }
            .frame(height: 14).background(Theme.line).clipShape(RoundedRectangle(cornerRadius: 4))
            WrapLayout(spacing: 14) {
                ForEach(parts, id: \.name) { part in
                    HStack(spacing: 6) {
                        Circle().fill(part.color).frame(width: 9, height: 9)
                        Text(part.name)
                        Text(size(part.bytes)).foregroundStyle(.secondary)
                    }
                    .font(.footnote).fixedSize()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var progressLine: String? {
        let left = library.shrinkable
        return left > 0 ? "Making \(left) \(left == 1 ? "recording" : "recordings") smaller." : nil
    }

    private func size(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file)) }

    private func measure() async {
        use = await library.storageUse()
        let files = longest.map { ($0.id, library.audioURL($0)) }
        sizes = await Task.detached(priority: .userInitiated) {
            Dictionary(files.map { id, url in (id, (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }, uniquingKeysWith: { a, _ in a })
        }.value
    }
}
