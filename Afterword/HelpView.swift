import SwiftUI

/// Where your words go, in three lines, then short answers a tap away.
struct HelpView: View {
    @EnvironmentObject private var library: LibraryStore
    static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    var body: some View {
        CardList {
            Section {
                line("lock", library.hearVoice ? "Recordings are kept here" : "Recordings stay here",
                     library.hearVoice ? "Written out on this iPhone. Hear my voice is on, so each one is also sent once to be listened to"
                                       : "Written out on this iPhone")
                line("sparkle", "Reflections",
                     Companion.appleAvailable ? "On this iPhone, or by Google\u{2019}s Gemini through Afterword\u{2019}s server when it needs help"
                                              : "Your words go to Google\u{2019}s Gemini through Afterword\u{2019}s server")
                line("bubble.left", "Chat",
                     "Goes to Gemini too, with your memories and related notes")
                if HealthSync.shared.reads { line("heart", "Apple Health", "Daily totals, like hours slept, go to Gemini along with your notes") }
                line("person.crop.circle.badge.xmark", "No account", "Nothing to sign in to, no ads, no tracking")
            }
            Section {
                answer("Bring in Voice Memos", "In Voice Memos, select the recordings, tap Share and choose Afterword. Names, dates and transcripts come along.")
                answer("Record from the lock screen", "Turn on the voice reminder in Settings, Reminders. Tapping it opens Afterword already recording. While you record, the lock screen shows Pause and Finish.")
                answer("Move to a new iPhone", "iCloud Backup includes Afterword. Or use Back up now in Settings, save the folder to iCloud Drive, and Restore it on the new iPhone.")
                answer("Get more space", "Recordings are made smaller once they're written out. In Settings, Storage you can keep only the words of the longest ones.")
            } header: { SectionLabel("Good to know") }
            Section {
                answer("A note says it couldn\u{2019}t be heard", "Open it and tap Try again. If speech recognition is off, the note says so and takes you to Settings. You can also type what you said.")
                answer("Reflections are slow", "Afterword AI has a daily limit. Notes wait their turn and carry on by themselves, also while the app is closed. Settings, AI use shows where it stands.")
                answer("It got a person or a fact wrong", "On a person's page, tap what's wrong and type over it. In Memory, tap a line to change it or swipe left to forget it.")
            } header: { SectionLabel("Trouble") }
            Section {
                Link(destination: URL(string: "tel:988")!) { Label("Struggling? Call or text 988", systemImage: "heart") }
                Text(Companion.disclaimer).font(.footnote).foregroundStyle(.secondary)
                LabeledContent("Version", value: Self.version).labeledContentStyle(QuietValue())
            }
        }
        .edgeFades()
        .navigationTitle("Help and privacy")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func line(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: symbol).foregroundStyle(symbol == "sparkle" ? Theme.ember : Theme.ink2).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func answer(_ title: String, _ text: String) -> some View {
        DisclosureGroup { Text(text).font(.subheadline).foregroundStyle(.secondary) } label: { Text(title).foregroundStyle(Theme.ink) }
            .tint(Theme.ink3)
    }
}
