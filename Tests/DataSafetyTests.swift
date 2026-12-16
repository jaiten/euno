import XCTest
@testable import Afterword

@MainActor
final class DataSafetyTests: XCTestCase {
    private func makeStore() -> (LibraryStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (LibraryStore(root: directory, inboxes: [], autoProcess: false), directory)
    }
    private func addNote(_ store: LibraryStore, text: String = "A walk helped.", duration: Double = 30) -> VoiceNote {
        var note = VoiceNote(title: "Walk", filename: "\(UUID().uuidString).m4a", digest: UUID().uuidString, recordedAt: Date(), duration: duration)
        note.segments = [TranscriptSegment(start: 0, text: text)]
        note.status = .ready
        FileManager.default.createFile(atPath: store.audioURL(note).path, contents: Data("audio".utf8))
        store.notes.append(note); store.save()
        return note
    }

    func testDeleteMovesToRecentlyDeletedAndRestores() {
        let (store, dir) = makeStore(); defer { try? FileManager.default.removeItem(at: dir) }
        let note = addNote(store)
        store.delete(note.id)
        XCTAssertTrue(store.notes.isEmpty)
        XCTAssertEqual(store.trash.map(\.id), [note.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audioURL(note).path), "audio is kept while it's in Recently deleted")

        let reopened = LibraryStore(root: dir, inboxes: [], autoProcess: false)
        XCTAssertEqual(reopened.trash.count, 1, "Recently deleted survives a relaunch")
        reopened.restore(note.id)
        XCTAssertEqual(reopened.notes.map(\.id), [note.id])
        XCTAssertNil(reopened.notes.first?.deletedAt)
        XCTAssertTrue(reopened.trash.isEmpty)
    }

    func testPurgeRemovesOnlyOldNotesAndTheirAudio() {
        let (store, dir) = makeStore(); defer { try? FileManager.default.removeItem(at: dir) }
        let old = addNote(store), recent = addNote(store)
        store.delete(old.id); store.delete(recent.id)
        store.purge(now: Date().addingTimeInterval(LibraryStore.keepDeletedFor - 60))
        XCTAssertEqual(store.trash.count, 2, "nothing is past 30 days yet")
        store.purge([old.id])
        XCTAssertEqual(store.trash.map(\.id), [recent.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.audioURL(old).path))
        store.purge(now: Date().addingTimeInterval(LibraryStore.keepDeletedFor + 60))
        XCTAssertTrue(store.trash.isEmpty)
    }

    func testTinyOrSilentFailuresBecomeQuietNotes() throws {
        let (store, dir) = makeStore(); defer { try? FileManager.default.removeItem(at: dir) }
        var tiny = VoiceNote(title: "t", filename: "t.m4a", digest: "t", recordedAt: Date(), duration: 0.8)
        tiny.status = .failed; tiny.error = "Something broke"
        var silent = VoiceNote(title: "s", filename: "s.m4a", digest: "s", recordedAt: Date(), duration: 20)
        silent.status = .failed; silent.error = "No speech was recognized. Paste a transcript or retry."
        var broken = VoiceNote(title: "b", filename: "b.m4a", digest: "b", recordedAt: Date(), duration: 20)
        broken.status = .failed; broken.error = "Recognizer crashed"
        store.notes = [tiny, silent, broken]; store.save()
        let reopened = LibraryStore(root: dir, inboxes: [], autoProcess: false)
        let byTitle = Dictionary(uniqueKeysWithValues: reopened.notes.map { ($0.title, $0) })
        XCTAssertTrue(try XCTUnwrap(byTitle["t"]).isQuiet)
        XCTAssertTrue(try XCTUnwrap(byTitle["s"]).isQuiet)
        XCTAssertEqual(byTitle["b"]?.status, .failed, "a real failure still shows as one")
    }

    func testBackupRoundTrip() throws {
        let (store, dir) = makeStore(); defer { try? FileManager.default.removeItem(at: dir) }
        let note = addNote(store, text: "Called my sister and felt better.")
        var checkIn = CheckIn(); checkIn.emotions = ["calm", "hopeful"]; checkIn.intensity = 2; checkIn.doing = ["Resting"]
        store.saveCheckIn(checkIn)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.backupWrapper(includeAudio: true).write(to: folder, options: .atomic, originalContentsURL: nil)
        let markdown = try String(contentsOf: folder.appendingPathComponent("Afterword.md"), encoding: .utf8)
        XCTAssertTrue(markdown.contains("Called my sister"), markdown)
        XCTAssertTrue(markdown.contains("calm & hopeful"), markdown)
        let csv = try String(contentsOf: folder.appendingPathComponent("check-ins.csv"), encoding: .utf8)
        XCTAssertTrue(csv.contains("\"calm; hopeful\""), csv)

        let (fresh, freshDir) = makeStore(); defer { try? FileManager.default.removeItem(at: freshDir) }
        let result = try XCTUnwrap(fresh.restoreBackup(from: folder))
        XCTAssertEqual(result.notes, 1); XCTAssertEqual(result.checkIns, 1)
        XCTAssertEqual(fresh.notes.first?.transcript, note.transcript)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.audioURL(note).path))
        XCTAssertEqual(fresh.restoreBackup(from: folder)?.notes, 0, "restoring twice adds nothing")
    }

    func testHealthValence() {
        var calm = CheckIn(); calm.emotions = ["calm"]; calm.intensity = 3
        XCTAssertEqual(HealthSync.valence(for: calm) ?? 0, 0.95, accuracy: 0.001)
        var tense = CheckIn(); tense.emotions = ["stressed"]; tense.intensity = 1
        XCTAssertEqual(HealthSync.valence(for: tense) ?? 0, -0.35, accuracy: 0.001)
        var mixed = CheckIn(); mixed.emotions = ["sad", "calm"]
        XCTAssertEqual(HealthSync.valence(for: mixed) ?? 1, 0, accuracy: 0.001)
        XCTAssertNil(HealthSync.valence(for: CheckIn()))
    }

    func testFeelingFamilyOfANote() {
        var note = VoiceNote(title: "n", filename: "f", digest: "d", recordedAt: Date(), duration: 10)
        note.mood = .sad
        XCTAssertEqual(FeelingArea.of(note), .lowUnpleasant)
        note.mood = .unassigned
        XCTAssertNil(FeelingArea.of(note))
    }

    func testWeekOverviewIsTheCalendarWeeksOverview() {
        let (store, dir) = makeStore(); defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertTrue(store.currentWeek.isCurrent)
        XCTAssertEqual(store.recentWeeks.last?.id, store.currentWeek.id)
        _ = addNote(store)
        XCTAssertTrue(store.feelingMix(in: store.currentWeek).isEmpty, "no reflection yet, so no feelings")
    }
}

@MainActor
final class StaleIndexTests: XCTestCase {
    /// Deleting a different note while one is being worked on must not shift edits onto the wrong note.
    func testDeleteAnotherNoteWhileProcessing() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(root: directory, inboxes: [], autoProcess: false)
        var busy = VoiceNote(title: "busy", filename: "b.m4a", digest: "b", recordedAt: Date(), duration: 10)
        busy.status = .processing
        let other = VoiceNote(title: "other", filename: "o.m4a", digest: "o", recordedAt: Date(), duration: 10)
        store.notes = [other, busy]
        XCTAssertFalse(store.delete(busy.id), "the note being worked on can't be deleted")
        XCTAssertTrue(store.delete(other.id), "another note can, even while something is processing")
        XCTAssertEqual(store.notes.map(\.title), ["busy"])
    }
}
