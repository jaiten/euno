import AVFoundation
import SwiftUI

/// The shape of a recording: how loud it is at a few dozen points along it, 0 to 1.
/// Reads a sliver at each point rather than the whole file, so an hour-long walk is as quick as a minute.
actor WavePeaks {
    static let shared = WavePeaks()
    static let count = 56
    private var known: [String: [Float]] = [:]

    func peaks(for url: URL) -> [Float] {
        let key = url.lastPathComponent
        if let found = known[key] { return found }
        let peaks = Self.measure(url)
        if !peaks.isEmpty { known[key] = peaks }
        return peaks
    }

    static func measure(_ url: URL, count: Int = count) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_096) else { return [] }
        let step = Double(file.length) / Double(count)
        var levels: [Float] = []
        for i in 0..<count {
            file.framePosition = AVAudioFramePosition(Double(i) * step)
            let frames = AVAudioFrameCount(max(1, min(step, 4_096)))
            guard (try? file.read(into: buffer, frameCount: frames)) != nil, let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else {
                levels.append(0); continue
            }
            var sum: Float = 0
            for n in 0..<Int(buffer.frameLength) { sum += data[n] * data[n] }
            levels.append((sum / Float(buffer.frameLength)).squareRoot())
        }
        guard let loudest = levels.max(), loudest > 0 else { return levels }
        // The square root lifts quiet speech, so it still reads as speech beside a loud moment.
        return levels.map { ($0 / loudest).squareRoot() }
    }
}

/// The recording as a wave you can drag to any point.
struct WaveScrubber: View {
    let url: URL
    let duration: Double
    @ObservedObject var player: AudioPlayer
    /// Where your finger is while dragging, as a time.
    @Binding var dragging: Double?
    @State private var peaks: [Float] = []

    var body: some View {
        let time = dragging ?? player.currentTime
        let progress = duration > 0 ? min(1, time / duration) : 0
        GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(0..<WavePeaks.count, id: \.self) { i in
                    let level = i < peaks.count ? CGFloat(peaks[i]) : 0
                    Capsule()
                        .fill((Double(i) + 0.5) / Double(WavePeaks.count) <= progress ? Theme.accent : Theme.ink3.opacity(0.45))
                        .frame(width: 2.5, height: max(3, level * geo.size.height))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { dragging = min(max($0.location.x / max(geo.size.width, 1), 0), 1) * duration }
                .onEnded { value in
                    player.seek(url, to: min(max(value.location.x / max(geo.size.width, 1), 0), 1) * duration)
                    dragging = nil
                })
        }
        .animation(.snappy(duration: 0.3), value: peaks)
        .sensoryFeedback(.selection, trigger: dragging != nil)
        .task(id: url) { peaks = await WavePeaks.shared.peaks(for: url) }
        .accessibilityElement()
        .accessibilityLabel("Position in the recording")
        .accessibilityValue("\(time.clock) of \(duration.clock)")
        .accessibilityAdjustableAction { player.seek(url, to: player.currentTime + ($0 == .increment ? 15 : -15)) }
    }
}

