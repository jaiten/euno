import CoreTransferable
import SwiftUI

/// Settings: one line each, with what it's set to on the right.
struct SettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var health = HealthSync.shared
    // Redraws the Reminders row when one is turned on.
    @ObservedObject private var reminder = CheckInReminder.shared
    @State private var rate = Playback.rate
    @State private var skipSilence = Playback.skipSilence
    @State private var autoplay = Playback.autoplay
    @State private var includeAudio = true
    @State private var exporting = false
    @State private var backup: BackupDocument?
    @State private var restoring = false
    @State private var stored: Int?
    @State private var notice: String?
    @AppStorage(WeekStart.key) private var weekStart = 0
    @AppStorage("lastBackup") private var lastBackup = 0.0

    var body: some View {
        NavigationStack {
            CardList {
                Section {
                    NavigationLink { RemindersView() } label: { row("Reminders", "bell", RemindersView.summary) }
                    Picker(selection: $weekStart) {
                        Text("Region (\(WeekStart.dayName(WeekStart.regionDay)))").tag(0)
                        ForEach([2, 1, 7], id: \.self) { Text(WeekStart.dayName($0)).tag($0) }
                    } label: { row("Week starts", "calendar") }
                    .tint(Theme.ink2)
                    .onChange(of: weekStart) { _, _ in library.objectWillChange.send() }
                }
                Section {
                    Toggle(isOn: $autoplay) { row("Play notes when opened", "play") }
                    Picker(selection: $rate) {
                        ForEach(Playback.speeds.sorted(), id: \.self) { Text(Playback.label($0)).tag($0) }
                    } label: { row("Speed", "gauge.with.dots.needle.50percent") }
                    .tint(Theme.ink2)
                    Toggle(isOn: $skipSilence) { row("Skip silences", "forward.end") }
                } header: { SectionLabel("Playback") }
                Section {
                    Button {
                        backup = BackupDocument(wrapper: library.backupWrapper(includeAudio: includeAudio)); exporting = true
                    } label: {
                        row("Back up now", "square.and.arrow.down",
                            lastBackup == 0 ? "Never" : Date(timeIntervalSince1970: lastBackup).formatted(.dateTime.month(.abbreviated).day()))
                    }
                    .buttonStyle(.plain)
                    Toggle(isOn: $includeAudio) { row("Include recordings", "waveform") }
                    Button { restoring = true } label: { row("Restore", "arrow.uturn.backward") }.buttonStyle(.plain)
                    ShareLink(item: NotesExport(notes: library.notes, checkIns: library.checkIns), preview: SharePreview("Afterword notes")) {
                        row("Share as text", "doc.plaintext")
                    }
                    .buttonStyle(.plain)
                    if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                } header: { SectionLabel("Backup") }
                Section {
                    NavigationLink { HealthView() } label: { row("Apple Health", "heart", health.enabled ? "On" : "Off") }
                    NavigationLink { ProgressDetailView(embedded: true) } label: { row("AI use", "sparkle", "\(AIAllowance.usedToday()) today") }
                    NavigationLink { StorageView() } label: { row("Storage", "internaldrive", stored.map { Int64($0).formatted(.byteCount(style: .file)) } ?? "") }
                    NavigationLink { RecentlyDeletedView() } label: { row("Recently deleted", "trash", library.trash.isEmpty ? "" : "\(library.trash.count)") }
                    NavigationLink { DuplicatesView() } label: { row("Duplicates", "square.on.square") }
                }
                Section { NavigationLink { HelpView() } label: { row("Help and privacy", "questionmark.circle") } }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(18)
            .edgeFades()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
            .task(id: library.trash.count) { stored = await library.storageUse().total }
            .onChange(of: rate) { Playback.rate = rate }
            .onChange(of: skipSilence) { Playback.skipSilence = skipSilence }
            .onChange(of: autoplay) { Playback.autoplay = autoplay }
            .fileExporter(isPresented: $exporting, document: backup, contentType: .folder,
                          defaultFilename: Backup.folderName()) { result in
                switch result {
                case .success: lastBackup = Date().timeIntervalSince1970; notice = "Backup saved."
                case .failure(let error): notice = "Couldn't save the backup: \(error.localizedDescription)"
                }
                backup = nil
            }
            .fileImporter(isPresented: $restoring, allowedContentTypes: [.folder]) { result in
                // The library's own message shows on Home, behind this sheet, so repeat it here.
                if case .success(let url) = result { library.restoreBackup(from: url); notice = library.message }
            }
        }
    }

    private func row(_ title: String, _ symbol: String, _ value: String = "") -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Theme.ink2).frame(width: 26)
            Text(title).foregroundStyle(Theme.ink)
            Spacer(minLength: 8)
            if !value.isEmpty { Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Everything as one readable document, written only when you pick where it goes.
struct NotesExport: Transferable {
    let notes: [VoiceNote], checkIns: [CheckIn]
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .utf8PlainText) { Data(Backup.markdown(notes: $0.notes, checkIns: $0.checkIns).utf8) }
            .suggestedFileName("Afterword.txt")
    }
}

