import SwiftUI

/// Where the AI stands: a tick when everything's read, only the notes that need you, and today's requests.
struct ProgressDetailView: View {
    var embedded = false
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var showAll = false

    var body: some View {
        if embedded { content } else {
            NavigationStack {
                content
                    .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
            }
        }
    }

    private var content: some View {
        let notes = library.notes
        let failed = notes.filter { $0.status == .failed }
        // Ones you've written something on, or typed, are already dealt with.
        let quiet = notes.filter { $0.isQuiet && $0.reflection.isEmpty }
        let read = notes.filter { $0.insight?.isDeep == true }.count
        let total = max(read, notes.count - failed.count - notes.filter(\.isQuiet).count)
        let queued = notes.filter { $0.status == .queued }.count
        let caughtUp = read >= total && queued == 0 && !library.processing
        let needs = (failed + quiet).sorted { $0.recordedAt > $1.recordedAt }
        return CardList {
            Section {
                VStack(spacing: 10) {
                    if caughtUp {
                        Image(systemName: "checkmark").font(.system(size: 40, weight: .medium)).foregroundStyle(Theme.accent)
                            .padding(.bottom, 4).accessibilityHidden(true)
                        Text("All caught up").font(Theme.Fonts.title)
                        Text("\(read) \(read == 1 ? "note" : "notes") read").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text("\(read) of \(total) read").font(Theme.Fonts.title).contentTransition(.numericText())
                        ProgressView(value: Double(read), total: Double(max(1, total))).tint(Theme.accent).padding(.horizontal, 24)
                        if let line = statusLine(queued: queued) { Text(line).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                        if library.processing {
                            Button(library.paused ? "Pausing…" : "Pause") { library.paused = true; library.pausedByYou = true }
                                .buttonStyle(PillButtonStyle()).disabled(library.paused)
                        } else if queued > 0 {
                            Button("Resume") { library.pausedByYou = false; Task { await library.processQueue() } }.buttonStyle(PillButtonStyle(filled: true))
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .listRowBackground(Color.clear)
            }
            if !caughtUp { away }
            if !needs.isEmpty {
                Section {
                    ForEach(showAll ? needs : Array(needs.prefix(5))) { note in
                        NavigationLink(value: note.id) {
                            HStack(spacing: 14) {
                                Image(systemName: note.status == .failed ? "exclamationmark.circle" : "waveform")
                                    .foregroundStyle(note.status == .failed ? Theme.warning : Theme.accent).frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(note.status == .failed ? "Couldn\u{2019}t make out" : note.isTooShortToHear ? "Too short" : "No words in it")
                                    Text("\(note.title), \(note.recordedAt.formatted(.dateTime.month(.abbreviated).day()))")
                                        .font(.footnote).foregroundStyle(.secondary).oneLine()
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    if !showAll, needs.count > 5 {
                        Button("Show all \(needs.count)") { withAnimation { showAll = true } }.foregroundStyle(Theme.accent)
                    }
                } header: { SectionLabel("Needs you") }
            }
            Section {
                let used = AIAllowance.usedToday()
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Requests")
                        Spacer()
                        Text("\(used) of \(AIAllowance.dailyRequests.formatted())").fontWeight(.semibold).monospacedDigit()
                    }
                    ProgressView(value: Double(min(used, AIAllowance.dailyRequests)), total: Double(AIAllowance.dailyRequests)).tint(Theme.accent)
                }
                .padding(.vertical, 6)
            } header: { SectionLabel("AI today") }
        }
        .edgeFades()
        .navigationTitle(embedded ? "AI use" : "Progress")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func statusLine(queued: Int) -> String? {
        if let until = AIAllowance.blockedUntil { return "Today\u{2019}s free allowance is used. Carries on around \(until.formatted(date: .omitted, time: .shortened))." }
        if library.processing { return library.progress.isEmpty ? "Working…" : library.progress }
        if queued > 0 { return library.pausedByYou ? "Paused" : nil }
        return "Carries on by itself."
    }

    /// Only when something in iOS stops the work from going on while the app is closed.
    @ViewBuilder private var away: some View {
        let refresh = UIApplication.shared.backgroundRefreshStatus
        if refresh == .denied {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Background App Refresh is off").foregroundStyle(Theme.warning)
                    Text("Turn it on and Afterword keeps reading while it\u{2019}s closed.").font(.subheadline).foregroundStyle(.secondary)
                    Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent).buttonStyle(.borderless)
                }
                .padding(.vertical, 4)
            }
        } else if refresh == .restricted {
            Section { Text("This iPhone only lets Afterword read while it\u{2019}s open.").font(.subheadline).foregroundStyle(.secondary) }
        } else if ProcessInfo.processInfo.isLowPowerModeEnabled {
            Section { Text("Low Power Mode is on, so Afterword reads only while it\u{2019}s open.").font(.subheadline).foregroundStyle(.secondary) }
        }
    }
}
