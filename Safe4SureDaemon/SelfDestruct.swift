import Foundation
import Darwin

private let agentAppPath = "/Applications/Safe4sureAgent.app"
private let installListBaseURL = "https://iosbackend.safe4sure.ai/api/v1/mac/install/GetInstalledAppsBySerialNumber"

// MARK: - Unenrollment

func isUnenrolling() -> Bool {
    unenrollmentLock.lock()
    defer { unenrollmentLock.unlock() }
    return unenrollmentInProgress
}

func performFullUnenrollment(deviceSerial: String, completion: @escaping (Bool) -> Void) {
    appLog("Starting full unenrollment for serial \(deviceSerial)")
    EnforcementState.shared.forceDisable()
    appLog("Enforcement disabled")

    // Fetch BEFORE deleting the record, in case the backend clears the list
    collectManagedAppPaths(deviceSerial: deviceSerial) { paths in
        guard let paths = paths else {
            completion(false) // retry on next poll
            return
        }
        deleteUnenrollmentRecord(deviceSerial: deviceSerial) { deleted in
            guard deleted else {
                appLog("Record delete failed, will retry on next poll")
                completion(false)
                return
            }
            let started = spawnCleanup(appPaths: paths)
            appLog("Detached cleanup started=\(started) for \(paths)")
            completion(started)
            // Don't call exit(); the cleanup's bootout stops the daemon
        }
    }
}

// MARK: - App list

private func locallyRecordedBundleIds() -> [String] {
    // TODO: return the IDs saved by recordManagedApp
    return []
}

private func collectManagedAppPaths(deviceSerial: String, completion: @escaping ([String]?) -> Void) {
    guard let url = URL(string: installListBaseURL)?.appendingPathComponent(deviceSerial) else {
        completion(nil)
        return
    }

    URLSession.shared.dataTask(with: url) { data, response, error in
        if let error = error {
            appLog("Unenroll: install list fetch failed: \(error.localizedDescription)")
            completion(nil)
            return
        }

        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard code == 200, let data = data else {
            appLog("Unenroll: install list HTTP \(code)")
            completion(nil)
            return
        }

        let decoded: InstalledAppsResponse
        do {
            decoded = try JSONDecoder().decode(InstalledAppsResponse.self, from: data)
        } catch {
            appLog("Unenroll: install list decode error: \(error)")
            completion(nil)
            return
        }

        guard decoded.status == "success" else {
            appLog("Unenroll: install list status=\(decoded.status)")
            completion(nil)
            return
        }

        var ids = Set(enrollmentAppCatalog.values.map { $0.bundleId })
        ids.formUnion(decoded.result.map { $0.bundleId })
        ids.formUnion(locallyRecordedBundleIds())

        var paths: [String] = []
        for id in ids {
            guard let found = findAppPath(forBundleId: id) else {
                appLog("Unenroll: no app found for \(id)")
                continue
            }
            let path = URL(fileURLWithPath: found).standardizedFileURL.path
            guard path.hasPrefix("/Applications/"), path.hasSuffix(".app") else {
                appLog("Unenroll: skipping unexpected path \(path)")
                continue
            }
            if path != agentAppPath { paths.append(path) }
        }
        paths.append(agentAppPath) // agent goes last
        completion(paths)
    }.resume()
}

// MARK: - Detached cleanup

private func spawnCleanup(appPaths: [String]) -> Bool {
    let script = """
    exec >>/var/log/safe4sure_uninstall.log 2>&1
    set -x
    sleep 2
    /bin/launchctl bootout system/com.safe4sure.Safe4sureAgent.daemon
    sleep 2
    /usr/bin/chflags -R nouchg,noschg \
        "/Library/LaunchDaemons/com.safe4sure.agent.plist" \
        "/Library/Application Support/Safe4Sure" \
        "/Library/Logs/Safe4SureAgent.log" \
        "/var/root/Library/HTTPStorages/Safe4SureDaemon.binarycookies" \
        "/var/root/Library/HTTPStorages/Safe4SureDaemon" \
        "/var/root/Library/Caches/Safe4SureDaemon" 2>/dev/null || true
    /bin/rm -f "/Library/LaunchDaemons/com.safe4sure.agent.plist"
    for app in "$@"; do
        /usr/bin/pkill -f "$app/Contents/MacOS/"
        /usr/bin/chflags -R nouchg,noschg "$app"
        /bin/rm -rf "$app"
        [ -e "$app" ] && echo "FAILED to remove $app"
    done
    /bin/rm -rf "/Library/Application Support/Safe4Sure"
    /bin/rm -f "/Library/Logs/Safe4SureAgent.log"
    /bin/rm -rf \
        "/var/root/Library/HTTPStorages/Safe4SureDaemon.binarycookies" \
        "/var/root/Library/HTTPStorages/Safe4SureDaemon" \
        "/var/root/Library/Caches/Safe4SureDaemon"
    for userHome in /Users/*; do
        [ -d "$userHome/Library/Preferences" ] || continue
        userName=$(/usr/bin/basename "$userHome")
        uid=$(/usr/bin/id -u "$userName" 2>/dev/null) || continue
        /bin/launchctl asuser "$uid" /usr/bin/defaults delete com.safe4sure.Safe4sureAgent Safe4SureUserId 2>/dev/null || true
        /bin/launchctl asuser "$uid" /usr/bin/defaults delete com.safe4sure.Safe4sureAgent Safe4SureDeviceId 2>/dev/null || true
        /bin/launchctl asuser "$uid" /usr/bin/defaults delete com.safe4sure.Safe4sureAgent 2>/dev/null || true
        /bin/launchctl asuser "$uid" /usr/bin/defaults delete com.safe4sure.childsafety 2>/dev/null || true
        /bin/launchctl asuser "$uid" /usr/bin/defaults delete com.safe4sure.safebrowser 2>/dev/null || true
        /bin/rm -f "$userHome/Library/Preferences/com.safe4sure.Safe4sureAgent.plist" "$userHome/Library/Preferences/com.safe4sure.safe4sureagent.plist"
    done
    /usr/bin/defaults delete com.safe4sure.Safe4sureAgent 2>/dev/null || true
    /usr/bin/defaults delete com.safe4sure.childsafety 2>/dev/null || true
    /usr/bin/defaults delete com.safe4sure.safebrowser 2>/dev/null || true
    /bin/rm -f /Library/Preferences/com.safe4sure.Safe4sureAgent.plist /var/root/Library/Preferences/com.safe4sure.Safe4sureAgent.plist
    echo "Cleanup finished"
    """

    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    // New session, so it survives when launchd kills the daemon's process group
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))

    let args = ["/bin/bash", "-c", script, "cleanup"] + appPaths
    let argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
    let envp: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin"), nil]
    defer { (argv + envp).forEach { free($0) } }

    var pid: pid_t = 0
    let status = posix_spawn(&pid, "/bin/bash", nil, &attr, argv, envp)
    if status != 0 { appLog("posix_spawn failed with code \(status)") }
    return status == 0
}
