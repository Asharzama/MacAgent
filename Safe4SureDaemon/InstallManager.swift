import Foundation
import AppKit
import os.log

// MARK: - Install Task Model

struct InstallTask: Codable {
    let taskId: String
    let appName: String
    let downloadURL: String
    let expectedBundleId: String?
    let fileType: String
}

// MARK: - Protect app from deletion

@discardableResult
func protectAppFromDeletion(appPath: String) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/chflags")
    process.arguments = ["-R", "uchg", appPath]
    do {
        try process.run()
    } catch {
        appLog("chflags failed to launch for \(appPath): \(error.localizedDescription)")
        return false
    }
    process.waitUntilExit()
    let ok = process.terminationStatus == 0
    if ok {
        appLog("Applied deletion protection to \(appPath)")
    } else {
        appLog("chflags exited with status \(process.terminationStatus) for \(appPath)")
    }
    return ok
}

// MARK: - Unprotect app from deletion

func unprotectAppForDeletion(appPath: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/chflags")
    process.arguments = ["-R", "nouchg", appPath]
    do {
        try process.run()
    } catch {
        appLog("chflags failed to launch for \(appPath): \(error.localizedDescription)")
        return
    }
    process.waitUntilExit()
    appLog("Removed deletion protection from \(appPath)")
}

// MARK: - Protection check

/// True if the top-level app bundle carries the user-immutable flag
/// (which `chflags -R uchg` sets on the bundle directory and everything inside).
func isAppProtected(appPath: String) -> Bool {
    var st = stat()
    guard stat(appPath, &st) == 0 else { return false }
    return (st.st_flags & UInt32(UF_IMMUTABLE)) != 0
}

// MARK: - Operations In Flight (keeps the watchdog out of the way)

private let operationsLock = NSLock()
private var operationsInFlight = Set<String>()   // bundle IDs mid install / update / uninstall

func beginOperation(bundleId: String) {
    operationsLock.lock()
    operationsInFlight.insert(bundleId)
    operationsLock.unlock()
}

func endOperation(bundleId: String) {
    operationsLock.lock()
    operationsInFlight.remove(bundleId)
    operationsLock.unlock()
}

private func isOperationInFlight(_ bundleId: String) -> Bool {
    operationsLock.lock()
    defer { operationsLock.unlock() }
    return operationsInFlight.contains(bundleId)
}

// MARK: - Install Entry Point

func downloadAndInstall(task: InstallTask, completion: @escaping (Bool, String) -> Void) {
    guard let url = URL(string: task.downloadURL) else {
        completion(false, "Invalid download URL")
        return
    }

    let normalizedType = task.fileType.lowercased()
    guard normalizedType == "pkg" || normalizedType == "dmg" else {
        completion(false, "Unsupported fileType from backend: \(task.fileType)")
        return
    }

    let destination = URL(fileURLWithPath: "/tmp/\(task.taskId).\(normalizedType)")

    appLog("Starting download for \(task.appName) from \(task.downloadURL)")

    let downloadTask = URLSession.shared.downloadTask(with: url) { tempURL, response, error in
        guard let tempURL = tempURL, error == nil else {
            appLog("Download failed for \(task.appName): \(error?.localizedDescription ?? "unknown error")")
            completion(false, "Download failed: \(error?.localizedDescription ?? "unknown")")
            return
        }

        if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode != 200 {
            completion(false, "Download failed with HTTP status \(httpResponse.statusCode)")
            return
        }

        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: tempURL, to: destination)
        } catch {
            completion(false, "Failed to save downloaded file: \(error.localizedDescription)")
            return
        }

        if normalizedType == "pkg" {
            installFromPKG(pkgPath: destination.path, appName: task.appName, completion: completion)
        } else {
            installFromDMG(dmgPath: destination.path, appName: task.appName, completion: completion)
        }
    }
    downloadTask.resume()
}

// MARK: - PKG Install

