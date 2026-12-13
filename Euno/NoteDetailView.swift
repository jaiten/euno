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
    @State private var topics = ""
    @State private var deleting = false
    @State private var report: VoiceAnalysisReport?
    var body: some View {
        Group {
            if let note = library.notes.first(where: { $0.id == id }) {
                Form {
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
                    Section("How did you feel?") {
                        Picker("My mood", selection: binding(\.mood, fallback: note.mood)) {
                            ForEach(Mood.allCases) { Text($0.rawValue.capitalized).tag($0) }
                        }
                        TextField("Add your reflection", text: binding(\.reflection, fallback: note.reflection), axis: .vertical)
                        Text("Your mood is self-reported. Text sentiment and voice measurements cannot determine your feelings.").font(.caption).foregroundStyle(.secondary)
                    }
                    Section("Topics") { TextField("Separate topics with commas", text: $topics) }
                    Section("Transcript") {
                        TextEditor(text: $transcript).frame(minHeight: 220)
                        Text("Paste an existing transcript to skip speech recognition. Editing text removes word-level playback timestamps.").font(.caption).foregroundStyle(.secondary)
                        ShareLink(item: note.transcript) { Label("Export transcript", systemImage: "square.and.arrow.up") }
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
                    if let sentiment = note.sentiment {
                        Section("Wording sentiment") {
                            Text(sentiment > 0.2 ? "More positive wording" : sentiment < -0.2 ? "More negative wording" : "Mixed or neutral wording")
                            Text("Apple Natural Language score: \(sentiment, specifier: "%.2f") (−1 to +1). This is not a mood diagnosis.").font(.caption).foregroundStyle(.secondary)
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
                .toolbar { Button("Save") { save(note) }.disabled(note.status == .processing) }
                .onAppear { draft = note; transcript = note.transcript; topics = note.topics.joined(separator: ", "); report = library.report(id) }
                .onChange(of: note.status) { _, _ in report = library.report(id) }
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
            if topics == current.topics.joined(separator: ", ") { topics = TextAnalysis.topics(transcript).joined(separator: ", ") }
        }
        value.topics = topics.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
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
