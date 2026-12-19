import SwiftUI

/// Where every note stands, why some aren't done yet, and how the week summaries are coming along.
struct ProgressDetailView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    private var notes: [VoiceNote] { library.notes }
    private var withWords: [VoiceNote] { notes.filter { $0.hasWords } }
    private var analysed: Int { notes.filter { $0.insight?.isDeep == true }.count }
    private var queued: Int { notes.filter { $0.status == .queued }.count }
    private var working: Int { notes.filter { $0.status == .processing }.count + library.reflecting.count }
    private var simple: Int { library.notesWithSimpleReflections.count }
    private var needDetails: Int { notes.filter { $0.insight?.isDeep == true && $0.insight?.hasDetails == false && $0.hasWords }.count }
    private var failed: Int { notes.filter { $0.status == .failed }.count }
    private var quiet: Int { notes.filter { $0.isQuiet }.count }
    /// Notes that can be analysed at all: everything except quiet ones and ones that couldn't be heard.
    private var analysable: Int { max(1, notes.count - quiet - failed) }

    private var weeks: [Period] { library.recentWeeks.filter { !library.entries(in: $0).notes.filter { $0.hasWords }.isEmpty } }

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
                    stat("AI requests used today", AIAllowance.usedToday(), "gauge.with.dots.needle.33percent", Theme.ink3, total: AIAllowance.dailyRequests)
                }

                if queued + simple + needDetails > 0 { awaySection }

                Section {
                    let written = weeks.filter { library.periodOverviews[$0.id] != nil }.count
                    let retrying = weeks.filter { library.overviewFailedAt[$0.id] != nil }.count
                    stat("Weeks with a summary", written, "calendar", Theme.ember, total: weeks.count)
                    if library.overviewLoading { stat("Writing one now", 1, "calendar.badge.clock", Theme.accent) }
                    if retrying > 0 {
                        stat("Trying again soon", retrying, "clock.arrow.circlepath", Theme.ink3,
                             detail: "Afterword AI didn't answer; each waits 10 minutes before another go.")
                    }
                } header: { SectionLabel("Week summaries") }

                // One button: pause, or carry on once paused.
                Section {
                    if library.processing {
                        Button(library.paused ? "Pausing…" : "Pause") { library.paused = true; library.pausedByYou = true }
                            .disabled(library.paused)
                    } else if queued > 0 {
                        Button("Resume") { library.pausedByYou = false; Task { await library.processQueue() } }
                    }
                }
            }
            .navigationTitle("Progress")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var summaryLine: String {
        if let until = AIAllowance.blockedUntil {
            return "Afterword AI has used today's free allowance. It carries on by itself around \(until.formatted(date: .omitted, time: .shortened)); transcribing goes on meanwhile."
        }
        if library.processing { return library.progress.isEmpty ? "Working…" : library.progress }
        if queued + simple + needDetails == 0 { return "All caught up." }
        return "Afterword works through the rest on its own, in the app and while you're away."
    }

    /// Whether iOS will let Afterword keep working with the app closed, and what to change if not.
    private var awaySection: some View {
        let refresh = UIApplication.shared.backgroundRefreshStatus
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        return Section {
            VStack(alignment: .leading, spacing: 8) {
                if refresh != .available {
                    Label("Background App Refresh is off", systemImage: "exclamationmark.circle").foregroundStyle(Theme.warning)
                    Text(refresh == .restricted
                         ? "This iPhone doesn't allow it (Screen Time or a profile), so Afterword only works while it's open."
                         : "Turn it on in Settings › General › Background App Refresh, so Afterword keeps working when you leave the app.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if refresh == .denied {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }.font(.subheadline.weight(.semibold))
                    }
                } else if lowPower {
                    Label("Low Power Mode is on", systemImage: "battery.25").foregroundStyle(Theme.warning)
                    Text("iOS holds background work until it's off, so Afterword mostly works while it's open.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Label("Keeps going while you're away", systemImage: "moon.zzz").foregroundStyle(Theme.ink)
                    Text("Afterword finishes what it's on when you leave, then iOS gives it more time while your iPhone is idle, most of all overnight on the charger. Leaving the app doesn't lose anything, but swiping it away in the app switcher stops this until you open it again.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        } header: { SectionLabel("While you're away") }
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
