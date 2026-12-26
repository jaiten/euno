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
        let all = notes.sorted { $0.duration < $1.duration }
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
        return groups.filter { $0.count > 1 }.map { group in
            let best = group.sorted { worth($0) != worth($1) ? worth($0) > worth($1) : $0.importedAt < $1.importedAt }
            return DuplicateGroup(keep: best[0].id, extras: best.dropFirst().map(\.id))
        }
    }

    /// Which copy to keep: the one you've put the most into, then the one the AI has read.
    private func worth(_ note: VoiceNote) -> Int {
        (note.reflection.isEmpty ? 0 : 16) + (note.mood == .unassigned ? 0 : 8) + (replies(to: note.id).isEmpty ? 0 : 4)
            + (note.insight?.isDeep == true ? 2 : 0) + (note.status == .ready ? 1 : 0)
    }
}

/// Settings → Duplicates: recordings that came in more than once, and one button to tidy them.
struct DuplicatesView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var groups: [DuplicateGroup]?
    @State private var progress = 0.0
    @State private var tidied: Int?

    private var extras: Int { groups?.reduce(0) { $0 + $1.extras.count } ?? 0 }

    var body: some View {
        CardList {
            if let groups, !groups.isEmpty {
                Section {
                    Button("Move \(extras) extra \(extras == 1 ? "copy" : "copies") to Recently deleted") {
                        tidied = library.mergeDuplicates(groups)
                        self.groups = nil
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.accent)
                } footer: {
                    Text("One of each stays, with anything you added to the others. Extra copies can be restored for 30 days.").foregroundStyle(.secondary)
                }
                Section {
                    ForEach(groups) { group in
                        if let note = library.notes.first(where: { $0.id == group.keep }) {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(note.title).font(.system(.headline, design: .serif, weight: .medium)).lineLimit(2)
                                    Text(note.recordedAt.formatted(date: .abbreviated, time: .shortened)).font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Text("\(group.extras.count + 1) copies").font(.subheadline).foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            } else if groups != nil {
                ContentUnavailableView("No duplicates", systemImage: "checkmark.circle",
                                       description: Text(tidied.map { "\($0) extra \($0 == 1 ? "copy" : "copies") moved to Recently deleted." }
                                                         ?? "Every recording is here once."))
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
        .navigationTitle("Duplicates")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: groups == nil) {
            guard groups == nil else { return }
            let found = await library.findDuplicates { progress = $0 }
            if !Task.isCancelled { groups = found }
        }
    }
}
