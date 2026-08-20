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

func protectAppFromDeletion(appPath: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/chflags")
    process.arguments = ["-R", "uchg", appPath]
    try? process.run()
    process.waitUntilExit()
    appLog("Applied deletion protection to \(appPath)")
}

// MARK: - Unprotect app from deletion

func unprotectAppForDeletion(appPath: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/chflags")
    process.arguments = ["-R", "nouchg", appPath]
    try? process.run()
    process.waitUntilExit()
    appLog("Removed deletion protection from \(appPath)")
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
        process.waitUntilExit()

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""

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

func uninstallApp(bundleId: String, completion: @escaping (Bool, String) -> Void) {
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
    let fileManager = FileManager.default
    let searchDirs = ["/Applications", "/Applications/Utilities"]

    for dir in searchDirs {
        guard let contents = try? fileManager.contentsOfDirectory(atPath: dir) else { continue }
        for item in contents where item.hasSuffix(".app") {
            let fullPath = "\(dir)/\(item)"
            if let bundle = Bundle(path: fullPath), bundle.bundleIdentifier == bundleId {
                return fullPath
            }
        }
    }
    return nil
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
    let urlString = "https://iosbackend.safe4sure.ai/api/v1/mac/install/GetInstalledAppsBySerialNumber/\(deviceSerial)"
    guard let url = URL(string: urlString) else {
        appLog("Invalid install list URL")
        return
    }

    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.setValue("*/*", forHTTPHeaderField: "Accept")

    URLSession.shared.dataTask(with: request) { data, response, error in
        if let error = error {
            appLog("Install list fetch failed: \(error.localizedDescription)")
            return
        }
        guard let data = data,
              let decoded = try? JSONDecoder().decode(InstalledAppsResponse.self, from: data),
              decoded.status == "success" else {
            appLog("Install list response malformed or unsuccessful")
            return
        }

        let desiredBundleIds = Set(decoded.result.map { $0.bundleId })

        for entry in decoded.result {
            let alreadyPresent = (findAppPath(forBundleId: entry.bundleId) != nil)
            guard !alreadyPresent else { continue }

            let task = InstallTask(
                taskId: "install-\(entry.id)",
                appName: entry.displayName,
                downloadURL: entry.Url,
                expectedBundleId: entry.bundleId,
                fileType: entry.FileType.lowercased()
            )

            downloadAndInstall(task: task) { success, message in
                appLog("Install result for \(entry.displayName): \(success ? "success" : "failed") — \(message)")
                
                if success {
                        recordManagedApp(bundleId: entry.bundleId)
                        if let appPath = findAppPath(forBundleId: entry.bundleId) {
                            protectAppFromDeletion(appPath: appPath)
                        }
                    }
            }
        }

        reconcileUninstalls(desiredBundleIds: desiredBundleIds)

    }.resume()
}

// MARK: - Managed Apps Tracking

private let managedAppsCacheURL = URL(fileURLWithPath: "/Library/Application Support/Safe4Sure/managed_apps.json")

func recordManagedApp(bundleId: String) {
    var managed = loadManagedApps()
    managed.insert(bundleId)
    saveManagedApps(managed)
}

func removeManagedApp(bundleId: String) {
    var managed = loadManagedApps()
    managed.remove(bundleId)
    saveManagedApps(managed)
}

func loadManagedApps() -> Set<String> {
    guard let data = try? Data(contentsOf: managedAppsCacheURL),
          let list = try? JSONDecoder().decode([String].self, from: data) else {
        return []
    }
    return Set(list)
}

func saveManagedApps(_ apps: Set<String>) {
    do {
        try FileManager.default.createDirectory(
            at: managedAppsCacheURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(Array(apps))
        try data.write(to: managedAppsCacheURL)
    } catch {
        appLog("Failed to save managed apps list: \(error.localizedDescription)")
    }
}

func reconcileUninstalls(desiredBundleIds: Set<String>) {
    let managedApps = loadManagedApps()
    let toRemove = managedApps.subtracting(desiredBundleIds)

    for bundleId in toRemove {
        uninstallApp(bundleId: bundleId) { success, message in
            appLog("Uninstall result for \(bundleId): \(success ? "success" : "failed") — \(message)")
            if success {
                removeManagedApp(bundleId: bundleId)
            }
        }
    }
}
