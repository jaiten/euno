import AVFoundation
import XCTest
@testable import Afterword

final class AfterwordTests: XCTestCase {
    func testSearchRequiresAllTermsAcrossFields() {
        var note = VoiceNote(title: "After work", filename: "a.m4a", digest: "abc", recordedAt: Date(), duration: 60)
        note.segments = [TranscriptSegment(start: 0, text: "I talked about the garden")]
        note.mood = .calm
        XCTAssertTrue(note.matches("GARDEN calm"))
        XCTAssertFalse(note.matches("garden anxious"))
        XCTAssertTrue(note.matches(""))
    }
    func testRoundTripPreservesCorrectionsAndTimestamps() throws {
        var note = VoiceNote(title: "Monday", filename: "a.m4a", digest: "abc", recordedAt: Date(timeIntervalSince1970: 100), duration: 90)
        note.mood = .mixed; note.topics = ["family"]
        note.segments = [TranscriptSegment(start: 46, text: "Family")]
        let decoded = try JSONDecoder().decode(VoiceNote.self, from: JSONEncoder().encode(note))
        XCTAssertEqual(decoded.id, note.id)
        XCTAssertEqual(decoded.segments.first?.start, 46)
        XCTAssertEqual(decoded.mood, .mixed)
        XCTAssertEqual(decoded.recordedAt, note.recordedAt)
    }
    @MainActor func testInterruptedQueueRecoversAfterRestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(root: directory)
        var note = VoiceNote(title: "Interrupted", filename: "a.m4a", digest: "abc", recordedAt: Date(), duration: 5)
        note.status = .processing
        store.notes = [note]; store.save()
        let reopened = LibraryStore(root: directory)
        XCTAssertEqual(reopened.notes.first?.status, .queued)
    }
    func testEmptyTextHasNoSentimentOrTopics() {
        XCTAssertNil(TextAnalysis.sentiment("  "))
        XCTAssertEqual(TextAnalysis.topics(""), [])
    }
    @MainActor func testCorruptIndexIsPreserved() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let index = directory.appendingPathComponent("library.json")
        let original = Data("damaged index".utf8)
        try original.write(to: index)
        let store = LibraryStore(root: directory)
        XCTAssertNotNil(store.message)
        XCTAssertFalse(store.save())
        XCTAssertEqual(try Data(contentsOf: index), original)
    }

    // MARK: Voice Memos transfer

    /// Writes a short tone as a .wav, the format AVAudioFile can create in tests.
    private func makeAudio(at url: URL, seconds: Double = 0.5, frequency: Double = 440) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let frames = AVAudioFrameCount(16_000 * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = Float(sin(2 * .pi * frequency * Double(i) / 16_000) * 0.3) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    /// The async export API is iOS 18+; the app targets iOS 17.
    private func exportM4A(_ export: AVAssetExportSession, to url: URL) async throws {
        guard #available(iOS 18, *) else { throw XCTSkip("Needs iOS 18 to write test m4a files") }
        try await export.export(to: url, as: .m4a)
    }

    func testImportTitleKeepsVoiceMemosName() {
        XCTAssertEqual(VoiceNote.title(forImported: URL(fileURLWithPath: "/x/Grocery thoughts.m4a")), "Grocery thoughts")
        let legacy = URL(fileURLWithPath: "/x/\(UUID().uuidString)-New Recording 12.m4a")
        XCTAssertEqual(VoiceNote.title(forImported: legacy), "New Recording 12")
        XCTAssertEqual(VoiceNote.title(forImported: URL(fileURLWithPath: "/x/\(UUID().uuidString).m4a")).count, 36)
    }

    func testSharedFilenameUsesSuggestedName() {
        let source = URL(fileURLWithPath: "/tmp/abc123.m4a")
        XCTAssertEqual(SharedInbox.filename(suggested: "Walk home", source: source), "Walk home.m4a")
        XCTAssertEqual(SharedInbox.filename(suggested: "Walk home.m4a", source: source), "Walk home.m4a")
        XCTAssertEqual(SharedInbox.filename(suggested: "a/b: c", source: source), "a-b- c.m4a")
        XCTAssertEqual(SharedInbox.filename(suggested: nil, source: source), "abc123.m4a")
    }

    @MainActor func testDrainImportsStagedFoldersAndLooseFilesThenCleansUp() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let shareInbox = base.appendingPathComponent("Share"), openInbox = base.appendingPathComponent("Open")
        let staged = shareInbox.appendingPathComponent(UUID().uuidString)
        let pending = shareInbox.appendingPathComponent(".\(UUID().uuidString)")
        for dir in [staged, openInbox, pending] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        try makeAudio(at: staged.appendingPathComponent("Morning walk.wav"), frequency: 300)
        try makeAudio(at: openInbox.appendingPathComponent("Call with Sam.wav"), frequency: 500)
        try makeAudio(at: pending.appendingPathComponent("Still copying.wav"), frequency: 700)

        let store = LibraryStore(root: base.appendingPathComponent("Library"), inboxes: [openInbox, shareInbox])
        await store.drainInbox()

        XCTAssertEqual(Set(store.notes.map(\.title)), ["Morning walk", "Call with Sam"])
        XCTAssertTrue(store.notes.allSatisfy { $0.status == .queued && $0.duration > 0.4 })
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path), "staging folder should be removed once indexed")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: openInbox.path), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: pending.path), "partial copies must be left alone")

        // Sharing the same recording again is recognised as a duplicate and still cleaned up.
        let again = shareInbox.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: again, withIntermediateDirectories: true)
        try makeAudio(at: again.appendingPathComponent("Morning walk copy.wav"), frequency: 300)
        await store.drainInbox()
        XCTAssertEqual(store.notes.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: again.path))
    }

    @MainActor func testDrainRequestedDuringImportIsNotLost() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let inbox = base.appendingPathComponent("Inbox"), picked = base.appendingPathComponent("picked.wav")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try makeAudio(at: picked, frequency: 350)
        let store = LibraryStore(root: base.appendingPathComponent("Library"), inboxes: [inbox])
        let pickerImport = Task { await store.importFiles([picked]) }
        await Task.yield()
        try makeAudio(at: inbox.appendingPathComponent("Shared meanwhile.wav"), frequency: 650)
        await store.drainInbox()
        _ = await pickerImport.value
        for _ in 0..<50 where store.notes.count < 2 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(Set(store.notes.map(\.title)), ["picked", "Shared meanwhile"])
    }

    func testRecordingDateComesFromAudioMetadata() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let wav = base.appendingPathComponent("raw.wav"), m4a = base.appendingPathComponent("Voice memo.m4a")
        try makeAudio(at: wav, seconds: 1)
        let recorded = Date(timeIntervalSince1970: 1_700_000_000)
        let item = AVMutableMetadataItem()
        item.keySpace = .common; item.key = AVMetadataKey.commonKeyCreationDate as NSString
        item.value = ISO8601DateFormatter().string(from: recorded) as NSString
        let export = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: wav), presetName: AVAssetExportPresetAppleM4A))
        export.metadata = [item]
        try await exportM4A(export, to: m4a)

        let date = await AudioWorker.recordingDate(of: m4a)
        XCTAssertEqual(try XCTUnwrap(date).timeIntervalSince1970, recorded.timeIntervalSince1970, accuracy: 1)
        let imported = try await AudioWorker.shared.importFile(m4a, into: base)
        XCTAssertEqual(imported.date.timeIntervalSince1970, recorded.timeIntervalSince1970, accuracy: 1)
        let plain = await AudioWorker.recordingDate(of: wav)
        XCTAssertNil(plain)
    }

    @MainActor func testProcessingNeverRedoesAnalysedOrFailedNotes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(root: directory)
        var ready = VoiceNote(title: "Done", filename: "a.m4a", digest: "a", recordedAt: Date(), duration: 5)
        ready.status = .ready; ready.segments = [TranscriptSegment(start: 0, text: "kept as is")]; ready.topics = ["garden"]
        var failed = VoiceNote(title: "Broken", filename: "b.m4a", digest: "b", recordedAt: Date(), duration: 5)
        failed.status = .failed; failed.error = "earlier failure"
        store.notes = [ready, failed]; store.save()
        await store.processQueue()
        XCTAssertEqual(store.notes.map(\.status), [.ready, .failed])
        XCTAssertEqual(store.notes.first?.transcript, "kept as is")
        XCTAssertEqual(store.notes.first?.topics, ["garden"])
        XCTAssertNil(store.message, "no permission prompt or error when nothing is queued")
    }

    // MARK: Voice Memos transcripts

    private let memoJSON = #"{"attributedString":{"attributeTable":[{"timeRange":[0,0.5]},{"timeRange":[0.5,1.2]},{"timeRange":[1.2,2]},{"timeRange":[3,3.4]},{"timeRange":[3.4,4.1]}],"runs":["I",0," walked",1," home.",2," Felt",3," calm.",4]},"locale":{"identifier":"en_US","current":0}}"#

    private func box(_ type: String, _ body: Data) -> Data {
        var size = UInt32(8 + body.count).bigEndian
        var data = Data(bytes: &size, count: 4)
        data.append(Data(type.utf8)); data.append(body)
        return data
    }

    func testParsesVoiceMemosTranscriptRuns() throws {
        let segments = try XCTUnwrap(VoiceMemosTranscript.segments(fromJSON: Data(memoJSON.utf8)))
        XCTAssertEqual(segments.map(\.text), ["I walked home.", "Felt calm."])
        XCTAssertEqual(segments.map(\.start), [0, 3])
        XCTAssertNil(VoiceMemosTranscript.segments(fromJSON: Data("not json".utf8)))
        XCTAssertNil(VoiceMemosTranscript.segments(fromJSON: Data(#"{"attributedString":{"runs":[]}}"#.utf8)))
    }

    func testFindsTsrpBoxNestedInMetadata() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = box("ftyp", Data("M4A ".utf8)) + box("moov", box("trak", box("udta", box("tsrp", Data(memoJSON.utf8))))) + box("mdat", Data(count: 64))
        try file.write(to: url)
        XCTAssertEqual(VoiceMemosTranscript.segments(in: url)?.count, 2)
        try (box("ftyp", Data()) + box("mdat", Data(count: 32))).write(to: url)
        XCTAssertNil(VoiceMemosTranscript.segments(in: url))
    }

    @MainActor func testImportUsesEmbeddedTranscriptAndAnalysesWithoutSpeech() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let wav = base.appendingPathComponent("raw.wav"), memo = base.appendingPathComponent("Walk home.m4a")
        try makeAudio(at: wav, seconds: 1)
        let export = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: wav), presetName: AVAssetExportPresetAppleM4A))
        try await exportM4A(export, to: memo)
        // Append the transcript as a trailing metadata box, as a Voice Memos export carries one.
        let handle = try FileHandle(forWritingTo: memo)
        try handle.seekToEnd(); try handle.write(contentsOf: box("udta", box("tsrp", Data(memoJSON.utf8)))); try handle.close()

        let store = LibraryStore(root: base.appendingPathComponent("Library"))
        await store.importFiles([memo])
        let note = try XCTUnwrap(store.notes.first)
        XCTAssertEqual(note.transcript, "I walked home. Felt calm.")
        XCTAssertEqual(note.status, .queued)

        await store.processQueue()
        let analysed = try XCTUnwrap(store.notes.first)
        XCTAssertEqual(analysed.status, .ready, analysed.error ?? "")
        XCTAssertEqual(analysed.transcript, "I walked home. Felt calm.")
        XCTAssertNotNil(analysed.features)
    }

    // MARK: History

    private func note(_ title: String, _ date: Date, _ mood: Mood = .unassigned) -> VoiceNote {
        var note = VoiceNote(title: title, filename: "\(title).m4a", digest: title, recordedAt: date, duration: 10)
        note.mood = mood
        return note
    }

    func testLibraryGroupsByRecencyNewestFirst() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_699_995_600) // Tue 14 Nov 2023, 21:00 UTC
        let groups = LibraryGroup.make([
            note("morning", now.addingTimeInterval(-12 * 3600)), note("evening", now.addingTimeInterval(-3600)),
            note("yesterday", now.addingTimeInterval(-86_400)), note("lastWeek", now.addingTimeInterval(-4 * 86_400)),
            note("october", now.addingTimeInterval(-30 * 86_400)), note("lastYear", now.addingTimeInterval(-400 * 86_400))
        ], now: now, calendar: calendar)
        XCTAssertEqual(groups.map(\.notes).map { $0.map(\.title) },
                       [["evening", "morning"], ["yesterday"], ["lastWeek"], ["october"], ["lastYear"]])
        XCTAssertEqual(Array(groups.map(\.title).prefix(3)), ["Today", "Yesterday", "Previous 7 Days"])
    }

    func testWeeklyMoodsCountsOnlyLabelledNotesInRange() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let lastWeek = now.addingTimeInterval(-7 * 86_400), longAgo = now.addingTimeInterval(-200 * 86_400)
        let weekly = History.weeklyMoods([note("a", now, .calm), note("b", now, .calm), note("c", now, .sad),
                                          note("d", lastWeek, .happy), note("e", now), note("f", longAgo, .sad)],
                                         weeks: 12, now: now, calendar: calendar)
        XCTAssertEqual(weekly.map(\.count).reduce(0, +), 4)
        XCTAssertEqual(weekly.filter { $0.mood == .calm }.first?.count, 2)
        XCTAssertEqual(Set(weekly.map(\.week)).count, 2)
        XCTAssertEqual(History.mostCommonMood([note("a", now, .calm), note("b", now, .calm), note("c", now, .sad)]), .calm)
        XCTAssertNil(History.mostCommonMood([note("a", now)]))
    }

    func testTimelineGroupsByDayAndPrefersYourOwnMood() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var perceived = note("perceived", now.addingTimeInterval(-60))
        perceived.insight = NoteInsight(summary: "s", suggestedMood: .anxious, feelings: ["tense"], observation: "", question: "",
                                        needsSupport: false, source: .cloudAI)
        var labelled = perceived; labelled.id = UUID(); labelled.title = "labelled"; labelled.mood = .calm
        let days = History.timeline([note("yesterday", now.addingTimeInterval(-86_400), .sad), perceived, labelled], calendar: calendar)
        XCTAssertEqual(days.map { $0.notes.map(\.title) }, [["perceived", "labelled"], ["yesterday"]])
        XCTAssertEqual(History.mood(of: perceived)?.mood, .anxious)
        XCTAssertEqual(History.mood(of: perceived)?.perceived, true)
        XCTAssertEqual(History.mood(of: labelled)?.mood, .calm)
        XCTAssertEqual(History.mood(of: labelled)?.perceived, false)
        XCTAssertNil(History.mood(of: note("none", now)))
    }

    // MARK: Recorder

    func testRecordingFilenameMakesAReadableTitle() {
        var components = DateComponents(); components.year = 2026; components.month = 12; components.day = 14; components.hour = 18; components.minute = 5
        let date = Calendar.current.date(from: components)!
        let name = VoiceRecorder.filename(for: date)
        XCTAssertEqual(name, "Recording Dec 14 at 6.05 PM.m4a")
        XCTAssertEqual(VoiceNote.title(forImported: URL(fileURLWithPath: "/tmp/\(name)")), "Recording Dec 14 at 6.05 PM")
    }

    @MainActor func testSavedRecordingIsImportedThroughTheInbox() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let inbox = base.appendingPathComponent("Inbox"), scratch = base.appendingPathComponent("rec")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let recording = scratch.appendingPathComponent("Recording Dec 14 at 6.05 PM.wav")
        try makeAudio(at: recording)
        let store = LibraryStore(root: base.appendingPathComponent("Library"), inboxes: [inbox])
        await store.addRecording(recording)
        XCTAssertEqual(store.notes.map(\.title), ["Recording Dec 14 at 6.05 PM"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: inbox.path), [])
    }

    /// Without injected inboxes, recordings are staged in the library's own folder, never Documents/Inbox,
    /// which iOS makes read-only for the app on a real iPhone.
    @MainActor func testRecordingsAreStagedInAFolderTheAppOwns() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let scratch = base.appendingPathComponent("rec")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let recording = scratch.appendingPathComponent("Recording Dec 16 at 9.00 AM.wav")
        try makeAudio(at: recording)
        let documentsInbox = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Inbox")
        let before = (try? FileManager.default.contentsOfDirectory(atPath: documentsInbox.path)) ?? []
        let library = base.appendingPathComponent("Library")
        let store = LibraryStore(root: library, autoProcess: false)
        await store.addRecording(recording)
        XCTAssertFalse(store.message?.contains("Couldn't") ?? false, store.message ?? "")
        XCTAssertTrue(store.notes.contains { $0.title == "Recording Dec 16 at 9.00 AM" })
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: documentsInbox.path)) ?? [], before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.appendingPathComponent("Recordings").path), [])
    }

    /// Answering a reflection's question out loud links the new note to the one it follows up.
    @MainActor func testAnAnswerIsLinkedToTheNoteItFollowsUp() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let scratch = base.appendingPathComponent("rec")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let recording = scratch.appendingPathComponent("Recording Dec 16 at 9.30 AM.wav")
        try makeAudio(at: recording)
        let store = LibraryStore(root: base.appendingPathComponent("Library"), autoProcess: false)
        let parent = UUID()
        await store.addRecording(recording, prompt: "What would help?", replyTo: parent)
        let answer = try XCTUnwrap(store.notes.first { $0.title == "Recording Dec 16 at 9.30 AM" })
        XCTAssertEqual(answer.replyTo, parent)
        XCTAssertEqual(answer.prompt, "What would help?")
        XCTAssertEqual(store.replies(to: parent).map(\.id), [answer.id])
    }

    // MARK: Companion

    func testBasicInsightSuggestsMoodFromWordingOnly() {
        XCTAssertEqual(Companion.basicInsight(transcript: "Great day", sentiment: 0.8).suggestedMood, .happy)
        XCTAssertEqual(Companion.basicInsight(transcript: "Awful day", sentiment: -0.7).suggestedMood, .sad)
        XCTAssertEqual(Companion.basicInsight(transcript: "Went to the shop", sentiment: 0).suggestedMood, .calm)
        XCTAssertNil(Companion.basicInsight(transcript: "", sentiment: nil).suggestedMood)
        XCTAssertEqual(Companion.basicInsight(transcript: "x", sentiment: 0.5).source, .basic)
    }

    func testCrisisLanguageAlwaysShowsSupport() async {
        XCTAssertTrue(Companion.mentionsCrisis("Sometimes I think everyone would be better off without me"))
        XCTAssertTrue(Companion.mentionsCrisis("I keep thinking about Suicide"))
        XCTAssertFalse(Companion.mentionsCrisis("This deadline is killing me, I could die of embarrassment"))
        let insight = await Companion.insight(title: "Night", transcript: "I want to die, I can't do this", sentiment: -0.9, cloud: .some(nil))
        XCTAssertTrue(insight.needsSupport)
    }

    func testCompanionNeverOverwritesOwnMoodAndOldLibrariesStillLoad() throws {
        let old = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","title":"Old","filename":"a.m4a","digest":"d","importedAt":0,"recordedAt":0,"duration":1,"status":"ready","segments":[],"topics":[],"mood":"calm","reflection":""}]"#
        var notes = try JSONDecoder().decode([VoiceNote].self, from: Data(old.utf8))
        XCTAssertNil(notes[0].insight)
        notes[0].insight = Companion.basicInsight(transcript: "Brilliant", sentiment: 0.9)
        XCTAssertEqual(notes[0].mood, .calm)
        XCTAssertEqual(notes[0].insight?.suggestedMood, .happy)
        let round = try JSONDecoder().decode([VoiceNote].self, from: JSONEncoder().encode(notes))
        XCTAssertEqual(round[0].insight, notes[0].insight)
    }

    func testOnDeviceAIReflectsWhenAvailable() async throws {
        guard Companion.appleAvailable else { throw XCTSkip("Apple Intelligence isn't available here") }
        let insight = await Companion.insight(title: "Evening",
            transcript: "Finally finished the big project at work. I'm exhausted but honestly so relieved, and I celebrated with a long walk by the river.",
            sentiment: 0.4, cloud: .some(nil))
        print("AI insight:", insight)
        XCTAssertEqual(insight.source, .onDeviceAI)
        XCTAssertFalse(insight.summary.isEmpty)
        XCTAssertFalse(insight.question.isEmpty)
        XCTAssertNotNil(insight.suggestedMood)
        XCTAssertFalse(insight.needsSupport)
    }
}
