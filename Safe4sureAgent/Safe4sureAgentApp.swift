import SwiftUI
import ServiceManagement
import os.log

@main
struct Safe4sureAgentApp: App {
    init() {
        do {
            try ConfigurationManager.loadConfiguration()
        } catch {
            os_log("Configuration load failed: %{public}@", error.localizedDescription)
        }

        UserManager.shared.clearCachedUserInfoOnFirstLaunch()

        do {
            try SMAppService.mainApp.register()
        } catch {
            print("Login item registration failed: \(error.localizedDescription)")
        }

        do {
            let daemon = SMAppService.daemon(plistName: "com.safe4sure.agent.plist")
            try daemon.register()
        } catch {
            print("Daemon auto-registration failed: \(error.localizedDescription)")
        }

        AppUsageTracker.shared.start()

        let deviceSerial = getDeviceSerialNumber()
        UserManager.shared.fetchUserInfo(serialNumber: deviceSerial) { userInfo in
            guard let userInfo = userInfo else {
                os_log("Failed to get user info for %{public}@", deviceSerial)
                return
            }

            Task { @MainActor in
                startUsageReporting(userInfo: userInfo)
                TabSwitchTracker.shared.start(userId: userInfo.userId, deviceId: userInfo.deviceId)
            }
        }
    }

    var body: some Scene {
        #if DEBUG
        WindowGroup {
            ContentView()
        }
        #else
        Settings {
            EmptyView()
        }
        #endif
    }
}
