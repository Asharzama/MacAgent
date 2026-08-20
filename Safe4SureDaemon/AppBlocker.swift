import AppKit
import os.log

let blockedBundleIDs: Set<String> = [
    "com.apple.AppStore"
]

func startAppBlockingMonitor() {
    // Catch apps launching from now on
    NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didLaunchApplicationNotification,
        object: nil,
        queue: .main
    ) { notification in
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let bundleID = app.bundleIdentifier else { return }
        killIfBlocked(app: app, bundleID: bundleID)
    }

    // Catch apps that were ALREADY running when the daemon started
    for app in NSWorkspace.shared.runningApplications {
        if let bundleID = app.bundleIdentifier {
            killIfBlocked(app: app, bundleID: bundleID)
        }
    }

    // Safety-net poll every 2 seconds — covers any notification we might miss,
    // and catches apps relaunched extremely fast
    Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
        for app in NSWorkspace.shared.runningApplications {
            if let bundleID = app.bundleIdentifier {
                killIfBlocked(app: app, bundleID: bundleID)
            }
        }
    }
}

func killIfBlocked(app: NSRunningApplication, bundleID: String) {
    guard EnforcementState.shared.isEnabled else { return }
    guard BlocklistManager.shared.isBlocked(bundleID) else { return }
    appLog("Blocking app: \(bundleID)")
    let terminated = app.forceTerminate()
    if !terminated {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            _ = app.forceTerminate()
        }
    }
}
