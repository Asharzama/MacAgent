import Foundation
import os.log

struct AppUsageReportPayload: Codable {
    let id: Int
    let appName: String
    let packageName: String
    let totalTime: String
    let timeStamp: String
    let lastTime: String
    let appCategory: String
    let userId: String
    let deviceId: Int
    let os: String
}

func formatAsHHMMSS(_ seconds: TimeInterval) -> String {
    let totalSeconds = Int(seconds)
    let hours = totalSeconds / 3600
    let minutes = (totalSeconds % 3600) / 60
    let secs = totalSeconds % 60
    return String(format: "%02d:%02d:%02d", hours, minutes, secs)
}

func startUsageReporting(deviceSerial: String) {

    UserManager.shared.fetchUserInfo(serialNumber: deviceSerial) { userInfo in

        guard let userInfo = userInfo else {
            os_log("Failed to get user info for %@", deviceSerial)
            return
        }

        Task { @MainActor in
            startUsageReporting(userInfo: userInfo)
        }
    }
}

func startUsageReporting(userInfo: CachedUserInfo) {

    DispatchQueue.main.async {
        Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { _ in

            let usageEntries = AppUsageTracker.shared.currentSnapshot()
            guard !usageEntries.isEmpty else { return }

            let dateFormatter = ISO8601DateFormatter()
            dateFormatter.timeZone = .current
            let nowISO = dateFormatter.string(from: Date())

            for entry in usageEntries {

                let payload = AppUsageReportPayload(
                    id: 0,
                    appName: entry.appName,
                    packageName: entry.bundleId,
                    totalTime: formatAsHHMMSS(entry.seconds),
                    timeStamp: nowISO,
                    lastTime: nowISO,
                    appCategory: "General",
                    userId: userInfo.userId,
                    deviceId: userInfo.deviceId,
                    os: "macOS"
                )

                sendUsageReport(payload)
            }
        }
    }
}

func sendUsageReport(_ payload: AppUsageReportPayload) {

    guard let body = try? JSONEncoder().encode(payload) else {
        os_log("Failed to encode usage report for %{public}@", payload.appName)
        return
    }

    guard let url = URL(string: "https://mdmmaster.safe4sure.ai/api/AppUsage/add-Gen3") else {
        return
    }

    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("*/*", forHTTPHeaderField: "Accept")
    request.httpBody = body

    URLSession.shared.dataTask(with: request) { data, response, error in

        if let error = error {
            os_log("Usage report failed for %{public}@: %{public}@",
                   payload.appName,
                   error.localizedDescription)
            return
        }

        if let http = response as? HTTPURLResponse {

            os_log("Usage report sent for %{public}@ status:%d",
                   payload.appName,
                   http.statusCode)

            if http.statusCode >= 400,
               let data = data,
               let responseBody = String(data: data, encoding: .utf8) {

                os_log("Server response: %{public}@", responseBody)
            }
        }

    }.resume()
}
