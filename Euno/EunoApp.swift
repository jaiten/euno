import SwiftUI

@main
struct EunoApp: App {
    @StateObject private var library = LibraryStore()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            LibraryView().environmentObject(library)
                .tint(Color(red: 0.27, green: 0.42, blue: 0.34))
                .task { await library.drainInbox() }
                .onChange(of: phase) { _, phase in
                    if phase == .active { Task { await library.drainInbox() } }
                    if phase == .background { library.paused = true }
                }
        }
    }
}

