import Foundation
import os.log

struct DeviceDetailsResponse: Codable {
    let status: String
    let message: String
    let result: DeviceDetails
}

struct DeviceDetails: Codable {
    let Id: Int
    let UserId: String
}

struct CachedUserInfo {
    let userId: String
    let deviceId: Int
}

final class UserManager {

    static let shared = UserManager()

    private let userIdKey = "Safe4SureUserId"
    private let deviceIdKey = "Safe4SureDeviceId"
    private let didClearCachedUserInfoOnFirstLaunchKey = "Safe4SureDidClearCachedUserInfoOnFirstLaunch"

    func clearCachedUserInfoOnFirstLaunch() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: didClearCachedUserInfoOnFirstLaunchKey) else {
            return
        }

        defaults.removeObject(forKey: userIdKey)
        defaults.removeObject(forKey: deviceIdKey)
        defaults.set(true, forKey: didClearCachedUserInfoOnFirstLaunchKey)
    }

    var cachedUserInfo: CachedUserInfo? {

        guard
            let userId = UserDefaults.standard.string(forKey: userIdKey)
        else {
            return nil
        }

        let deviceId = UserDefaults.standard.integer(forKey: deviceIdKey)

        return CachedUserInfo(
            userId: userId,
            deviceId: deviceId
        )
    }

    func fetchUserInfo(serialNumber: String,
                       completion: @escaping (CachedUserInfo?) -> Void) {

        if let cached = cachedUserInfo {
            completion(cached)
            return
        }

        guard let url = ConfigurationManager.apiURL(
            path: "ios/devices/serialnumber/\(serialNumber)"
        ) else {
            os_log("Failed to construct user info URL from configuration")
            completion(nil)
            return
        }

        URLSession.shared.dataTask(with: url) { data, _, error in

            guard
                error == nil,
                let data = data,
                let response = try? JSONDecoder().decode(DeviceDetailsResponse.self, from: data)
            else {
                completion(nil)
                return
            }

            UserDefaults.standard.set(response.result.UserId, forKey: self.userIdKey)
            UserDefaults.standard.set(response.result.Id, forKey: self.deviceIdKey)

            completion(
                CachedUserInfo(
                    userId: response.result.UserId,
                    deviceId: response.result.Id
                )
            )

        }.resume()
    }
}
