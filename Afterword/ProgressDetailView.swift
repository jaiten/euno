import SwiftUI

/// Where every note stands, why some aren't done yet, and how the week summaries are coming along.
struct ProgressDetailView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    private var notes: [VoiceNote] { library.notes }
    private var withWords: [VoiceNote] { notes.filter { !$0.transcript.isEmpty } }
    private var analysed: Int { notes.filter { $0.insight?.isDeep == true }.count }
    private var queued: Int { notes.filter { $0.status == .queued }.count }
    private var working: Int { notes.filter { $0.status == .processing }.count + library.reflecting.count }
    private var simple: Int { library.notesWithSimpleReflections.count }
    private var needDetails: Int { notes.filter { $0.insight?.isDeep == true && $0.insight?.hasDetails == false && !$0.transcript.isEmpty }.count }
    private var failed: Int { notes.filter { $0.status == .failed }.count }
    private var quiet: Int { notes.filter { $0.isQuiet }.count }
    /// Notes that can be analysed at all: everything except quiet ones and ones that couldn't be heard.
    private var analysable: Int { max(1, notes.count - quiet - failed) }

    private var weeks: [Period] { library.recentWeeks.filter { !library.entries(in: $0).notes.filter { !$0.transcript.isEmpty }.isEmpty } }

    var body: some View {
        NavigationStack {
            CardList {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("\(analysed) of \(analysable) notes analysed")
                            .font(Theme.Fonts.title)
                        ProgressView(value: Double(analysed), total: Double(analysable))
                            .tint(Theme.accent)
                        Text(summaryLine).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }

                Section {
                    stat("Analysed by Afterword AI", analysed, "sparkles", Theme.ember)
                    if working > 0 { stat("Working on now", working, "waveform", Theme.accent) }
                    stat("Waiting their turn", queued, "tray", Theme.ink3,
                         detail: queued > 0 ? (library.pausedByYou ? "Paused by you. Tap Analyze now to carry on." : nil) : nil)
                    stat("Simple reading only", simple, "text.quote", Theme.ink3, detail: simple > 0 ? simpleDetail : nil)
                    stat("Waiting for key points and quotes", needDetails, "text.alignleft", Theme.ink3,
                         detail: needDetails > 0 ? "Added 25 at a time, in the background." : nil)
                    stat("Couldn't make out", failed, "exclamationmark.circle", Theme.warning,
                         detail: failed > 0 ? "Open one to try again or type what you said." : nil)
                    stat("Quiet or too short", quiet, "speaker.slash", Theme.ink3)
                } header: { SectionLabel("Notes") }

                Section {
                    let written = weeks.filter { library.periodOverviews[$0.id] != nil }.count
                    let retrying = weeks.filter { library.overviewFailedAt[$0.id] != nil }.count
                    stat("Weeks with a summary", written, "calendar", Theme.ember, total: weeks.count)
                    if library.overviewLoading { stat("Writing one now", 1, "calendar.badge.clock", Theme.accent) }
                    if retrying > 0 {
                        stat("Trying again soon", retrying, "clock.arrow.circlepath", Theme.ink3,
                             detail: "Afterword AI didn't answer; each waits 10 minutes before another go.")
                    }
                } header: { SectionLabel("Week summaries") } footer: {
                    Text("Weeks run Monday to Sunday. This week's summary is rewritten whenever a new note is analysed, until Sunday ends. Past weeks are written as you open them, one at a time.")
                }

                if let problem = library.aiProblem {
                    Section {
                        Text(problem).font(.subheadline)
                    } header: { SectionLabel("Last problem") }
                }

                Section {
                    Text("This week's notes first, newest first, so the week card fills in quickly. Then everything older, from the oldest up, so Afterword AI's memory builds in the order you lived it.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } header: { SectionLabel("Order") }

                Section {
                    if library.processing {
                        Button(library.paused ? "Pausing…" : "Pause") { library.paused = true; library.pausedByYou = true }
                            .disabled(library.paused)
                    } else {
                        if queued > 0 {
                            Button("Analyze now") { library.pausedByYou = false; Task { await library.processQueue() } }
                        }
                        if simple > 0, library.deepReflectionAvailable {
                            Button("Retry simple readings now") { Task { await library.deepenReflections() } }
                        }
                    }
                }
            }
            .navigationTitle("Progress")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var summaryLine: String {
        if library.processing { return library.progress.isEmpty ? "Working…" : library.progress }
        if queued + simple + needDetails == 0 { return "All caught up." }
        return "Afterword works through the rest in the background while the app is open."
    }

    private var simpleDetail: String {
        if let failed = library.lastDeepenFailure {
            let wait = max(0, LibraryStore.deepenRetryAfter - Date().timeIntervalSince(failed))
            if wait > 0 { return "Afterword AI was busy. Trying again in about \(Int(wait / 60) + 1) min." }
        }
        return "Afterword AI was busy when these were done. It goes back over them on its own."
    }

    private func stat(_ title: String, _ count: Int, _ symbol: String, _ color: Color, total: Int? = nil, detail: String? = nil) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            Text(total.map { "\(count) of \($0)" } ?? "\(count)")
                .font(.body.monospacedDigit().weight(.semibold))
                .foregroundStyle(count == 0 ? Theme.ink3 : Theme.ink)
        }
        .accessibilityElement(children: .combine)
    }
}
