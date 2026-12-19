import AppKit
import os.log

struct AppUsageData {
    let bundleId: String
    let appName: String
    let seconds: TimeInterval
}

final class AppUsageTracker {
    static let shared = AppUsageTracker()

    private var currentBundleID: String?
    private var currentAppName: String?
    private var sessionStartTime: Date?

    // Keyed by bundleId, storing both name and accumulated time
    private var accumulatedUsage: [String: (name: String, seconds: TimeInterval)] = [:]

    private let queue = DispatchQueue(label: "com.safe4sure.usagetracker")
    private var isRunning = false
    private static let ignoredBundleIDs: Set<String> = [
        "com.apple.loginwindow"
    ]

    private init() {}

    func start() {
        guard !isRunning else { return }
        isRunning = true

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(activeAppChanged(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )

        if let frontmost = NSWorkspace.shared.frontmostApplication,
           let bundleID = frontmost.bundleIdentifier {
            let name = frontmost.localizedName ?? bundleID
            beginSession(bundleID: bundleID, appName: name)
        }

        os_log("App usage tracker started")
    }

    func stop() {
        guard isRunning else { return }
        NSWorkspace.shared.notificationCenter.removeObserver(
            self,
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        endCurrentSession()
        isRunning = false
        os_log("App usage tracker stopped")
    }

    @objc private func activeAppChanged(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let bundleID = app.bundleIdentifier else { return }

        let name = app.localizedName ?? bundleID

        endCurrentSession()
        beginSession(bundleID: bundleID, appName: name)
    }

    private func beginSession(bundleID: String, appName: String) {
        guard !Self.ignoredBundleIDs.contains(bundleID) else { return }
        queue.sync {
            currentBundleID = bundleID
            currentAppName = appName
            sessionStartTime = Date()
        }
    }

    private func endCurrentSession() {
        queue.sync {
            guard let bundleID = currentBundleID,
                  let name = currentAppName,
                  let startTime = sessionStartTime else { return }
            let elapsed = Date().timeIntervalSince(startTime)
            let existing = accumulatedUsage[bundleID]?.seconds ?? 0
            accumulatedUsage[bundleID] = (name: name, seconds: existing + elapsed)
            currentBundleID = nil
            currentAppName = nil
            sessionStartTime = nil
        }
    }

    func currentSnapshot() -> [AppUsageData] {
        queue.sync {
            var snapshot = accumulatedUsage
            if let bundleID = currentBundleID, let name = currentAppName, let startTime = sessionStartTime {
                let existing = snapshot[bundleID]?.seconds ?? 0
                snapshot[bundleID] = (name: name, seconds: existing + Date().timeIntervalSince(startTime))
            }
            return snapshot.map { AppUsageData(bundleId: $0.key, appName: $0.value.name, seconds: $0.value.seconds) }
        }
    }

    func flushUsage() -> [AppUsageData] {
        queue.sync {
            var snapshot = accumulatedUsage
            if let bundleID = currentBundleID, let name = currentAppName, let startTime = sessionStartTime {
                let existing = snapshot[bundleID]?.seconds ?? 0
                snapshot[bundleID] = (name: name, seconds: existing + Date().timeIntervalSince(startTime))
            }
            accumulatedUsage.removeAll()
            if currentBundleID != nil {
                sessionStartTime = Date()
            }
            return snapshot.map { AppUsageData(bundleId: $0.key, appName: $0.value.name, seconds: $0.value.seconds) }
        }
    }
}
