import SwiftUI

struct RootView: View {
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        TabView {
            LibraryView().tabItem { Label("Notes", systemImage: "waveform") }
            TimelineView().tabItem { Label("Timeline", systemImage: "calendar") }
            MoodView().tabItem { Label("Mood", systemImage: "sun.max") }
            AssistantView().tabItem { Label("Ask", systemImage: "bubble.left.and.text.bubble.right") }
            MoreView().tabItem { Label("More", systemImage: "ellipsis.circle") }
        }
        .sheet(isPresented: Binding(get: { library.checkInPrompt != nil }, set: { if !$0 { library.checkInPrompt = nil } })) {
            CheckInSheet(entryID: library.checkInPrompt)
        }
    }
}
