import SwiftUI

extension VoiceNote {
    /// Whether this note came from the file with this digest, or already stands in for a copy of it.
    func has(digest other: String) -> Bool { digest == other || otherDigests?.contains(other) == true }
}

/// One recording that's in the library more than once: the note to keep, and the extra copies.
struct DuplicateGroup: Identifiable, Equatable {
    var keep: UUID
    var extras: [UUID]
    var id: UUID { keep }
}

extension LibraryStore {
    func recording(_ note: VoiceNote) -> SoundPrints.Recording {
        .init(url: audioURL(note), duration: note.duration, key: note.digest)
    }

    /// Finds recordings that are in the library more than once, by how they sound.
    func findDuplicates(progress: (Double) -> Void = { _ in }) async -> [DuplicateGroup] {
        await untilLoaded()
        let all = notes.filter(\.hasAudio).sorted { $0.duration < $1.duration }
        var groups: [[VoiceNote]] = []
        // Sorted by length, so only the groups at the end can still be the same length.
        for (done, note) in all.enumerated() {
            if Task.isCancelled { return [] }
            if done % 10 == 0 { progress(Double(done) / Double(all.count)) }
            let near = groups.indices.reversed().prefix { note.duration - groups[$0][0].duration <= SoundPrint.lengthTolerance }
            if let found = await soundPrints.match(for: recording(note), in: near.map { recording(groups[$0][0]) }) {
                groups[Array(near)[found]].append(note)
            } else {
                groups.append([note])
            }
        }
        return groups.filter { $0.count > 1 }.compactMap { group in
            let best = group.sorted { worth($0) != worth($1) ? worth($0) > worth($1) : $0.importedAt < $1.importedAt }
            let extras = best.dropFirst().filter { !NotDuplicates.contains(best[0], $0) }
            return extras.isEmpty ? nil : DuplicateGroup(keep: best[0].id, extras: extras.map(\.id))
        }
    }

    /// Which copy to keep: the one you've put the most into, then the one the AI has read.
    private func worth(_ note: VoiceNote) -> Int {
        (note.reflection.isEmpty ? 0 : 16) + (note.mood == .unassigned ? 0 : 8) + (replies(to: note.id).isEmpty ? 0 : 4)
            + (note.insight?.isDeep == true ? 2 : 0) + (note.status == .ready ? 1 : 0)
    }
}

/// Recordings you said only sound alike, by their files, so they're not offered again.
enum NotDuplicates {
    private static let key = "notDuplicates"
    private static func pair(_ a: VoiceNote, _ b: VoiceNote) -> String { [a.digest, b.digest].sorted().joined(separator: "|") }
    static func contains(_ a: VoiceNote, _ b: VoiceNote, defaults: UserDefaults = .standard) -> Bool {
        (defaults.stringArray(forKey: key) ?? []).contains(pair(a, b))
    }
    static func add(_ notes: [VoiceNote], defaults: UserDefaults = .standard) {
        var pairs = Set(defaults.stringArray(forKey: key) ?? [])
        for (i, a) in notes.enumerated() { for b in notes.dropFirst(i + 1) { pairs.insert(pair(a, b)) } }
        defaults.set(pairs.sorted(), forKey: key)
    }
}

/// Settings → Duplicates: both copies side by side, which one stays, and either one to play before you decide.
struct DuplicatesView: View {
    @EnvironmentObject private var library: LibraryStore
    @StateObject private var player = AudioPlayer()
    @State private var groups: [DuplicateGroup]?
    @State private var progress = 0.0
    @State private var tidied = 0

    private var extras: Int { groups?.reduce(0) { $0 + $1.extras.count } ?? 0 }

    var body: some View {
        CardList {
            if let groups, !groups.isEmpty {
                ForEach(groups) { group in Section { card(group) } }
                Section {
                    if groups.count > 1 {
                        Button("Tidy up all \(groups.count)") { tidy(groups) }.fontWeight(.semibold).foregroundStyle(Theme.accent)
                    }
                } footer: { Text("Copies wait 30 days in Recently deleted.").foregroundStyle(.secondary) }
            } else if groups != nil {
                ContentUnavailableView("No duplicates", systemImage: "checkmark.circle",
                                       description: Text(tidied > 0 ? "\(tidied) extra \(tidied == 1 ? "copy" : "copies") moved to Recently deleted."
                                                         : "Every recording is here once."))
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Listening for duplicates…")
                        ProgressView(value: progress).tint(Theme.accent)
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .listSectionSpacing(14)
        .edgeFades()
        .navigationTitle("Duplicates")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { player.stop() }
        .task {
            guard groups == nil else { return }
            let found = await library.findDuplicates { progress = $0 }
            if !Task.isCancelled { groups = found }
        }
    }

    @ViewBuilder private func card(_ group: DuplicateGroup) -> some View {
        let byID = Dictionary(library.notes.filter { $0.id == group.keep || group.extras.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if let keep = byID[group.keep] {
            let copies = group.extras.compactMap { byID[$0] }
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(keep.title).font(.system(.title3, design: .serif, weight: .semibold)).lineLimit(2)
                    Text("\(keep.recordedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute())), \(keep.duration.clock)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 10) {
                    side(keep, stays: true, other: copies.first)
                    if let first = copies.first { side(first, stays: false, other: keep) }
                }
                .fixedSize(horizontal: false, vertical: true)
                if copies.count > 1 { Text("And \(copies.count - 1) more like it.").font(.footnote).foregroundStyle(.secondary) }
                HStack(spacing: 8) {
                    Button("Tidy up") { tidy([group]) }.buttonStyle(PillButtonStyle(filled: true))
                    Button("Not the same") {
                        NotDuplicates.add([keep] + copies); player.stop()
                        withAnimation { groups?.removeAll { $0.id == group.id } }
                    }
                    .buttonStyle(PillButtonStyle())
                }
            }
            .padding(.vertical, 8)
        }
    }

    private func side(_ note: VoiceNote, stays: Bool, other: VoiceNote?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(stays ? "Stays" : "Goes").font(.subheadline.weight(.semibold)).foregroundStyle(stays ? Theme.accent : Theme.ink2)
            PlayButton(url: library.audioURL(note), size: 38, player: player)
            Text(has(note)).font(.subheadline)
            if let detail = detail(note, other) { Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(3) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(stays ? Theme.accentFill : Theme.line, lineWidth: stays ? 2 : 1) }
    }

    /// What you'd care about losing, first.
    private func has(_ note: VoiceNote) -> String {
        if !note.reflection.isEmpty { return "Has your thoughts" }
        if note.mood != .unassigned { return "Has your feeling" }
        return note.insight?.isDeep == true ? "Reflected on" : "Nothing added"
    }
    private func detail(_ note: VoiceNote, _ other: VoiceNote?) -> String? {
        if note.title != other?.title { return "Named \(note.title)" }
        let topics = note.insight?.threads?.count ?? 0
        return topics > 0 ? "\(topics) \(topics == 1 ? "topic" : "topics")" : "Added \(note.importedAt.formatted(.dateTime.month(.abbreviated).day()))"
    }

    private func tidy(_ chosen: [DuplicateGroup]) {
        player.stop()
        let moved = library.mergeDuplicates(chosen)
        tidied += moved
        // One that's being worked on right now stays on the list.
        let left = Set(library.notes.map(\.id))
        withAnimation { groups?.removeAll { group in !group.extras.contains(where: left.contains) } }
    }
}