struct PlayButton: View {
    let url: URL
    var size: CGFloat = 44
    /// In lists, where a column of filled circles would shout.
    var quiet = false
    @ObservedObject var player: AudioPlayer
    var body: some View {
        let playing = player.isPlaying(url)
        Button { Haptics.tap(); player.toggle(url) } label: {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(quiet ? Theme.ink : Theme.onFill)
                .frame(width: size, height: size)
                .background(quiet ? Theme.well : Theme.accentFill, in: Circle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(playing ? "Pause" : "Play recording")
    }
}

/// Floats over the bottom of a note. At rest: Transcript, and a round play button. While it plays, the button stays
/// where it is and the wave opens beside it to skip through, with the transcript still one tap away.
struct NotePlayer: View {
    let note: VoiceNote
    let url: URL
    @ObservedObject var player: AudioPlayer
    let openTranscript: () -> Void
    @State private var dragging: Double?

    var body: some View {
        // Letting go of the wave mustn't close it, so a drag keeps it open too.
        let open = note.hasAudio && (player.isPlaying(url) || dragging != nil)
        VStack(alignment: .trailing, spacing: 8) {
            if let error = player.error { WarningLine(text: error) }
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    if open {
                        if note.hasWords {
                            Button(action: openTranscript) {
                                Image(systemName: "text.quote").font(.body.weight(.medium)).foregroundStyle(Theme.ink)
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Follow along in the transcript")
                        }
                        WaveScrubber(url: url, duration: note.duration, player: player, dragging: $dragging)
                            .frame(height: 32)
                            .padding(.leading, note.hasWords ? 0 : 12)
                        Text((dragging ?? player.currentTime).clock)
                            .font(.caption.monospacedDigit()).foregroundStyle(Theme.ink2)
                            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                            .fixedSize()
                            .accessibilityHidden(true)
                    } else if note.hasWords {
                        Button(action: openTranscript) {
                            Label("Transcript", systemImage: "text.quote")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                                .lineLimit(1).fixedSize()
                                .frame(minHeight: 44).padding(.leading, 16).padding(.trailing, note.hasAudio ? 4 : 16)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    }
                    if note.hasAudio { PlayButton(url: url, size: 52, player: player) }
                }
                .padding(5)
                .floatingGlass()
            }
        }
        .padding(.horizontal, Theme.Space.margin).padding(.top, 8).padding(.bottom, 6)
        .animation(.snappy(duration: 0.3), value: open)
    }
}

/// Under the transcript: the wave on its own line, then speed, 15 seconds back, play, 15 seconds on, and share.
struct TranscriptPlayerBar: View {
    let note: VoiceNote
    let url: URL
    @ObservedObject var player: AudioPlayer
    @State private var dragging: Double?

    var body: some View {
        VStack(spacing: 8) {
            if note.hasAudio {
                WaveScrubber(url: url, duration: note.duration, player: player, dragging: $dragging).frame(height: 38)
                HStack {
                    Text((dragging ?? player.currentTime).clock)
                    Spacer()
                    Text(note.duration.clock)
                }
                .font(.caption.monospacedDigit()).foregroundStyle(Theme.ink2)
                .accessibilityHidden(true)
            }
            HStack(spacing: 0) {
                if note.hasAudio {
                    SpeedButton(player: player).frame(maxWidth: .infinity)
                    skip(-15, "gobackward.15", "Back 15 seconds")
                    PlayButton(url: url, size: 56, player: player).frame(maxWidth: .infinity)
                    skip(15, "goforward.15", "Forward 15 seconds")
                } else { Spacer() }
                ShareLink(item: note.transcript) {
                    Image(systemName: "square.and.arrow.up").font(.title3).foregroundStyle(Theme.ink)
                        .frame(maxWidth: note.hasAudio ? .infinity : 44, minHeight: 44).contentShape(Rectangle())
                }
                .disabled(!note.hasWords)
                .accessibilityLabel("Share transcript")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .playerBarBackground()
    }

    private func skip(_ seconds: Double, _ symbol: String, _ label: String) -> some View {
        Button { Haptics.tap(); player.seek(url, to: player.currentTime + seconds) } label: {
            Image(systemName: symbol).font(.title2).foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
    }
}

extension View {
    /// Something that floats over the page: Liquid Glass where iOS has it, frosted elsewhere. A capsule unless given a radius.
    @ViewBuilder func floatingGlass(cornerRadius: CGFloat = 200) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if compiler(>=6.2)
        if #available(iOS 26, *) { glassEffect(.regular, in: shape) } else { frosted(shape) }
        #else
        frosted(shape)
        #endif
    }
    private func frosted(_ shape: RoundedRectangle) -> some View {
        background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(Theme.line.opacity(0.8), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
    }
    fileprivate func playerBarBackground() -> some View {
        padding(.horizontal, Theme.Space.margin)
            .padding(.top, 12).padding(.bottom, 8)
            .background(Theme.canvas)
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 0.5) }
    }
}
