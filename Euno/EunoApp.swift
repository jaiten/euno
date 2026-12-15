import SwiftUI

@main
struct EunoApp: App {
    @StateObject private var library = LibraryStore()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            LibraryView().environmentObject(library)
                .tint(Theme.sage)
                .fontDesign(.rounded)
                .task { await library.drainInbox() }
                // Share sheet → Euno: iOS opens the app with the recording.
                .onOpenURL { url in Task { await library.open(url) } }
                .onChange(of: phase) { _, phase in
                    if phase == .active { Task { await library.drainInbox() } }
                    if phase == .background { library.paused = true }
                }
        }
    }
}

