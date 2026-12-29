import AVFoundation
import SwiftUI

@MainActor
final class VoiceRecorder: NSObject, ObservableObject, AVAudioRecorderDelegate {
    enum State { case idle, starting, recording, paused }
    @Published private(set) var state: State = .idle
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var level: Float = 0
    /// Recent levels, oldest first, for the scrolling waveform.
    @Published private(set) var levels: [Float] = Array(repeating: 0, count: VoiceRecorder.waveformLength)
    nonisolated static let waveformLength = 56
    @Published var error: String?
    private var recorder: AVAudioRecorder?
    private var meter: Timer?
    private(set) var fileURL: URL?
    private var interruptions: NSObjectProtocol?
    /// The lock screen's "still recording". Nil when you're only speaking a chat message.
    private let presence: RecordingPresence?

    override convenience init() { self.init(onLockScreen: true) }
    init(onLockScreen: Bool) {
        presence = onLockScreen ? RecordingPresence() : nil
        super.init()
        // A call, Siri or an alarm stops the microphone. Show that as paused, so the screen never claims
        // to be recording when it isn't; Resume picks up where it stopped.
        interruptions = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                                                               object: nil, queue: .main) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .began
            Task { @MainActor in
                guard let self, began, self.state == .recording else { return }
                self.recorder?.pause()
                self.state = .paused
                self.presence?.update(elapsed: self.elapsed, paused: true, levels: self.levels)
                self.error = "Paused because something else needed the microphone. Tap play to carry on."
            }
        }
    }
    deinit { if let interruptions { NotificationCenter.default.removeObserver(interruptions) } }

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
            error = "Allow microphone access in Settings to record in Afterword."
            state = .idle
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker, .allowBluetooth])
            // Otherwise iOS mutes every vibration while the microphone is on.
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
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
            presence?.begin()
        } catch {
            self.error = "Couldn't start recording: \(error.localizedDescription)"
            state = .idle
        }
    }

    func togglePause() {
        guard let recorder else { return }
        if state == .recording { recorder.pause(); state = .paused }
        else if state == .paused {
            try? AVAudioSession.sharedInstance().setActive(true)
            if recorder.record() { state = .recording; error = nil }
        }
        presence?.update(elapsed: elapsed, paused: state == .paused, levels: levels)
    }

    /// Stops and returns the finished file, or nil if nothing was recorded.
    func finish() -> URL? {
        guard let recorder else { return nil }
        recorder.stop()
        stopMeter()
        presence?.end()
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
        presence?.end()
        stopMeter(); state = .idle; elapsed = 0; level = 0
        levels = Array(repeating: 0, count: Self.waveformLength)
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
                if self.state == .recording { self.levels.append(self.level); self.levels.removeFirst() }
                if self.state == .recording {
                    self.presence?.tick(elapsed: self.elapsed, levels: self.levels,
                                       visible: UIApplication.shared.applicationState == .active)
                }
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
    @State private var confirmCancel = false
    /// A question being answered, shown while recording (from the week overview).
    var prompt: String? = nil
    /// What prompted the question, in smaller text above it while you get ready.
    var lead: String? = nil
    /// The note this recording answers, for a follow-up to its reflection.
    var replyTo: UUID? = nil
    /// Three, two, one: a moment to read the question. Nil once it's recording, or when there's no question.
    @State private var countdown: Int?
    private var active: Bool { recorder.state == .recording || recorder.state == .paused }

    // In pieces, each quick to compile: as one expression, older versions of Xcode gave up on it.
    var body: some View {
        NavigationStack {
            page
                .navigationTitle(active || prompt != nil ? "" : "New recording").navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .interactiveDismissDisabled(recorder.state != .idle)
                .task { await begin() }
                // The Stop button on the lock screen and in the Dynamic Island.
                .onAppear {
                    StopRecordingIntent.stop = { await stopFromOutside() }
                    PauseRecordingIntent.toggle = { if active { recorder.togglePause() } }
                }
                .onDisappear { StopRecordingIntent.stop = nil; PauseRecordingIntent.toggle = nil }
                .sensoryFeedback(trigger: recorder.state) { _, now in Self.feedback(for: now) }
        }
    }

    private var page: some View {
        VStack(spacing: 0) {
            question
            Spacer()
            if let countdown {
                CountdownRing(count: countdown, start: startNow)
                Spacer()
            } else {
                meter
                Spacer()
                controls
            }
            Text("Recordings are transcribed on this iPhone after you save.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 32).padding(.top, 28).padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity)
        .afterwordStyle()
        .background { Backdrop(tint: Theme.accent) }
        .animation(.snappy, value: countdown == nil)
    }

    @ViewBuilder private var question: some View {
        if let prompt {
            VStack(spacing: 14) {
                if let lead, countdown != nil {
                    Text(lead).font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                }
                Text(prompt).font(countdown == nil ? Theme.Fonts.question : Font.system(.title, design: .serif).italic()).uncutItalics()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 28).padding(.top, countdown == nil ? 24 : 48)
        }
    }

    /// The live waveform, the time so far, and anything that went wrong.
    @ViewBuilder private var meter: some View {
        Waveform(levels: recorder.levels, live: recorder.state == .recording)
            .frame(height: 140)
            .padding(.horizontal, 24)
            .accessibilityHidden(true)
        Text(recorder.elapsed.clock)
            .font(.system(size: 64, weight: .light).monospacedDigit())
            .contentTransition(.numericText())
            .padding(.top, 36)
            .accessibilityLabel("Recorded \(Int(recorder.elapsed)) seconds")
        Text(statusText).font(.subheadline).foregroundStyle(.secondary).padding(.top, 4)
        if let error = recorder.error {
            Text(error).font(.footnote).foregroundStyle(Theme.warning).multilineTextAlignment(.center).padding(.horizontal).padding(.top, 12)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { recorder.state == .idle ? dismiss() : (confirmCancel = true) }
                .confirmationDialog("Discard this recording?", isPresented: $confirmCancel, titleVisibility: .visible) {
                    Button("Discard", role: .destructive) { recorder.discard(); dismiss() }
                }
        }
        ToolbarItem(placement: .confirmationAction) {
            if active {
                Button("Save") { save() }.fontWeight(.semibold)
                    .foregroundStyle(Theme.onFill).tint(Theme.accentFill).buttonStyle(.borderedProminent)
            }
        }
    }

    /// Opening the recorder (the Record button or the voice check-in reminder) starts recording
    /// straight away; the big button then stops and saves. If the microphone isn't allowed yet,
    /// iOS asks first, and a refusal leaves the "Tap to record" state with an explanation.
    /// A question gets three seconds to be read first.
    private func begin() async {
        guard recorder.state == .idle, recorder.fileURL == nil else { return }
        if prompt != nil {
            for number in [3, 2, 1] {
                countdown = number
                guard (try? await Task.sleep(for: .seconds(1))) != nil, countdown != nil else { return }
            }
            countdown = nil
        }
        await recorder.start()
    }

    /// Firm when it's listening, light when it pauses. Saving has its own.
    private static func feedback(for state: VoiceRecorder.State) -> SensoryFeedback? {
        switch state {
        case .recording: .impact(weight: .medium)
        case .paused: .impact(weight: .light)
        case .idle, .starting: nil
        }
    }

    /// The Voice Memos-style control: a red dot starts, the red square stops and saves; pause sits to the left.
    private var controls: some View {
        HStack(spacing: 44) {
            Button { recorder.togglePause() } label: {
                Image(systemName: recorder.state == .paused ? "play.fill" : "pause.fill")
                    .font(.title3).frame(width: 52, height: 52)
                    .foregroundStyle(Theme.ink)
                    .background(Theme.well, in: Circle())
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(PressStyle())
            .opacity(active ? 1 : 0).disabled(!active)
            .accessibilityLabel(recorder.state == .paused ? "Resume recording" : "Pause recording")
            Button(action: primaryAction) {
                ZStack {
                    Circle().strokeBorder(Theme.line, lineWidth: 4).frame(width: 84, height: 84)
                    RoundedRectangle(cornerRadius: active ? 8 : 34, style: .continuous)
                        .fill(Theme.accentFill)
                        .frame(width: active ? 34 : 68, height: active ? 34 : 68)
                        .opacity(recorder.state == .starting ? 0.5 : 1)
                }
                .animation(.spring(duration: 0.3), value: recorder.state)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(active ? "Stop and save" : "Start recording")
            Button { confirmDiscard = true } label: {
                Image(systemName: "trash")
                    .font(.title3).frame(width: 52, height: 52)
                    .foregroundStyle(Theme.ink2)
                    .background(Theme.well, in: Circle())
            }
            .confirmationDialog("Discard this recording?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { recorder.discard(); dismiss() }
            }
            .buttonStyle(PressStyle())
            .opacity(active ? 1 : 0).disabled(!active)
            .accessibilityLabel("Discard recording")
        }
    }

    private var statusText: String {
        switch recorder.state {
        case .idle: "Tap to record"
        case .starting: "Starting…"
        case .recording: "Recording"
        case .paused: "Paused"
        }
    }

    private func startNow() {
        guard countdown != nil else { return }
        countdown = nil
        Task { await recorder.start() }
    }

    private func primaryAction() {
        switch recorder.state {
        case .idle: Task { await recorder.start() }
        case .starting: break
        case .recording, .paused: save()
        }
    }

    private func save() { Task { await saveRecording() } }

    private func saveRecording() async {
        guard let url = recorder.finish() else { recorder.discard(); dismiss(); return }
        Haptics.saved()
        dismiss()
        await library.addRecording(url, prompt: prompt, replyTo: replyTo)
    }

    /// Stopped without opening the app: file it away now, and leave the transcribing for when the app is open.
    private func stopFromOutside() async {
        guard active else { return }
        let app = UIApplication.shared
        if app.applicationState != .active { library.inBackground = true }
        let time = app.beginBackgroundTask(withName: "Save recording")
        await saveRecording()
        app.endBackgroundTask(time)
    }
}

/// The seconds until recording starts, in a ring that empties. Tap to start sooner.
private struct CountdownRing: View {
    let count: Int
    let start: () -> Void
    @State private var left = 1.0
    var body: some View {
        Button(action: start) {
            VStack(spacing: 20) {
                ZStack {
                    Circle().stroke(Theme.line, lineWidth: 6)
                    Circle().trim(from: 0, to: left).stroke(Theme.accentFill, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(count)").font(.system(size: 64, weight: .light)).contentTransition(.numericText(countsDown: true))
                        .animation(.snappy, value: count)
                }
                .frame(width: 150, height: 150)
                Text("Tap to start now").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onAppear { withAnimation(.linear(duration: 3)) { left = 0 } }
        .sensoryFeedback(.selection, trigger: count)
        .accessibilityLabel("Recording starts in \(count). Start now")
    }
}

/// Symmetric bars for recent input levels, newest on the right.
private struct Waveform: View {
    let levels: [Float]
    let live: Bool
    var body: some View {
        GeometryReader { proxy in
            let count = max(levels.count, 1)
            let spacing: CGFloat = 3
            let width = max(1, (proxy.size.width - spacing * CGFloat(count - 1)) / CGFloat(count))
            HStack(alignment: .center, spacing: spacing) {
                ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                    Capsule()
                        .fill(index > count - 4 && live ? Theme.ember : Theme.ink.opacity(0.8))
                        .frame(width: width, height: max(3, CGFloat(level) * proxy.size.height))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.linear(duration: 0.05), value: levels)
        }
    }
}