func installFromPKG(pkgPath: String, appName: String, completion: @escaping (Bool, String) -> Void) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/installer")
    process.arguments = ["-pkg", pkgPath, "-target", "/"]

    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe

    do {
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""
        process.waitUntilExit()

        try? FileManager.default.removeItem(atPath: pkgPath)

        if process.terminationStatus == 0 {
            appLog("Installed successfully: \(appName)")
            completion(true, "Installed successfully")
        } else {
            appLog("Install failed for \(appName): \(output)")
            completion(false, "Installer exited with error: \(output)")
        }
    } catch {
        completion(false, "Failed to launch installer: \(error.localizedDescription)")
    }
}

// MARK: - DMG Install

func installFromDMG(dmgPath: String, appName: String, completion: @escaping (Bool, String) -> Void) {
    let mountPoint = "/Volumes/\(appName.replacingOccurrences(of: " ", with: "_"))_install_\(UUID().uuidString.prefix(6))"

    let mountProcess = Process()
    mountProcess.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    mountProcess.arguments = ["attach", dmgPath, "-nobrowse", "-mountpoint", mountPoint]

    let pipe = Pipe()
    mountProcess.standardOutput = pipe
    mountProcess.standardError = pipe

    do {
        try mountProcess.run()
        mountProcess.waitUntilExit()

        guard mountProcess.terminationStatus == 0 else {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8) ?? "unknown mount error"
            try? FileManager.default.removeItem(atPath: dmgPath)
            completion(false, "Failed to mount DMG: \(output)")
            return
        }

        let contents = try FileManager.default.contentsOfDirectory(atPath: mountPoint)
        guard let appFile = contents.first(where: { $0.hasSuffix(".app") }) else {
            unmountDMG(mountPoint: mountPoint)
            try? FileManager.default.removeItem(atPath: dmgPath)
            completion(false, "No .app bundle found inside DMG")
            return
        }

        let sourcePath = "\(mountPoint)/\(appFile)"
        let destPath = "/Applications/\(appFile)"

        if FileManager.default.fileExists(atPath: destPath) {
            // An existing copy may be protected (uchg); clear it so it can be replaced.
            unprotectAppForDeletion(appPath: destPath)
            try FileManager.default.removeItem(atPath: destPath)
        }
        try FileManager.default.copyItem(atPath: sourcePath, toPath: destPath)

        unmountDMG(mountPoint: mountPoint)
        try? FileManager.default.removeItem(atPath: dmgPath)

        appLog("Installed successfully from DMG: \(appName)")
        completion(true, "Installed \(appFile)")
    } catch {
        unmountDMG(mountPoint: mountPoint)
        try? FileManager.default.removeItem(atPath: dmgPath)
        completion(false, error.localizedDescription)
    }
}

func unmountDMG(mountPoint: String) {
    let unmountProcess = Process()
    unmountProcess.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    unmountProcess.arguments = ["detach", mountPoint, "-quiet", "-force"]
    try? unmountProcess.run()
    unmountProcess.waitUntilExit()
}

// MARK: - Uninstall

/// Public entry point: marks the bundle as "operation in flight" so the
/// protection watchdog doesn't re-protect it between unprotect and delete.
func uninstallApp(bundleId: String, completion: @escaping (Bool, String) -> Void) {
    beginOperation(bundleId: bundleId)
    performUninstall(bundleId: bundleId) { ok, msg in
        endOperation(bundleId: bundleId)
        completion(ok, msg)
    }
}

private func performUninstall(bundleId: String, completion: @escaping (Bool, String) -> Void) {
    guard let appPath = findAppPath(forBundleId: bundleId) else {
        completion(false, "App not found for bundle ID: \(bundleId)")
        return
    }

    guard !appPath.hasPrefix("/System/") else {
        completion(false, "Cannot uninstall protected system app: \(appPath)")
        return
    }

    unprotectAppForDeletion(appPath: appPath)

    for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == bundleId {
        app.forceTerminate()
    }

    do {
        try FileManager.default.removeItem(atPath: appPath)
        appLog("Uninstalled: \(bundleId) at \(appPath)")
        completion(true, "Removed \(appPath)")
    } catch {
        appLog("Uninstall failed for \(bundleId): \(error.localizedDescription)")
        completion(false, error.localizedDescription)
    }
}

