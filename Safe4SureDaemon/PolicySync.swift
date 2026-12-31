import Foundation
import os.log
// models for blocked list
struct BlockedAppsResponse: Codable {
    let status: String
    let message: String
    let result: [BlockedAppEntry]
}

struct BlockedAppEntry: Codable {
    let id: Int
    let appName: String
    let displayName: String
    let bundleId: String
    let appStoreId: String
}
// method to fetch block list for device
func fetchBlocklist(deviceSerial: String) {
    guard let scheduledAppsURL = ConfigurationManager.apiURL(
        path: "mac/blockUnblock/GetTTBlockedAppsBySerialNumber/\(deviceSerial)"
    ), let blockedAppsURL = ConfigurationManager.apiURL(
        path: "mac/blockUnblock/GetBlockedAppsBySerialNumber/\(deviceSerial)"
    ) else {
        appLog("Blocklist sync failed: API URL is unavailable")
        return
    }

    fetchBlockedApps(from: scheduledAppsURL, apiName: "Scheduled blocklist") { scheduledApps in
        fetchBlockedApps(from: blockedAppsURL, apiName: "Blocklist") { blockedApps in
            guard let scheduledApps = scheduledApps, let blockedApps = blockedApps else {
                appLog("Blocklist sync incomplete (keeping cached list)")
                return
            }

            let blockedBundleIDs = Set(
                (scheduledApps + blockedApps).map { $0.bundleId }
            )

            BlocklistManager.shared.update(with: blockedBundleIDs)
            appLog("Blocklist synced: \(blockedBundleIDs.count) apps blocked")
        }
    }
}

private func fetchBlockedApps(
    from url: URL,
    apiName: String,
    completion: @escaping ([BlockedAppEntry]?) -> Void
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

        guard let httpResponse = response as? HTTPURLResponse else {
            appLog("\(apiName): invalid response")
            completion(nil)
            return
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            appLog("\(apiName) API returned HTTP status: \(httpResponse.statusCode)")
            completion(nil)
            return
        }

        guard let data = data else {
            appLog("\(apiName) fetch returned no data")
            completion(nil)
            return
        }

        do {
            let decoded = try JSONDecoder().decode(BlockedAppsResponse.self, from: data)
            guard decoded.status.lowercased() == "success" else {
                appLog("\(apiName) API returned non-success status: \(decoded.status)")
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

// method for syncing policies for block list
func startPolicySync(deviceSerial: String) {
    fetchBlocklist(deviceSerial: deviceSerial)

        Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { _ in
            fetchBlocklist(deviceSerial: deviceSerial)
        }
}

struct DeviceTasksResponse: Codable {
    let installTasks: [InstallTask]
    let uninstallBundleIds: [String]
    let unenrollRequested: Bool
}

// Method to add the device details
struct DevicePatchPayload: Codable {
    let serial_number: String
    let udid: String
    let enrollment_status: Bool
    let last_seen: String
    let MetaData: String
}

func reportDeviceInfo(_ info: MacDeviceInfo) {
    let metadataDict: [String: Any] = [
        "os": info.osVersion,
        "model": info.modelIdentifier,
        "deviceName": info.deviceName,
        "cpuBrand": info.cpuBrand,
        "totalRAMGB": info.totalRAMGB,
        "macAddress": info.macAddress ?? "unknown"
    ]

    guard let metadataData = try? JSONSerialization.data(withJSONObject: metadataDict),
          let metadataString = String(data: metadataData, encoding: .utf8) else {
        appLog("Failed to serialize device metadata")
        return
    }

    let dateFormatter = ISO8601DateFormatter()
    dateFormatter.timeZone = .current

    let payload = DevicePatchPayload(
        serial_number: info.serialNumber,
        udid: info.hardwareUUID,
        enrollment_status: true,
        last_seen: dateFormatter.string(from: Date()),
        MetaData: metadataString
    )

    guard let body = try? JSONEncoder().encode(payload) else {
        appLog("Failed to encode device patch payload")
        return
    }

    guard let url = ConfigurationManager.apiURL(path: "ios/devices") else {
        appLog("Device report failed: API URL is unavailable")
        return
    }
    var request = URLRequest(url: url)
    request.httpMethod = "PATCH"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("*/*", forHTTPHeaderField: "Accept")
    request.httpBody = body

    URLSession.shared.dataTask(with: request) { data, response, error in
        if let error = error {
            appLog("Device report failed: \(error.localizedDescription)")
            return
        }
        if let httpResponse = response as? HTTPURLResponse {
            appLog("Device report sent, status: \(httpResponse.statusCode)")
            if httpResponse.statusCode >= 400, let data = data, let responseBody = String(data: data, encoding: .utf8) {
                appLog("Device report error response: \(responseBody)")
            }
        }
    }.resume()
}



