import Foundation

struct DeviceUnenrollmentResponse: Codable {
    let status: String
    let message: String
    let result: DeviceUnenrollmentResult?
}

struct DeviceUnenrollmentResult: Codable {
    let Id: Int
    let SerialNumber: String
    let IsUnEnroller: Bool
    let TimeStamp: String
    let RequestedByUserId: String
    let UnEnrollDate: String
}

var unenrollmentInProgress = false
let unenrollmentLock = NSLock()

func checkEnrollmentStatus(deviceSerial: String) {
    unenrollmentLock.lock()
    let alreadyRunning = unenrollmentInProgress
    unenrollmentLock.unlock()
    if alreadyRunning { return }

    guard let url = ConfigurationManager.apiURL(path: "mac/device-unenrollment/\(deviceSerial)") else {
        appLog("Enrollment status check failed: API URL is unavailable")
        return
    }

    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.cachePolicy = .reloadIgnoringLocalCacheData

    URLSession.shared.dataTask(with: request) { data, response, error in
        if let error = error {
            appLog("Enrollment status check failed: \(error.localizedDescription)")
            return
        }

        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        let body = data.flatMap { String(data: $0, encoding: .utf8) } ?? "<no body>"
        appLog("Enrollment status HTTP \(code): \(body)") // temporary, remove after debugging

        guard code == 200, let data = data else {
            appLog("Enrollment status: unexpected HTTP \(code)")
            return
        }

        let decoded: DeviceUnenrollmentResponse
        do {
            decoded = try JSONDecoder().decode(DeviceUnenrollmentResponse.self, from: data)
        } catch {
            appLog("Enrollment status decode error: \(error)")
            return
        }

        guard decoded.status == "success" else {
            appLog("Enrollment status: status=\(decoded.status)")
            return
        }

        // Requires `result` to be Optional in DeviceUnenrollmentResponse
        guard let result = decoded.result else {
            appLog("No unenrollment pending")
            return
        }

        guard result.SerialNumber == deviceSerial else {
            appLog("Enrollment status serial mismatch — ignoring response")
            return
        }

        guard result.IsUnEnroller else { return }

        unenrollmentLock.lock()
        if unenrollmentInProgress {
            unenrollmentLock.unlock()
            return
        }
        unenrollmentInProgress = true
        unenrollmentLock.unlock()

        appLog("Unenroll requested by backend (recordId=\(result.Id), requestedBy=\(result.RequestedByUserId)) — starting self-removal")

        performFullUnenrollment(deviceSerial: deviceSerial) { success in
            appLog("Unenrollment completed with success=\(success)")
            if !success {
                unenrollmentLock.lock()
                unenrollmentInProgress = false
                unenrollmentLock.unlock()
            }
        }
    }.resume()
}
// Deleting the unenrollment record
func deleteUnenrollmentRecord(deviceSerial: String, completion: @escaping (Bool) -> Void) {
    guard let url = ConfigurationManager.apiURL(path: "mac/device-unenrollment/\(deviceSerial)") else {
        appLog("Delete unenrollment record failed: API URL is unavailable")
        completion(false)
        return
    }

    var request = URLRequest(url: url)
    request.httpMethod = "DELETE"
    request.setValue("*/*", forHTTPHeaderField: "Accept")

    let task = URLSession.shared.dataTask(with: request) { _, response, error in
        if let error = error {
            appLog("Delete unenrollment record failed: \(error.localizedDescription)")
            completion(false)
            return
        }
        if let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) {
            appLog("Unenrollment record deleted successfully")
            completion(true)
        } else {
            appLog("Delete unenrollment record returned unexpected status")
            completion(false)
        }
    }
    task.resume()

    // Give the network call a moment to actually land before we potentially exit the process
    Thread.sleep(forTimeInterval: 1.0)
}
