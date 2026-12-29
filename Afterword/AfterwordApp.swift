import SwiftUI

@main
struct AfterwordApp: App {
    @StateObject private var library = LibraryStore.app
    @Environment(\.scenePhase) private var phase
    init() {
        Theme.applyAppearance()
        CheckInReminder.shared.activate()
        Background.register()
        RecordingPresence.clearLeftovers()
    }
    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(library)
                .tint(Theme.ink)
                .task { await StorageUse.cleanUp(library); await library.drainInbox(); await library.resumeIfNeeded() }
                // Share sheet → Afterword: iOS opens the app with the recording.
                .onOpenURL { url in Task { await library.open(url) } }
                .onChange(of: phase) { _, phase in
                    if phase == .active {
                        Background.appBecameActive(library)
                        Task { await HealthSync.shared.read() }
                        Task { await library.reopenIfNeeded(); await library.drainInbox(); await library.resumeIfNeeded() }
                    }
                    // Leaving the app no longer stops Afterword AI: it carries on while iOS allows.
                    if phase == .background { Background.appWentToBackground(library) }
                }
        }
    }
}

