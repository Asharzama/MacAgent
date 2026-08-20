import SwiftUI
import ServiceManagement

@main
struct Safe4sureAgentApp: App {
    init() {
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
        startUsageReporting(deviceSerial: getDeviceSerialNumber())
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
