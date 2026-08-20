import Foundation

struct DeviceUnenrollmentResponse: Codable {
    let status: String
    let message: String
    let result: DeviceUnenrollmentResult
}

struct DeviceUnenrollmentResult: Codable {
    let Id: Int
    let SerialNumber: String
    let DeviceId: Int
    let IsUnEnroller: Bool
    let TimeStamp: String
    let RequestedByUserId: String
    let UnEnrollDate: String
}

private var unenrollmentInProgress = false
private let unenrollmentLock = NSLock()

func checkEnrollmentStatus(deviceSerial: String) {
    unenrollmentLock.lock()
    if unenrollmentInProgress {
        unenrollmentLock.unlock()
        return
    }
    unenrollmentLock.unlock()

    let urlString = "https://iosbackend.safe4sure.ai/api/v1/mac/device-unenrollment/\(deviceSerial)"
    guard let url = URL(string: urlString) else { return }

    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.setValue("*/*", forHTTPHeaderField: "Accept")

    URLSession.shared.dataTask(with: request) { data, response, error in
        if let error = error {
            appLog("Enrollment status check failed: \(error.localizedDescription)")
            return
        }
        guard let data = data,
              let decoded = try? JSONDecoder().decode(DeviceUnenrollmentResponse.self, from: data),
              decoded.status == "success" else {
            appLog("Enrollment status response malformed")
            return
        }

        let result = decoded.result

        guard result.SerialNumber == deviceSerial else {
            appLog("Enrollment status serial mismatch — ignoring response")
            return
        }

        if result.IsUnEnroller {
            unenrollmentLock.lock()
            if unenrollmentInProgress {
                unenrollmentLock.unlock()
                return
            }
            unenrollmentInProgress = true
            unenrollmentLock.unlock()

            appLog("Unenroll requested by backend (recordId=\(result.Id), deviceId=\(result.DeviceId), requestedBy=\(result.RequestedByUserId)) — starting self-removal")
            performFullUnenrollment(deviceSerial: deviceSerial) { success in
                appLog("Unenrollment completed with success=\(success)")
                if !success {
                    unenrollmentLock.lock()
                    unenrollmentInProgress = false
                    unenrollmentLock.unlock()
                }
            }
        }
    }.resume()
}

// Deleting the unenrollment record
func deleteUnenrollmentRecord(deviceSerial: String, completion: @escaping (Bool) -> Void) {
    let urlString = "https://iosbackend.safe4sure.ai/api/v1/mac/device-unenrollment/\(deviceSerial)"
    guard let url = URL(string: urlString) else {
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
