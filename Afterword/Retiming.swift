import Speech
import UIKit

/// Finds out when each word of an older transcript is said, so a name or a quote plays from the right spot.
/// The recording is listened to again on the phone, only for its times: the words stay exactly as they are.
enum Retiming {
    /// Fewer words than this recognised, and the times can't be trusted.
    static let enough = 0.6

    /// The same words in short phrases, each with when it's said. Nil if what was heard doesn't match what's written.
    static func retimed(_ text: String, heard: [TranscriptSegment]) -> [TranscriptSegment]? {
        let written = text.split(separator: " ").map(String.init)
        let mine = written.map(QuoteFinder.normalize)
        let theirs = heard.flatMap { part in part.text.split(whereSeparator: \.isWhitespace).map { (word: QuoteFinder.normalize(String($0)), start: part.start) } }
        guard !mine.isEmpty, !theirs.isEmpty else { return nil }

        // Walk both together. Where they differ, skip the fewest words that bring them back in step for two in a row.
        var starts = [Double?](repeating: nil, count: mine.count)
        var i = 0, j = 0, matched = 0
        let reach = 40
        func same(_ a: Int, _ b: Int) -> Bool { !mine[a].isEmpty && mine[a] == theirs[b].word }
        func inStep(_ a: Int, _ b: Int) -> Bool {
            guard a < mine.count, b < theirs.count, same(a, b) else { return false }
            return a + 1 >= mine.count || b + 1 >= theirs.count || same(a + 1, b + 1)
        }
        while i < mine.count, j < theirs.count {
            if same(i, j) { starts[i] = theirs[j].start; matched += 1; i += 1; j += 1; continue }
            var found: (Int, Int)?
            search: for skipped in 1...reach {
                for a in 0...skipped where inStep(i + a, j + skipped - a) { found = (i + a, j + skipped - a); break search }
            }
            if let found { (i, j) = found } else { i += 1; j += 1 }
        }
        let words = mine.filter { !$0.isEmpty }.count
        guard words > 0, Double(matched) >= Double(words) * enough else { return nil }

        // Words heard differently fall evenly between the ones either side.
        var last: Int?
        for k in starts.indices where starts[k] != nil {
            if let last, k - last > 1, let from = starts[last], let to = starts[k] {
                for m in (last + 1)..<k { starts[m] = from + (to - from) * Double(m - last) / Double(k - last) }
            }
            last = k
        }
        let phrases = TranscriptSegment.phrases(written.enumerated().map { (($0.offset == 0 ? "" : " ") + $0.element, starts[$0.offset]) })
        // Never at the cost of a word.
        return phrases.map(\.text).joined(separator: " ") == text ? phrases : nil
    }

    /// Every word in a recording with its time: from Voice Memos' own transcript if it's still in the file, or by listening.
    @MainActor static func listen(_ url: URL) async throws -> [TranscriptSegment] {
        if let words = await Task.detached(priority: .utility, operation: { VoiceMemosTranscript.segments(in: url, most: 1) }).value { return words }
        return try await SpeechService().transcribe(file: url, most: 1) { _ in }
    }

    /// Listening needs no question asked: this is never worth a permission prompt.
    @MainActor static var available: Bool { SpeechService.modernAvailable || SFSpeechRecognizer.authorizationStatus() == .authorized }
}

extension VoiceNote {
    /// A phrase too long to find a moment in. Counted in bytes, so it's cheap to ask of every note.
    var needsTiming: Bool {
        timed != true && status == .ready && hasAudio && segments.contains { $0.text.utf8.count > 90 }
    }
}

extension LibraryStore {
    /// How many older notes only have estimated word times.
    var untimed: Int { notes.reduce(0) { $0 + ($1.needsTiming ? 1 : 0) } }

    /// The phone has nothing better to do, and isn't hot or saving its battery.
    private var canListen: Bool {
        let phone = ProcessInfo.processInfo
        return !processing && !importing && !inBackground && UIApplication.shared.applicationState != .background
            && !phone.isLowPowerModeEnabled && phone.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
    }

    /// Times older notes one by one while the app is open and idle: ones that mention people first, newest first.
    /// Stops when there's something more important to do, and carries on from there next time.
    func retimeNotes(listen: @MainActor (URL) async throws -> [TranscriptSegment] = Retiming.listen) async {
        await untilLoaded()
        guard !retiming else { return }
        retiming = true
        defer { retiming = false }
        var tried = Set<UUID>(), failures = 0
        // Kept back and put in together, so the lists on screen aren't rebuilt for every note.
        var done: [(id: UUID, text: String, segments: [TranscriptSegment]?)] = []
        func keep() {
            guard !done.isEmpty else { return }
            var all = notes
            for result in done {
                // Edited meanwhile? Then those times are for other words.
                guard let index = all.firstIndex(where: { $0.id == result.id }), all[index].transcript == result.text else { continue }
                if let segments = result.segments { all[index].segments = segments }
                all[index].timed = true
            }
            done = []
            notes = all
            save()
        }
        let order = notes.filter(\.needsTiming).sorted {
            let first = $0.insight?.people?.isEmpty == false, second = $1.insight?.people?.isEmpty == false
            return first == second ? $0.recordedAt > $1.recordedAt : first
        }.map(\.id)
        for id in order where tried.insert(id).inserted {
            guard canListen, !Task.isCancelled else { break }
            guard let note = notes.first(where: { $0.id == id }), note.needsTiming else { continue }
            let text = note.transcript
            do {
                let heard = try await listen(audioURL(note))
                let segments = await Task.detached(priority: .utility) { Retiming.retimed(text, heard: heard) }.value
                done.append((id, text, segments))
                failures = 0
            } catch {
                // Tried again another time; if nothing works, the transcriber isn't there just now.
                failures += 1
                if failures >= 5 { break }
            }
            if done.count >= 10 { keep() }
        }
        keep()
    }
}
