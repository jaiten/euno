import BackgroundTasks
import UIKit

/// Lets Afterword AI keep working with the app closed. Two ways in:
/// - Right after you leave the app, iOS allows a short stretch to finish what's under way.
/// - Later, iOS wakes the app on its own schedule (usually while the phone is idle, often overnight
///   on the charger) and gives it a few minutes to work through the backlog.
/// Only the AI's part happens in the background; turning speech into text waits until the app is open.
@MainActor
enum Background {
    static let processingID = "com.jaiten.afterword.analyse"
    static let refreshID = "com.jaiten.afterword.refresh"

    /// Called once at launch, before the app finishes starting, as iOS requires.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: processingID, using: nil) { task in
            Task { @MainActor in await run(task) }
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshID, using: nil) { task in
            Task { @MainActor in await run(task) }
        }
    }

    /// Asks iOS for background time, if there's anything left to do.
    static func schedule(_ library: LibraryStore) {
        guard ChatStore.app.hasWaiting || (library.hasAIWork && !library.pausedByYou) else { return }
        let processing = BGProcessingTaskRequest(identifier: processingID)
        processing.requiresNetworkConnectivity = true
        processing.requiresExternalPower = false
        try? BGTaskScheduler.shared.submit(processing)
        let refresh = BGAppRefreshTaskRequest(identifier: refreshID)
        refresh.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(refresh)
    }

    private static func run(_ task: BGTask) async {
        let library = LibraryStore.app
        let work = Task { await ChatStore.app.answerWaiting(); await library.backgroundWork() }
        task.expirationHandler = {
            Task { @MainActor in library.paused = true; work.cancel() }
        }
        await work.value
        task.setTaskCompleted(success: !library.hasAIWork && !ChatStore.app.hasWaiting)
        schedule(library)
    }

    private static var leaving: UIBackgroundTaskIdentifier = .invalid

    /// When you leave the app: keep going for as long as iOS allows (usually around half a minute),
    /// then stop cleanly and ask for more time later.
    static func appWentToBackground(_ library: LibraryStore) {
        ChatStore.app.appLeft()
        schedule(library)
        guard leaving == .invalid, library.hasAIWork || library.processing else { return }
        leaving = UIApplication.shared.beginBackgroundTask(withName: "Afterword AI") {
            library.paused = true
            end()
        }
        Task {
            if !library.processing { await library.backgroundWork() }
            while library.processing { try? await Task.sleep(for: .seconds(1)) }
            end()
        }
    }

    /// Back in the app: the foreground takes over.
    static func appBecameActive(_ library: LibraryStore) {
        ChatStore.app.resume()
        library.inBackground = false   // notes that need transcribing can go again
        end()
    }

    private static func end() {
        guard leaving != .invalid else { return }
        UIApplication.shared.endBackgroundTask(leaving)
        leaving = .invalid
    }
}
