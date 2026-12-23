import BackgroundTasks
import Foundation

// Registration must happen before the app finishes launching. Submission is
// deferred until the app enters the background so iOS picks an opportunistic
// window to keep today's puzzles available offline.
enum BackgroundSync {
    static let taskID = "com.freepotato.dailykillersudoku.incremental-sync"
    private static let enabledKey = "backgroundSyncEnabled"

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static func register(lib: Library) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            guard let processing = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let state = BackgroundSyncState()
            processing.expirationHandler = {
                guard state.finish() else { return }
                Task { @MainActor in lib.cancelBackgroundSync() }
                processing.setTaskCompleted(success: false)
            }
            Task { @MainActor in
                await lib.runIncrementalSync()
                if state.finish() { processing.setTaskCompleted(success: true) }
            }
        }
    }

    static func schedule() {
        guard isEnabled else { return }
        let request = BGProcessingTaskRequest(identifier: taskID)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        // Throws while attached to the Xcode debugger; harmless on device.
        try? BGTaskScheduler.shared.submit(request)
    }
}

// Guards against completing the same BGProcessingTask twice from the
// expiration handler and the sync task.
private final class BackgroundSyncState: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func finish() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return false }
        done = true
        return true
    }
}
