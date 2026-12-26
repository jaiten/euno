import SwiftUI

/// Settings: how recordings play, your data (backup, export, Apple Health), and Recently deleted.
struct SettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var health = HealthSync.shared
    @State private var rate = Playback.rate
    @State private var skipSilence = Playback.skipSilence
    @State private var includeAudio = true
    @State private var exporting = false
    @State private var backup: BackupDocument?
    @State private var restoring = false
    @State private var healthNote: String?
    @State private var sendingPast = false
    @AppStorage(WeekStart.key) private var weekStart = 0

    var body: some View {
        NavigationStack {
            CardList {
                Section {
                    Picker(selection: $weekStart) {
                        Text("Region default (\(WeekStart.dayName(WeekStart.regionDay)))").tag(0)
                        ForEach([2, 1, 7], id: \.self) { Text(WeekStart.dayName($0)).tag($0) }
                    } label: { Label("Week starts on", systemImage: "calendar") }
                    .onChange(of: weekStart) { _, _ in library.objectWillChange.send() }
                } header: { SectionLabel("Weeks") } footer: {
                    Text("Weeks run \(WeekStart.range). Week summaries on Home and in History follow this, and are rewritten for the new weeks.").foregroundStyle(.secondary)
                }

                Section {
                    Picker(selection: $rate) {
                        ForEach(Playback.speeds.sorted(), id: \.self) { Text(Playback.label($0)).tag($0) }
                    } label: { Label("Speed", systemImage: "gauge.with.dots.needle.50percent") }
                    Toggle(isOn: $skipSilence) { Label("Skip silences", systemImage: "forward.end.alt") }
                } header: { SectionLabel("Playback") } footer: {
                    Text("Skip silences jumps over long pauses. You can also tap the speed next to any player.").foregroundStyle(.secondary)
                }

                Section {
                    Toggle(isOn: Binding(get: { includeAudio }, set: { includeAudio = $0 })) {
                        Label("Include recordings", systemImage: "waveform")
                    }
                    Button {
                        backup = BackupDocument(wrapper: library.backupWrapper(includeAudio: includeAudio)); exporting = true
                    } label: { Label("Back up to Files", systemImage: "externaldrive.badge.icloud") }
                    ShareLink(item: Backup.markdown(notes: library.notes, checkIns: library.checkIns),
                              preview: SharePreview("Afterword notes")) {
                        Label("Share everything as text", systemImage: "doc.plaintext")
                    }
                    Button { restoring = true } label: { Label("Restore from a backup", systemImage: "arrow.counterclockwise") }
                } header: { SectionLabel("Backup & export") } footer: {
                    Text("A backup is a folder: a readable Afterword.md with every reflection and transcript, your check-ins as a spreadsheet, and the recordings. Save it to iCloud Drive to keep it off this iPhone. Restoring adds what's missing and never overwrites. Your iPhone's iCloud Backup includes Afterword too.")
                        .foregroundStyle(.secondary)
                }

                Section {
                    Toggle(isOn: Binding(get: { health.enabled }, set: { on in
                        if on { Task { if await health.turnOn() { healthNote = nil } } } else { health.enabled = false }
                    })) { Label("Save check-ins to Health", systemImage: "heart.text.square") }
                    .disabled(!health.available)
                    if health.enabled {
                        Button {
                            sendingPast = true
                            Task {
                                let count = await health.saveAll(library.checkIns)
                                healthNote = "Saved \(count) \(count == 1 ? "check-in" : "check-ins") to Health."
                                sendingPast = false
                            }
                        } label: {
                            HStack { Label("Send past check-ins", systemImage: "clock.arrow.circlepath"); Spacer(); if sendingPast { ProgressView() } }
                        }
                        .disabled(sendingPast || library.checkIns.isEmpty)
                    }
                    if let note = healthNote ?? health.lastError { Text(note).font(.footnote).foregroundStyle(.secondary) }
                } header: { SectionLabel("Apple Health") } footer: {
                    Text("Each check-in becomes a State of Mind in Health: how pleasant it felt, its words, and what you were doing. Afterword never reads your health data.")
                        .foregroundStyle(.secondary)
                }

                Section {
                    NavigationLink { RecentlyDeletedView() } label: {
                        HStack {
                            Label("Recently deleted", systemImage: "trash")
                            Spacer()
                            if !library.trash.isEmpty { Text("\(library.trash.count)").foregroundStyle(.secondary) }
                        }
                    }
                    NavigationLink { DuplicatesView() } label: { Label("Duplicates", systemImage: "square.on.square") }
                    NavigationLink { StorageView() } label: { Label("Storage", systemImage: "internaldrive") }
                } footer: { Text("Recently deleted keeps notes for 30 days.").foregroundStyle(.secondary) }
            }
            .listStyle(.insetGrouped)
            .edgeFades()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
            .onChange(of: rate) { Playback.rate = rate }
            .onChange(of: skipSilence) { Playback.skipSilence = skipSilence }
            .fileExporter(isPresented: $exporting, document: backup, contentType: .folder,
                          defaultFilename: Backup.folderName()) { result in
                if case .success = result { library.message = "Backup saved." }
                if case .failure(let error) = result { library.message = "Couldn't save the backup: \(error.localizedDescription)" }
                backup = nil
            }
            .fileImporter(isPresented: $restoring, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { library.restoreBackup(from: url) }
            }
        }
        .tint(Theme.accent)
    }
}