func findAppPath(forBundleId bundleId: String) -> String? {
    findAppPaths(forBundleId: bundleId).first
}

func findAppPaths(forBundleId bundleId: String) -> [String] {
    let fileManager = FileManager.default
    let applicationsDir = "/Applications"
    var searchDirs = [applicationsDir]
    var appPaths: [String] = []

    if let items = try? fileManager.contentsOfDirectory(atPath: applicationsDir) {
        for item in items where !item.hasSuffix(".app") {
            let path = "\(applicationsDir)/\(item)"
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                searchDirs.append(path)
            }
        }
    }

    for dir in searchDirs {
        guard let contents = try? fileManager.contentsOfDirectory(atPath: dir) else { continue }
        for item in contents where item.hasSuffix(".app") {
            let fullPath = "\(dir)/\(item)"
            if let bundle = Bundle(path: fullPath), bundle.bundleIdentifier == bundleId {
                appPaths.append(fullPath)
            }
        }
    }
    return appPaths
}

// MARK: - Installed Version Lookup (used by enrollment-file reconcile below)

func getInstalledVersion(forBundleId bundleId: String) -> String? {
    guard let appPath = findAppPath(forBundleId: bundleId),
          let bundle = Bundle(path: appPath) else {
        return nil
    }
    return bundle.infoDictionary?["CFBundleShortVersionString"] as? String
}

// Falls back to string inequality if either version isn't in that shape.
func isVersion(_ candidate: String, newerThan installed: String) -> Bool {
    let candidateParts = candidate.split(separator: ".").compactMap { Int($0) }
    let installedParts = installed.split(separator: ".").compactMap { Int($0) }

    guard !candidateParts.isEmpty, !installedParts.isEmpty else {
        return candidate != installed
    }

    let maxCount = max(candidateParts.count, installedParts.count)
    for i in 0..<maxCount {
        let c = i < candidateParts.count ? candidateParts[i] : 0
        let inst = i < installedParts.count ? installedParts[i] : 0
        if c != inst {
            return c > inst
        }
    }
    return false
}

// MARK: - Response Models for Install Catalog API

struct InstalledAppsResponse: Codable {
    let status: String
    let message: String
    let result: [InstallCatalogEntry]
}

struct InstallCatalogEntry: Codable {
    let id: Int
    let appName: String
    let displayName: String
    let bundleId: String
    let appStoreId: String?
    let FileType: String
    let Url: String
}

// MARK: - Fetch & Reconcile

func fetchAndReconcileInstalledApps(deviceSerial: String) {
    guard let scheduledAppsURL = ConfigurationManager.apiURL(
        path: "mac/install/GetTTInstalledAppsBySerialNumber/\(deviceSerial)"
    ), let installedAppsURL = ConfigurationManager.apiURL(
        path: "mac/install/GetInstalledAppsBySerialNumber/\(deviceSerial)"
    ) else {
        appLog("Install list sync failed: API URL is unavailable")
        return
    }

    fetchInstallCatalog(from: scheduledAppsURL, apiName: "Scheduled install list") { scheduledApps in
        fetchInstallCatalog(from: installedAppsURL, apiName: "Install list") { installedApps in
            guard let scheduledApps = scheduledApps, let installedApps = installedApps else {
                appLog("Install list sync incomplete; skipping reconciliation")
                return
            }

            var seenBundleIds = Set<String>()
            let entries = (scheduledApps + installedApps).filter {
                seenBundleIds.insert($0.bundleId).inserted
            }
            reconcileInstalledApps(entries)
        }
    }
}

