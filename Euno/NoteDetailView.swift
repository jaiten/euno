import AVFoundation
import Charts
import SwiftUI

@MainActor
final class AudioPlayer: ObservableObject {
    private var player: AVAudioPlayer?
    @Published var error: String?
    func play(_ url: URL, at time: Double = 0) {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            player = try AVAudioPlayer(contentsOf: url)
            player?.currentTime = time
            player?.play()
        } catch { self.error = error.localizedDescription }
    }
    func stop() { player?.stop() }
}

struct NoteDetailView: View {
    let id: UUID
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var player = AudioPlayer()
    @State private var draft: VoiceNote?
    @State private var transcript = ""
    @State private var deleting = false
    @State private var report: VoiceAnalysisReport?
    @State private var detail: EntryDetail?
    var body: some View {
        Group {
            if let note = library.notes.first(where: { $0.id == id }) {
                Form {
                    if detail?.entry.safetyFlag == true {
                        Section { SupportCard(compact: true) }
                    }
                    Section("Recording") {
                        TextField("Title", text: binding(\.title, fallback: note.title))
                        DatePicker("Recorded", selection: binding(\.recordedAt, fallback: note.recordedAt), displayedComponents: [.date, .hourAndMinute])
                        HStack {
                            Button("Play", systemImage: "play.fill") { player.play(library.audioURL(note)) }
                            Spacer()
                            Button("Stop", systemImage: "stop.fill") { player.stop() }
                        }.buttonStyle(.borderless)
                        ShareLink(item: library.audioURL(note)) { Label("Export audio", systemImage: "square.and.arrow.up") }
                        Text("Status: \(note.status.rawValue)").font(.caption)
                        if let error = note.error {
                            Text(error).foregroundStyle(.red)
                            Button("Queue retry") { library.retry(id) }
                        } else if note.status == .ready {
                            Button("Queue to process again") { library.retry(id) }
                        }
                        if let error = player.error { Text(error).foregroundStyle(.red) }
                    }
                    if let detail {
                        EntryJournalSections(detail: detail) { player.play(library.audioURL(note), at: $0) }
                    }
                    Section {
                        DisclosureGroup("Edit transcript") {
                            TextEditor(text: $transcript).frame(minHeight: 220)
                            Text("Paste an existing transcript to skip speech recognition. Editing text removes per-segment timestamps; to fix a misheard name or word everywhere, use Fix name or Fix a word instead.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ShareLink(item: note.transcript) { Label("Export transcript", systemImage: "square.and.arrow.up") }
                    } header: {
                        Text("Transcript")
                    }
                    if let report {
                        PaceSection(report: report, reportURL: library.reportURL(id)) { player.play(library.audioURL(note), at: $0) }
                    } else if let features = note.features {
                        Section("Voice measurements") {
                            LabeledContent("Speaking pace", value: "\(Int(features.wordsPerMinute)) words/min")
                            LabeledContent("Pauses", value: "\(Int(features.pauseFraction * 100))%")
                            LabeledContent("Average level", value: String(format: "%.1f dBFS", features.rmsDB))
                            Text("Process this note again for pace over time, pitch and loudness per segment.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if report == nil, !note.segments.isEmpty {
                        Section("Jump to words") {
                            // Older notes stored one segment per word; show every 20th as a jump point.
                            let step = note.segments.contains { $0.end != nil } ? 1 : 20
                            ForEach(Array(note.segments.enumerated()).filter { $0.offset % step == 0 }.map(\.element)) { segment in
                                Button("\(timestamp(segment.start)) · \(segment.text)") {
                                    player.play(library.audioURL(note), at: segment.start)
                                }
                            }
                        }
                    }
                    Section { Button("Delete recording", role: .destructive) { deleting = true }.disabled(library.processing) }
                }
                .disabled(note.status == .processing)
                .navigationTitle(note.title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if let entry = detail?.entry {
                        Button {
                            try? library.journal?.setPinned(id, !entry.pinned)
                            library.journalRevision += 1
                        } label: { Image(systemName: entry.pinned ? "pin.fill" : "pin") }
                        .accessibilityLabel(entry.pinned ? "Unpin" : "Pin")
                    }
                    Button("Save") { save(note) }.disabled(note.status == .processing)
                }
                .onAppear { draft = note; transcript = note.transcript; report = library.report(id) }
                .onChange(of: note.status) { _, _ in report = library.report(id) }
                .onChange(of: note.transcript) { _, text in transcript = text; report = library.report(id) }
                .task(id: library.journalRevision) { detail = try? library.journal?.detail(id) }
                .confirmationDialog("Delete this audio and its transcript from Euno?", isPresented: $deleting, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) { player.stop(); library.delete(id); dismiss() }
                }
            } else { ContentUnavailableView("Note unavailable", systemImage: "waveform") }
        }.onDisappear { player.stop() }
    }
    private func binding<T>(_ keyPath: WritableKeyPath<VoiceNote, T>, fallback: T) -> Binding<T> {
        Binding(get: { draft?[keyPath: keyPath] ?? fallback }, set: { draft?[keyPath: keyPath] = $0 })
    }
    private func save(_ current: VoiceNote) {
        guard var value = draft else { return }
        if transcript != current.transcript {
            value.segments = transcript.isEmpty ? [] : [TranscriptSegment(start: 0, text: transcript)]
            value.sentiment = TextAnalysis.sentiment(transcript)
            value.features = nil
            value.status = transcript.isEmpty ? .queued : .ready
            value.error = nil
            value.topics = TextAnalysis.topics(transcript)
        }
        library.update(value); draft = value
        report = library.report(id)
        library.message = "Saved \(value.title)."
    }
}

func timestamp(_ seconds: Double) -> String { "\(Int(seconds / 60)):\(String(format: "%02d", Int(seconds) % 60))" }

/// Pace over time, per-segment delivery measurements and the JSON export.
struct PaceSection: View {
    let report: VoiceAnalysisReport
    let reportURL: URL
    let play: (Double) -> Void

    private var summary: PaceSummary { report.summary }

    var body: some View {
        Section {
            if summary.timeline.count >= 2 {
                Chart(summary.timeline) { bin in
                    LineMark(x: .value("Time", (bin.start + bin.end) / 2), y: .value("Words per minute", bin.wordsPerMinute))
                        .interpolationMethod(.monotone)
                    PointMark(x: .value("Time", (bin.start + bin.end) / 2), y: .value("Words per minute", bin.wordsPerMinute))
                        .symbolSize(20)
                }
                .chartXAxis { AxisMarks { value in AxisValueLabel { if let s = value.as(Double.self) { Text(timestamp(s)) } } } }
                .chartYAxisLabel("words/min")
                .frame(height: 160)
                .accessibilityLabel("Speaking pace over time, \(summary.timeline.count) points of \(Int(summary.binSeconds)) seconds")
            }
            if let wpm = summary.wordsPerMinute { LabeledContent("Overall pace", value: "\(Int(wpm)) words/min") }
            if let rate = summary.articulationWordsPerMinute { LabeledContent("While speaking", value: "\(Int(rate)) words/min") }
            LabeledContent("Trend", value: trendText)
            if let first = summary.firstThirdWordsPerMinute, let last = summary.lastThirdWordsPerMinute {
                LabeledContent("First → last third", value: "\(Int(first)) → \(Int(last)) words/min")
            }
            LabeledContent("Time speaking", value: "\(Int(summary.speakingShare * 100))%")
            if let mean = summary.pausesBetweenSegments.mean {
                LabeledContent("Pauses between thoughts", value: "\(summary.pausesBetweenSegments.count) · avg \(String(format: "%.1f", mean)) s")
            }
            if let lufs = summary.loudnessLufs { LabeledContent("Loudness", value: String(format: "%.0f LUFS", lufs)) }
            if let pitch = summary.medianPitchHz { LabeledContent("Median pitch", value: "\(Int(pitch)) Hz") }
            LabeledContent("Trimmed silence", value: String(format: "%.1f s start · %.1f s end", report.trim.leadingSilence, report.trim.trailingSilence))
            ShareLink(item: reportURL) { Label("Export transcript JSON", systemImage: "curlybraces") }
        } header: {
            Text("Pace over time")
        } footer: {
            Text("Measured from \(report.segments.count) segments split at pauses of \(String(format: "%.1f", report.settings.splitPauseSeconds)) s or more. Transcribed with \(report.transcriber). Pace, loudness and pitch depend on the microphone, room and recording gain; they describe delivery, not feelings.")
        }
        Section("Segments") {
            ForEach(report.segments) { segment in
                Button { play(segment.start) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(segment.text.isEmpty ? "(no words recognized)" : segment.text).foregroundStyle(.primary)
                        Text(details(segment)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var trendText: String {
        switch summary.paceTrend {
        case .speedingUp: "Speeding up"
        case .slowingDown: "Slowing down"
        case .steady: "Steady"
        case .insufficientData: "Not enough speech"
        }
    }

    private func details(_ segment: VoiceAnalysisReport.Segment) -> String {
        var parts = [timestamp(segment.start)]
        if let wpm = segment.wordsPerMinute { parts.append("\(Int(wpm)) wpm") }
        parts.append("\(Int(segment.speakingShare * 100))% speaking")
        if let pause = segment.pauseBefore { parts.append(String(format: "%.1f s pause before", pause)) }
        if let lufs = segment.loudness.lufs { parts.append(String(format: "%.0f LUFS", lufs)) }
        if let pitch = segment.pitch { parts.append("\(Int(pitch.medianHz)) Hz") }
        return parts.joined(separator: " · ")
    }
}

/// What Euno found in a note: the check-in, people (with name fixes), topics, feelings, commitments and events.
struct EntryJournalSections: View {
    @EnvironmentObject private var library: LibraryStore
    let detail: EntryDetail
    let play: (Double) -> Void
    @State private var score: Int?
    @State private var fixing: NameFix?
    @State private var fixingWord = false
    @State private var pendingKind: EntryKind?

    struct NameFix: Identifiable {
        var wrong: String
        var right: String
        var id: String { wrong }
    }

    private var entry: JournalEntry { detail.entry }

    var body: some View {
        Section {
            if detail.checkIns.isEmpty {
                MoodPicker(score: Binding(get: { score }, set: { value in
                    score = value
                    if let value { library.checkIn(score: value, note: nil, entryID: entry.id) }
                }))
                .listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
            }
            ForEach(detail.checkIns) { checkIn in
                HStack {
                    MoodBadge(score: Double(checkIn.score)).font(.title3)
                    Text(MoodScale.label(checkIn.score))
                    if let note = checkIn.note { Text("· \(note)").foregroundStyle(.secondary) }
                    Spacer()
                    Text(checkIn.at, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("How did you feel?")
        } footer: {
            Text("Your check-in is the mood signal. Voice measurements below are only supporting detail.")
        }

        Section {
            if let summary = entry.summary { Text(summary) }
            if !detail.people.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("People").font(.caption).foregroundStyle(.secondary)
                    FlowLayout {
                        ForEach(detail.people) { mention in
                            Menu {
                                if let suggestion = mention.suggestion {
                                    Button("Change to \(suggestion.name)") { fixing = NameFix(wrong: mention.person.name, right: suggestion.name) }
                                }
                                Button("Fix name or spelling…") { fixing = NameFix(wrong: mention.person.name, right: "") }
                            } label: {
                                Chip(text: mention.person.name, systemImage: mention.suggestion == nil ? "person.fill" : "questionmark.circle.fill",
                                     tint: mention.suggestion == nil ? .accentColor : .orange)
                            }
                        }
                    }
                    if let unsure = detail.people.first(where: { $0.suggestion != nil }), let suggestion = unsure.suggestion {
                        Button("Did you mean \(suggestion.name) instead of \(unsure.person.name)?") {
                            fixing = NameFix(wrong: unsure.person.name, right: suggestion.name)
                        }
                        .font(.footnote)
                    }
                }
            }
            if !detail.topics.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Topics").font(.caption).foregroundStyle(.secondary)
                    FlowLayout { ForEach(detail.topics, id: \.self) { Chip(text: $0, systemImage: "tag.fill", tint: .secondary) } }
                }
            }
            ForEach(Array(detail.emotions.enumerated()), id: \.offset) { _, emotion in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(emotion.emotion.capitalized).font(.subheadline.weight(.medium))
                        Text(String(repeating: "●", count: emotion.intensity) + String(repeating: "○", count: 5 - emotion.intensity))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    if let quote = emotion.quote { Text("“\(quote)”").font(.subheadline).italic().foregroundStyle(.secondary) }
                }
            }
            ForEach(detail.commitments) { commitment in
                Button {
                    try? library.journal?.setCommitment(commitment.id, status: commitment.status == .done ? .open : .done)
                    library.journalRevision += 1
                } label: {
                    Label(commitment.text, systemImage: commitment.status == .done ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(.primary)
                }
            }
            ForEach(Array(detail.events.enumerated()), id: \.offset) { _, event in
                Label(event.occurredOn.map { "\(event.description) · \(DayKey.display($0, style: .dateTime.day().month(.abbreviated)))" } ?? event.description,
                      systemImage: "calendar")
                    .font(.subheadline)
            }
            if entry.extractionStatus == .pending, entry.kind.needsConsent, entry.consentConfirmedAt == nil {
                Text("Confirm consent below to analyze this recording.").font(.footnote).foregroundStyle(.secondary)
            } else if entry.extractionStatus == .pending {
                HStack { ProgressView(); Text("Reading this note…").foregroundStyle(.secondary) }
            } else if entry.extractionStatus == .failed {
                Text("Couldn't read this note. Try again, or switch the model in Settings.").font(.footnote).foregroundStyle(.red)
            }
            HStack {
                Button { fixingWord = true } label: { Label("Fix a word", systemImage: "character.cursor.ibeam") }
                Spacer()
                Button { library.reextract(entry.id) } label: { Label("Read again", systemImage: "arrow.clockwise") }
            }
            .buttonStyle(.borderless)
        } header: {
            Text("In this note")
        } footer: {
            if let model = entry.extractionModel { Text("Found by \(model). Quotes are checked against your transcript.") }
        }

        Section {
            Picker("Kind", selection: Binding(get: { entry.kind }, set: { kind in
                if kind.needsConsent { pendingKind = kind } else { setKind(kind, consent: false) }
            })) {
                ForEach(EntryKind.allCases) { Text($0.title).tag($0) }
            }
            .alert("Did everyone agree to be recorded?", isPresented: Binding(get: { pendingKind != nil }, set: { if !$0 { pendingKind = nil } })) {
                Button("Yes, everyone agreed") { if let kind = pendingKind { setKind(kind, consent: true) }; pendingKind = nil }
                Button("Not yet", role: .cancel) { if let kind = pendingKind { setKind(kind, consent: false) }; pendingKind = nil }
            } message: {
                Text("Only record other people with their permission and where the law allows. Euno won't analyze this recording until you confirm.")
            }
            .sheet(item: $fixing) { fix in CorrectionSheet(kind: .name, wrong: fix.wrong, right: fix.right, entryID: entry.id) }
            .sheet(isPresented: $fixingWord) { CorrectionSheet(kind: .word, entryID: entry.id) }
            if entry.kind.needsConsent {
                Label(entry.consentConfirmedAt == nil ? "Consent not confirmed" : "Everyone agreed to be recorded",
                      systemImage: entry.consentConfirmedAt == nil ? "exclamationmark.circle" : "checkmark.shield")
                    .foregroundStyle(entry.consentConfirmedAt == nil ? Color.orange : Color.secondary)
                if entry.consentConfirmedAt == nil { Button("Confirm consent") { pendingKind = entry.kind } }
            }
        } footer: {
            Text("Therapy sessions and meetings stay on this phone: they are never sent to a hosted model.")
        }
    }

    private func setKind(_ kind: EntryKind, consent: Bool) {
        try? library.journal?.setKind(entry.id, kind, consentConfirmed: consent)
        library.journalRevision += 1
        if consent { Task { await library.extractPending() } }
    }
}
