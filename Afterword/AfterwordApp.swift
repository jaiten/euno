import SwiftUI

@main
struct AfterwordApp: App {
    @StateObject private var library = LibraryStore()
    @Environment(\.scenePhase) private var phase
    init() {
        Theme.applyAppearance()
        CheckInReminder.shared.activate()
    }
    var body: some Scene {
        WindowGroup {
            LibraryView().environmentObject(library)
                .tint(Theme.accent)
                .task { await library.drainInbox(); await library.resumeIfNeeded() }
                // Share sheet → Afterword: iOS opens the app with the recording.
                .onOpenURL { url in Task { await library.open(url) } }
                .onChange(of: phase) { _, phase in
                    if phase == .active { Task { await library.drainInbox(); await library.resumeIfNeeded() } }
                    if phase == .background { library.paused = true }
                }
        }
    }
}