/// Settings → Apple Health.
struct HealthView: View {
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var health = HealthSync.shared
    @State private var note: String?
    @State private var sending = false
    var body: some View {
        CardList {
            Section {
                Toggle("Save check-ins to Health", isOn: Binding(get: { health.enabled }, set: { on in
                    if on { Task { if await health.turnOn() { note = nil } } } else { health.enabled = false }
                }))
                .disabled(!health.available)
                if health.enabled {
                    Button {
                        sending = true
                        Task {
                            let count = await health.saveAll(library.checkIns)
                            note = "Saved \(count) \(count == 1 ? "check-in" : "check-ins")."
                            sending = false
                        }
                    } label: { HStack { Text("Send past check-ins").foregroundStyle(Theme.accent); Spacer(); if sending { ProgressView() } } }
                    .disabled(sending || library.checkIns.isEmpty)
                }
                if let note = note ?? health.lastError { Text(note).font(.footnote).foregroundStyle(.secondary) }
            } footer: { Text("Afterword never reads your health data.").foregroundStyle(.secondary) }
        }
        .navigationTitle("Apple Health")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Notes you deleted in the last 30 days: hear one, bring it back, or delete them all for good.
struct RecentlyDeletedView: View {
    @EnvironmentObject private var library: LibraryStore
    @StateObject private var player = AudioPlayer()
    @State private var confirmEmpty = false
    @State private var purging: VoiceNote?

    var body: some View {
        CardList {
            if library.trash.isEmpty {
                ContentUnavailableView("Nothing deleted", systemImage: "trash", description: Text("Deleted notes wait here for 30 days."))
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(library.trash) { note in
                        HStack(spacing: 12) {
                            if note.hasAudio { PlayButton(url: library.audioURL(note), size: 36, quiet: true, player: player) }
                            VStack(alignment: .leading, spacing: 2) {
                                NoteTitle(note: note).lineLimit(2)
                                Text(daysLeft(note)).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Button("Restore") { player.stop(); withAnimation { library.restore(note.id) } }
                                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent).buttonStyle(.borderless)
                        }
                        .padding(.vertical, 2)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { purging = note } label: { Label("Delete", systemImage: "trash") }
                        }
                    }
                }
                Section {
                    Button(role: .destructive) { confirmEmpty = true } label: { Text("Delete all").foregroundStyle(Theme.destructive) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .edgeFades()
        .navigationTitle("Recently deleted")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { player.stop() }
        .confirmationDialog("Delete \(library.trash.count) \(library.trash.count == 1 ? "note" : "notes") for good?",
                            isPresented: $confirmEmpty, titleVisibility: .visible) {
            Button("Delete for good", role: .destructive) { player.stop(); library.purge(Set(library.trash.map(\.id))) }
        } message: { Text("Their recordings, transcripts and reflections can't be brought back.") }
        .confirmationDialog("Delete “\(purging?.title ?? "")” for good?", isPresented: Binding(get: { purging != nil }, set: { if !$0 { purging = nil } }),
                            titleVisibility: .visible) {
            Button("Delete for good", role: .destructive) { if let note = purging { player.stop(); library.purge([note.id]) } }
        } message: { Text("This can't be undone.") }
    }

    private func daysLeft(_ note: VoiceNote) -> String {
        let left = LibraryStore.keepDeletedFor - Date().timeIntervalSince(note.deletedAt ?? Date())
        let days = max(1, Int((left / 86_400).rounded(.up)))
        return "\(days) \(days == 1 ? "day" : "days") left"
    }
}