private func fetchInstallCatalog(
    from url: URL,
    apiName: String,
    completion: @escaping ([InstallCatalogEntry]?) -> Void
) {
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.setValue("*/*", forHTTPHeaderField: "Accept")

    URLSession.shared.dataTask(with: request) { data, response, error in
        if let error = error {
            appLog("\(apiName) fetch failed: \(error.localizedDescription)")
            completion(nil)
            return
        }

        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            appLog("\(apiName) returned an invalid response or unsuccessful HTTP status")
            completion(nil)
            return
        }

        guard let data = data else {
            appLog("\(apiName) fetch returned no data")
            completion(nil)
            return
        }

        do {
            let decoded = try JSONDecoder().decode(InstalledAppsResponse.self, from: data)
            guard decoded.status == "success" else {
                appLog("\(apiName) returned non-success status: \(decoded.status)")
                completion(nil)
                return
            }
            completion(decoded.result)
        } catch {
            appLog("\(apiName) response malformed: \(error.localizedDescription)")
            completion(nil)
        }
    }.resume()
}

private func reconcileInstalledApps(_ entries: [InstallCatalogEntry]) {
    let desiredBundleIds = Set(entries.map { $0.bundleId })

    for entry in entries {
        let alreadyPresent = (findAppPath(forBundleId: entry.bundleId) != nil)
        guard !alreadyPresent else { continue }

        let task = InstallTask(
            taskId: "install-\(entry.id)",
            appName: entry.displayName,
            downloadURL: entry.Url,
            expectedBundleId: entry.bundleId,
            fileType: entry.FileType.lowercased()
        )

        beginOperation(bundleId: entry.bundleId)
        downloadAndInstall(task: task) { success, message in
            defer { endOperation(bundleId: entry.bundleId) }
            appLog("Install result for \(entry.displayName): \(success ? "success" : "failed") — \(message)")

            if success {
                recordManagedApp(bundleId: entry.bundleId)
                if let appPath = findAppPath(forBundleId: entry.bundleId) {
                    protectAppFromDeletion(appPath: appPath)
                } else {
                    appLog("Warning: install reported success but couldn't locate app path for \(entry.bundleId)")
                }
            }
        }
    }

    reconcileUninstalls(desiredBundleIds: desiredBundleIds)
}

// MARK: - Managed Apps Tracking

private let managedAppsCacheURL = URL(fileURLWithPath: "/Library/Application Support/Safe4Sure/managed_apps.json")
private let managedAppsLock = NSLock()   // read-modify-write is called from multiple URLSession callbacks

func recordManagedApp(bundleId: String) {
    managedAppsLock.lock()
    defer { managedAppsLock.unlock() }
    var managed = readManagedAppsUnlocked()
    managed.insert(bundleId)
    writeManagedAppsUnlocked(managed)
}

func removeManagedApp(bundleId: String) {
    managedAppsLock.lock()
    defer { managedAppsLock.unlock() }
    var managed = readManagedAppsUnlocked()
    managed.remove(bundleId)
    writeManagedAppsUnlocked(managed)
}

func loadManagedApps() -> Set<String> {
    managedAppsLock.lock()
    defer { managedAppsLock.unlock() }
    return readManagedAppsUnlocked()
}

func saveManagedApps(_ apps: Set<String>) {
    managedAppsLock.lock()
    defer { managedAppsLock.unlock() }
    writeManagedAppsUnlocked(apps)
}

private func readManagedAppsUnlocked() -> Set<String> {
    guard let data = try? Data(contentsOf: managedAppsCacheURL),
          let list = try? JSONDecoder().decode([String].self, from: data) else {
        return []
    }
    return Set(list)
}

