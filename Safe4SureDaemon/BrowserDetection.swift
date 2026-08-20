import Foundation
import CoreServices
import AppKit
import os.log

func isBrowserApp(bundlePath: String) -> Bool {
    guard let bundle = Bundle(path: bundlePath),
          let infoDict = bundle.infoDictionary else { return false }

    if let category = infoDict["LSApplicationCategoryType"] as? String,
       category == "public.app-category.web-browser" {
        return true
    }
    return false
}

func canHandleWebURLs(bundleId: String) -> Bool {
    guard let httpURL = URL(string: "http://example.com"),
          let httpsURL = URL(string: "https://example.com") else { return false }

    let httpHandlers = NSWorkspace.shared.urlsForApplications(toOpen: httpURL)
    let httpsHandlers = NSWorkspace.shared.urlsForApplications(toOpen: httpsURL)

    let allHandlerBundleIDs: Set<String> = Set(
        (httpHandlers + httpsHandlers).compactMap { appURL in
            Bundle(url: appURL)?.bundleIdentifier
        }
    )

    return allHandlerBundleIDs.contains(bundleId)
}

func scanForBrowserApps() -> Set<String> {
    var detected: Set<String> = []
    let fileManager = FileManager.default
    let searchDirs = ["/Applications", "/System/Applications"]

    for dir in searchDirs {
        guard let contents = try? fileManager.contentsOfDirectory(atPath: dir) else { continue }
        for item in contents where item.hasSuffix(".app") {
            let fullPath = "\(dir)/\(item)"
            guard let bundle = Bundle(path: fullPath),
                  let bundleId = bundle.bundleIdentifier else { continue }

            if isBrowserApp(bundlePath: fullPath) || canHandleWebURLs(bundleId: bundleId) {
                detected.insert(bundleId)
            }
        }
    }
    appLog("Browser scan found apps: \(detected.count)")
    return detected
}

func refreshBrowserBlocklist() {
    let detectedBrowsers = scanForBrowserApps()
    BlocklistManager.shared.updateAutoDetectedBrowsers(detectedBrowsers)
}
