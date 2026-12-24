import Foundation
import os.log

final class BlocklistManager {
    static let shared = BlocklistManager()
    private let defaultBlockedBundleIDs: Set<String> = [
        "com.apple.AppStore",
        "com.apple.Safari",
        "com.google.Chrome",
        "org.mozilla.firefox",
        "com.microsoft.edgemac",
        "com.brave.Browser",
        "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi"
    ]
    
    private let allowlistedBundleIDs: Set<String> = [
        "com.safe4sure.SafeBrowser",
        "com.safe4sure.safebrowser"
    ]
    
    private var dynamicBlockedBundleIDs: Set<String> = []
    private var autoDetectedBrowserIDs: Set<String> = []
    private let queue = DispatchQueue(label: "com.safe4sure.blocklist", attributes: .concurrent)
    private let cacheURL = URL(fileURLWithPath: "/Library/Application Support/Safe4Sure/blocklist.json")

    private init() {
        loadFromDisk()
    }

    func isBlocked(_ bundleID: String) -> Bool {
            queue.sync {
                if allowlistedBundleIDs.contains(bundleID) {
                    return false
                }
                return defaultBlockedBundleIDs.contains(bundleID)
                    || dynamicBlockedBundleIDs.contains(bundleID)
                    || autoDetectedBrowserIDs.contains(bundleID)
            }
        }
    
    func update(with newList: Set<String>) {
            queue.async(flags: .barrier) {
                self.dynamicBlockedBundleIDs = newList
                self.saveToDisk(newList)
                appLog("Blocking app: \(newList.joined(separator: ", "))")
                
            }
        }
    
    func updateAutoDetectedBrowsers(_ ids: Set<String>) {
            queue.async(flags: .barrier) {
                self.autoDetectedBrowserIDs = ids.subtracting(self.allowlistedBundleIDs)
                appLog("Blocking app: \(self.autoDetectedBrowserIDs.joined(separator: ", "))")
                
            }
        }

    private func saveToDisk(_ list: Set<String>) {
            do {
                try FileManager.default.createDirectory(
                    at: cacheURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let data = try JSONEncoder().encode(Array(list))
                try data.write(to: cacheURL)
            } catch {
                appLog("Failed to save blocklist cache: \(error.localizedDescription)")
            }
        }

    private func loadFromDisk() {
            guard let data = try? Data(contentsOf: cacheURL),
                  let list = try? JSONDecoder().decode([String].self, from: data) else {
                dynamicBlockedBundleIDs = []  // no cache yet — fine, default set still applies via isBlocked()
                return
            }
            dynamicBlockedBundleIDs = Set(list)
        }
}
