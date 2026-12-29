import SwiftUI
import UniformTypeIdentifiers

/// A backup is a plain folder you can keep in Files or iCloud Drive:
///   Afterword.md       everything readable: each note's reflection, transcript and your thoughts, and your check-ins
///   check-ins.csv      check-ins for a spreadsheet
///   Data/              the app's own files, so the folder can be restored
///   Audio/             the recordings (optional)
enum Backup {
    static let dataFiles = ["library.json", "checkins.json", "memories.json", "periods.json", "people.json", "chats.json"]

    static func folderName(_ date: Date = Date()) -> String {
        "Afterword " + date.formatted(.iso8601.year().month().day())
    }

    /// Everything you've recorded, as one readable document, newest first.
    static func markdown(notes: [VoiceNote], checkIns: [CheckIn]) -> String {
        var out = "# Afterword\n\nExported \(Date().formatted(date: .long, time: .shortened)). \(notes.count) notes, \(checkIns.count) check-ins.\n"
        for note in notes.sorted(by: { $0.recordedAt > $1.recordedAt }) {
            out += "\n---\n\n## \(note.title)\n\n"
            out += "*\(note.recordedAt.formatted(date: .complete, time: .shortened)) · \(note.duration.clock)*"
            if let original = note.originalName, !original.isEmpty, original != note.title { out += " · imported as “\(original)”" }
            out += "\n\n"
            if let mix = note.insight?.mix, !mix.isEmpty {
                out += "**Felt:** " + mix.map { "\($0.feeling) \(Int(($0.share * 100).rounded()))%" }.joined(separator: ", ") + "\n\n"
            }
            if let insight = note.insight, insight.isDeep {
                if let takeaway = insight.takeaway { out += "> \(takeaway)\n\n" }
                out += insight.summary + "\n\n"
                if !insight.question.isEmpty { out += "*\(insight.question)*\n\n" }
                if let threads = insight.threads, !threads.isEmpty {
                    for thread in threads {
                        out += "**\(thread.topic).** \(thread.detail)\n\n"
                        if let points = thread.points, !points.isEmpty { out += points.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
                    }
                } else if let points = insight.keyPoints, !points.isEmpty { out += points.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
            }
            if !note.reflection.isEmpty { out += "**Your thoughts:** \(note.reflection)\n\n" }
            if note.hasWords { out += "### Transcript\n\n\(note.transcript)\n" }
        }
        if !checkIns.isEmpty {
            out += "\n---\n\n## Check-ins\n\n"
            for checkIn in checkIns.sorted(by: { $0.date > $1.date }) {
                out += "- **\(checkIn.date.formatted(date: .abbreviated, time: .shortened))** · " + ([checkIn.intensityWord, checkIn.feelingText].compactMap { $0 }.joined(separator: " "))
                if !checkIn.note.isEmpty { out += " — \(checkIn.note)" }
                out += "\n"
            }
        }
        return out
    }

    static func csv(_ checkIns: [CheckIn]) -> String {
        func field(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var rows = ["date,feelings,how strongly,energy,sleep,stress,connection,doing,with,note"]
        for c in checkIns.sorted(by: { $0.date < $1.date }) {
            let felt = [c.date.formatted(.iso8601), (c.emotions ?? []).joined(separator: "; "), c.intensityWord ?? ""].map(field)
            let ratings = CheckIn.Measure.allCases.map { m in c.ratings[m].map(String.init) ?? "" }
            let rest = [(c.doing ?? []).joined(separator: "; "), (c.with ?? []).joined(separator: "; "), c.note].map(field)
            rows.append((felt + ratings + rest).joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }
}

extension LibraryStore {
    /// The backup folder, ready to save to Files.
    func backupWrapper(includeAudio: Bool) -> FileWrapper {
        LibraryStore.flushSaves()
        var children: [String: FileWrapper] = [:]
        children["Afterword.md"] = FileWrapper(regularFileWithContents: Data(Backup.markdown(notes: notes, checkIns: checkIns).utf8))
        children["check-ins.csv"] = FileWrapper(regularFileWithContents: Data(Backup.csv(checkIns).utf8))
        var data: [String: FileWrapper] = [:]
        for name in Backup.dataFiles {
            if let contents = try? Data(contentsOf: root.appendingPathComponent(name)) {
                data[name] = FileWrapper(regularFileWithContents: contents)
            }
        }
        children["Data"] = FileWrapper(directoryWithFileWrappers: data)
        if includeAudio {
            var audio: [String: FileWrapper] = [:]
            for note in notes where note.hasAudio {
                if let file = try? FileWrapper(url: audioURL(note)) { audio[note.filename] = file }
            }
            children["Audio"] = FileWrapper(directoryWithFileWrappers: audio)
        }
        let folder = FileWrapper(directoryWithFileWrappers: children)
        folder.preferredFilename = Backup.folderName()
        return folder
    }

    /// Brings back notes, check-ins and memories from a backup folder. Anything already here is kept as it is.
    @discardableResult
    func restoreBackup(from folder: URL) -> (notes: Int, checkIns: Int)? {
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let data = folder.appendingPathComponent("Data")
        guard let saved = try? JSONDecoder().decode([VoiceNote].self, from: Data(contentsOf: data.appendingPathComponent("library.json"))) else {
            message = "That folder isn't an Afterword backup. Choose the folder named “Afterword” and a date."
            return nil
        }
        let have = Set((notes + trash).flatMap { [$0.digest] + ($0.otherDigests ?? []) })
        var added = 0
        for var note in saved where !have.contains(note.digest) {
            let source = folder.appendingPathComponent("Audio").appendingPathComponent(note.filename)
            let target = audioURL(note)
            guard !note.hasAudio || FileManager.default.fileExists(atPath: source.path) || FileManager.default.fileExists(atPath: target.path) else { continue }
            if note.hasAudio, !FileManager.default.fileExists(atPath: target.path) { try? FileManager.default.copyItem(at: source, to: target) }
            if note.status == .processing { note.status = .queued }
            notes.append(note); added += 1
        }
        save()
        var addedCheckIns = 0
        if let stored = try? JSONDecoder().decode([CheckIn].self, from: Data(contentsOf: data.appendingPathComponent("checkins.json"))) {
            let ids = Set(checkIns.map(\.id))
            for checkIn in stored where !ids.contains(checkIn.id) { saveCheckIn(checkIn); addedCheckIns += 1 }
        }
        restoreMemories(from: data.appendingPathComponent("memories.json"))
        if let people = try? JSONDecoder().decode(PeopleEdits.self, from: Data(contentsOf: data.appendingPathComponent("people.json"))) {
            updatePeople { $0.restore(people) }
        }
        ChatStore.restore(from: data.appendingPathComponent("chats.json"), into: root)
        let skipped = saved.count - added - saved.filter { have.contains($0.digest) }.count
        message = "Restored \(added) \(added == 1 ? "note" : "notes") and \(addedCheckIns) \(addedCheckIns == 1 ? "check-in" : "check-ins")."
            + (skipped > 0 ? " \(skipped) had no audio in the backup." : "")
        return (added, addedCheckIns)
    }
}

/// The backup folder as something `fileExporter` can save.
struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.folder] }
    let wrapper: FileWrapper
    init(wrapper: FileWrapper) { self.wrapper = wrapper }
    init(configuration: ReadConfiguration) throws { wrapper = configuration.file }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { wrapper }
}