/// Notes you deleted in the last 30 days: bring one back, or delete it for good.
struct RecentlyDeletedView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var confirmEmpty = false
    @State private var purging: VoiceNote?

    var body: some View {
        CardList {
            if library.trash.isEmpty {
                ContentUnavailableView("Nothing deleted", systemImage: "trash",
                                       description: Text("Notes you delete stay here for 30 days, in case you change your mind."))
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(library.trash) { note in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(note.title).font(.system(.headline, design: .serif, weight: .medium)).lineLimit(2)
                            Text(daysLeft(note) + " · " + note.recordedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        .swipeActions(edge: .leading) {
                            Button { withAnimation { library.restore(note.id) } } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
                                .tint(Theme.Palette.sage)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { purging = note } label: { Label("Delete", systemImage: "trash") }
                        }
                        .contextMenu {
                            Button { library.restore(note.id) } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
                            Button(role: .destructive) { purging = note } label: { Label("Delete now", systemImage: "trash") }
                        }
                    }
                } footer: { Text("Swipe right to restore, left to delete for good.").foregroundStyle(.secondary) }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Recently deleted")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !library.trash.isEmpty {
                Button("Delete all", role: .destructive) { confirmEmpty = true }.tint(Theme.destructive)
            }
        }
        .confirmationDialog("Delete \(library.trash.count) \(library.trash.count == 1 ? "note" : "notes") for good?",
                            isPresented: $confirmEmpty, titleVisibility: .visible) {
            Button("Delete for good", role: .destructive) { library.purge(Set(library.trash.map(\.id))) }
        } message: { Text("Their recordings, transcripts and reflections can't be brought back.") }
        .confirmationDialog("Delete “\(purging?.title ?? "")” for good?", isPresented: Binding(get: { purging != nil }, set: { if !$0 { purging = nil } }),
                            titleVisibility: .visible) {
            Button("Delete for good", role: .destructive) { if let note = purging { library.purge([note.id]) } }
        } message: { Text("This can't be undone.") }
    }

    private func daysLeft(_ note: VoiceNote) -> String {
        let left = LibraryStore.keepDeletedFor - Date().timeIntervalSince(note.deletedAt ?? Date())
        let days = max(1, Int((left / 86_400).rounded(.up)))
        return "\(days) \(days == 1 ? "day" : "days") left"
    }
}
