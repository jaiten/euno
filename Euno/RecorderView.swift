import AVFoundation
import SwiftUI

@MainActor
final class VoiceRecorder: NSObject, ObservableObject, AVAudioRecorderDelegate {
    enum State { case idle, starting, recording, paused }
    @Published private(set) var state: State = .idle
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var level: Float = 0
    @Published var error: String?
    private var recorder: AVAudioRecorder?
    private var meter: Timer?
    private(set) var fileURL: URL?

    /// A file name that doubles as the note title, e.g. "Recording Dec 14 at 6.10 PM.m4a".
    nonisolated static func filename(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d 'at' h.mm a"
        return "Recording \(formatter.string(from: date)).m4a"
    }

    func start() async {
        guard state == .idle else { return }
        state = .starting
        guard await AVAudioApplication.requestRecordPermission() else {
            error = "Allow microphone access in Settings to record in Euno."
            state = .idle
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(Self.filename(for: Date()))
            let recorder = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ])
            recorder.delegate = self
            recorder.isMeteringEnabled = true
            guard recorder.record() else { throw CocoaError(.fileWriteUnknown) }
            self.recorder = recorder
            fileURL = url
            state = .recording
            startMeter()
        } catch {
            self.error = "Couldn't start recording: \(error.localizedDescription)"
            state = .idle
        }
    }

    func togglePause() {
        guard let recorder else { return }
        if state == .recording { recorder.pause(); state = .paused }
        else if state == .paused, recorder.record() { state = .recording }
    }

    /// Stops and returns the finished file, or nil if nothing was recorded.
    func finish() -> URL? {
        guard let recorder else { return nil }
        recorder.stop()
        stopMeter()
        state = .idle
        self.recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        return elapsed >= 0.5 ? fileURL : nil
    }

    func discard() {
        recorder?.stop()
        recorder?.deleteRecording()
        if let folder = fileURL?.deletingLastPathComponent() { try? FileManager.default.removeItem(at: folder) }
        recorder = nil; fileURL = nil
        stopMeter(); state = .idle; elapsed = 0; level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func startMeter() {
        meter = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let recorder = self.recorder else { return }
                recorder.updateMeters()
                self.elapsed = recorder.currentTime > 0 ? recorder.currentTime : self.elapsed
                // Map −50…0 dBFS to 0…1 for the level ring.
                self.level = self.state == .recording ? max(0, min(1, (recorder.averagePower(forChannel: 0) + 50) / 50)) : 0
            }
        }
    }
    private func stopMeter() { meter?.invalidate(); meter = nil; level = 0 }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in self.error = "Recording failed: \(error?.localizedDescription ?? "unknown error")" }
    }
}

struct RecorderView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var recorder = VoiceRecorder()
    @State private var confirmDiscard = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 32) {
                Spacer()
                Text(timeString(recorder.elapsed))
                    .font(.system(size: 56, weight: .light, design: .rounded).monospacedDigit())
                    .accessibilityLabel("Recorded \(Int(recorder.elapsed)) seconds")
                Text(statusText).foregroundStyle(.secondary)
                ZStack {
                    Circle().stroke(Theme.sage.opacity(0.15), lineWidth: 10)
                    Circle().trim(from: 0, to: CGFloat(recorder.level)).stroke(Theme.sage, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .rotationEffect(.degrees(-90)).animation(.linear(duration: 0.05), value: recorder.level)
                    Button(action: primaryAction) {
                        Image(systemName: recorder.state == .recording ? "pause.fill" : recorder.state == .paused ? "record.circle" : "mic.fill")
                            .font(.system(size: 44, weight: .semibold))
                            .frame(width: 120, height: 120)
                            .background(recorder.state == .recording ? Color.red : Theme.sage, in: Circle())
                            .opacity(recorder.state == .starting ? 0.6 : 1)
                            .foregroundStyle(.white)
                    }
                    .accessibilityLabel(recorder.state == .recording ? "Pause" : recorder.state == .paused ? "Resume" : "Start recording")
                }
                .frame(width: 170, height: 170)
                if recorder.state == .recording || recorder.state == .paused {
                    Button { save() } label: {
                        Label("Save to Euno", systemImage: "checkmark").frame(maxWidth: 260).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                }
                if let error = recorder.error { Text(error).foregroundStyle(.red).multilineTextAlignment(.center).padding(.horizontal) }
                Spacer()
                Text("Recordings stay on this iPhone and are transcribed on-device after you save.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal)
            }
            .padding()
            .background(CalmBackground())
            .navigationTitle("New recording").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { recorder.state == .idle ? dismiss() : (confirmDiscard = true) }
                }
            }
            .confirmationDialog("Discard this recording?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { recorder.discard(); dismiss() }
            }
            .interactiveDismissDisabled(recorder.state != .idle)
        }
    }

    private var statusText: String {
        switch recorder.state {
        case .idle: "Tap to start"
        case .starting: "Starting…"
        case .recording: "Recording…"
        case .paused: "Paused"
        }
    }

    private func primaryAction() {
        switch recorder.state {
        case .idle: Task { await recorder.start() }
        case .starting: break
        case .recording, .paused: recorder.togglePause()
        }
    }

    private func save() {
        guard let url = recorder.finish() else { recorder.discard(); dismiss(); return }
        Task { await library.addRecording(url) }
        dismiss()
    }

    private func timeString(_ time: TimeInterval) -> String {
        let total = Int(time)
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}
