import Foundation
import os.log

func performFullUnenrollment(deviceSerial: String, completion: @escaping (Bool) -> Void) {
    appLog("Starting full unenrollment and self-removal for serial \(deviceSerial)")

    EnforcementState.shared.forceDisable()

    unregisterDaemonViaLaunchctl { unregistered in
        guard unregistered else {
            appLog("Failed to unregister daemon — aborting self-removal for safety")
            completion(false)
            return
        }

        removeSupportFiles()

        // Delete the backend record BEFORE the app bundle removal/exit step,
        // since the process may not survive long enough to call this afterward
        deleteUnenrollmentRecord(deviceSerial: deviceSerial) { deleted in
            if !deleted {
                appLog("Warning: unenrollment record delete failed — backend may retry unenroll on next poll, which is fine since the daemon is already gone by then")
            }
            scheduleAppBundleRemovalAndExit()
            completion(true)
        }
    }
}

private func unregisterDaemonViaLaunchctl(completion: @escaping (Bool) -> Void) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = ["bootout", "system/com.safe4sure.Safe4sureAgent.daemon"]

    do {
        try process.run()
        process.waitUntilExit()
        completion(process.terminationStatus == 0)
    } catch {
        appLog("launchctl bootout failed: \(error.localizedDescription)")
        completion(false)
    }
}

private func removeSupportFiles() {
    let supportDir = "/Library/Application Support/Safe4Sure"
    try? FileManager.default.removeItem(atPath: supportDir)
    appLog("Removed support files")
}

private func scheduleAppBundleRemovalAndExit() {
    let script = """
    #!/bin/bash
    sleep 2
    rm -rf "/Applications/Safe4sureAgent.app"
    rm -f "$0"
    """

    let scriptPath = "/tmp/safe4sure_cleanup.sh"
    try? script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = [scriptPath]
    try? process.run()

    appLog("Cleanup scheduled, daemon exiting now")
    exit(0)
}