private func writeManagedAppsUnlocked(_ apps: Set<String>) {
    do {
        try FileManager.default.createDirectory(
            at: managedAppsCacheURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(Array(apps))
        try data.write(to: managedAppsCacheURL, options: .atomic)
    } catch {
        appLog("Failed to save managed apps list: \(error.localizedDescription)")
    }
}

func reconcileUninstalls(desiredBundleIds: Set<String>) {
    // Enrollment apps are managed via the enrollment-file API, not the install catalog,
    // so they must never be treated as "no longer desired".
    let enrollmentIds = Set(enrollmentAppCatalog.values.map { $0.bundleId })
    let toRemove = loadManagedApps()
        .subtracting(desiredBundleIds)
        .subtracting(enrollmentIds)

    for bundleId in toRemove {
        uninstallApp(bundleId: bundleId) { success, message in
            appLog("Uninstall result for \(bundleId): \(success ? "success" : "failed") — \(message)")
            if success {
                removeManagedApp(bundleId: bundleId)
            }
        }
    }
}

// MARK: - Enrollment-File App Catalog

struct EnrollmentAppMeta {
    let bundleId: String
    let displayName: String
}

let enrollmentAppCatalog: [String: EnrollmentAppMeta] = [
    "SafeBrowser": EnrollmentAppMeta(bundleId: "com.safe4sure.safebrowser", displayName: "Safe4Sure Browser"),
    "Safe4sure":   EnrollmentAppMeta(bundleId: "com.safe4sure.Safe4sureAgent", displayName: "Safe4Sure Child Safety"),
    "Childsafety": EnrollmentAppMeta(bundleId: "com.safe4sure.childsafety", displayName: "Childsafety")
]

// MARK: - Response Models for Enrollment-File API

struct EnrollmentFileResponse: Codable {
    let status: String
    let message: String
    let result: EnrollmentFileResult
}

struct EnrollmentFileResult: Codable {
    let totalRecords: Int
    let totalPages: Int?
    let currentPage: Int
    let limit: Int
    let offset: Int
    let data: [EnrollmentFileEntry]
}

struct EnrollmentFileEntry: Codable {
    let Id: Int
    let AttachmentUrl: String
    let Version: String
    let TimeStamp: String
    let ApplicationType: String
}

// MARK: - Fetch & Reconcile (enrollment-file apps: install + protect)

func fetchAndReconcileEnrollmentApps() {
    fetchAllEnrollmentFileEntries { entries in
        guard !entries.isEmpty else {
            appLog("No enrollment file entries returned")
            return
        }

        for entry in entries {
            guard let meta = enrollmentAppCatalog[entry.ApplicationType] else {
                appLog("Unknown ApplicationType '\(entry.ApplicationType)' — no bundleId mapping, skipping")
                continue
            }
            reconcileEnrollmentApp(entry: entry, meta: meta)
        }
    }
}

private func fetchAllEnrollmentFileEntries(completion: @escaping ([EnrollmentFileEntry]) -> Void) {
    fetchEnrollmentFilePage(offset: 0, limit: 10, accumulated: [], completion: completion)
}

private func fetchEnrollmentFilePage(
    offset: Int,
    limit: Int,
    accumulated: [EnrollmentFileEntry],
    completion: @escaping ([EnrollmentFileEntry]) -> Void
) {
    guard let url = ConfigurationManager.apiURL(
        path: "mac/enrollment-file",
        queryItems: [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset))
        ]
    ) else {
        appLog("Enrollment file fetch failed: API URL is unavailable")
        completion(accumulated)
        return
    }

    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.setValue("*/*", forHTTPHeaderField: "Accept")

    URLSession.shared.dataTask(with: request) { data, response, error in
        if let error = error {
            appLog("Enrollment file fetch failed: \(error.localizedDescription)")
            completion(accumulated)
            return
        }
        guard let data = data,
              let decoded = try? JSONDecoder().decode(EnrollmentFileResponse.self, from: data),
              decoded.status == "success" else {
            appLog("Enrollment file response malformed")
            completion(accumulated)
            return
        }

        let newAccumulated = accumulated + decoded.result.data

        let fetchedSoFar = offset + decoded.result.data.count
        if fetchedSoFar < decoded.result.totalRecords && !decoded.result.data.isEmpty {
            fetchEnrollmentFilePage(offset: fetchedSoFar, limit: limit, accumulated: newAccumulated, completion: completion)
        } else {
            completion(newAccumulated)
        }
    }.resume()
}

private func reconcileEnrollmentApp(entry: EnrollmentFileEntry, meta: EnrollmentAppMeta) {
    let installedVersion = getInstalledVersion(forBundleId: meta.bundleId)

    if installedVersion == nil {
        appLog("\(meta.displayName) not installed — installing version \(entry.Version)")
        installEnrollmentApp(entry: entry, meta: meta)
    } else if let installedVersion = installedVersion, isVersion(entry.Version, newerThan: installedVersion) {
        appLog("\(meta.displayName) outdated (\(installedVersion) → \(entry.Version)) — unprotecting and reinstalling")
        // Mark in flight BEFORE unprotecting so the watchdog doesn't re-protect mid-update.
        // installEnrollmentApp's completion calls endOperation.
        beginOperation(bundleId: meta.bundleId)
        if let appPath = findAppPath(forBundleId: meta.bundleId) {
            unprotectAppForDeletion(appPath: appPath)
        }
        installEnrollmentApp(entry: entry, meta: meta)
    } else {
        // Already installed and current — make sure protection is still applied
        if let appPath = findAppPath(forBundleId: meta.bundleId), !isAppProtected(appPath: appPath) {
            protectAppFromDeletion(appPath: appPath)
        }
    }
}

private func installEnrollmentApp(entry: EnrollmentFileEntry, meta: EnrollmentAppMeta) {
    let task = InstallTask(
        taskId: "enrollment-\(entry.Id)",
        appName: meta.displayName,
        downloadURL: entry.AttachmentUrl,
        expectedBundleId: meta.bundleId,
        fileType: "pkg"
    )

    beginOperation(bundleId: meta.bundleId)
    downloadAndInstall(task: task) { success, message in
        defer { endOperation(bundleId: meta.bundleId) }
        appLog("Enrollment app install result for \(meta.displayName): \(success ? "success" : "failed") — \(message)")

        if success {
            recordManagedApp(bundleId: meta.bundleId)
            if let appPath = findAppPath(forBundleId: meta.bundleId) {
                protectAppFromDeletion(appPath: appPath)
            } else {
                appLog("Warning: install reported success but couldn't locate app path for \(meta.bundleId)")
            }
        }
    }
}

// MARK: - Protection Watchdog (re-protects managed + enrollment apps every 10s)

private let protectionQueue = DispatchQueue(label: "ai.safe4sure.protection-watchdog")
private var cachedAppPaths: [String: String] = [:]   // only touched on protectionQueue
private var protectionTimer: Timer?                   // only touched on the main thread
private var protectionDispatchTimer: DispatchSourceTimer? 

/// Cheap path lookup: reuse the cached path while it still holds the right bundle,
/// otherwise rescan /Applications.
private func resolveAppPath(_ bundleId: String) -> String? {
    if let cached = cachedAppPaths[bundleId],
       Bundle(path: cached)?.bundleIdentifier == bundleId {
        return cached
    }
    cachedAppPaths[bundleId] = nil
    if let found = findAppPath(forBundleId: bundleId) {
        cachedAppPaths[bundleId] = found
        return found
    }
    return nil
}

private func enforceProtection() {
    let enrollmentIds = enrollmentAppCatalog.values.map { $0.bundleId }
    let watched = loadManagedApps().union(enrollmentIds)

    for bundleId in watched {
        if isOperationInFlight(bundleId) { continue }                    // don't fight an install/update/uninstall
        guard let appPath = resolveAppPath(bundleId) else { continue }   // not installed (yet)
        if !isAppProtected(appPath: appPath) {
            appLog("Watchdog: \(bundleId) unprotected, re-protecting \(appPath)")
            protectAppFromDeletion(appPath: appPath)
        }
    }
}

func startProtectionWatchdog() {
    protectionQueue.async {
        protectionDispatchTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: protectionQueue)
        timer.schedule(deadline: .now(), repeating: 10.0)
        timer.setEventHandler { enforceProtection() }
        timer.resume()
        protectionDispatchTimer = timer
        appLog("Watchdog started")
    }
}
