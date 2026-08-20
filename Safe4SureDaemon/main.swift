import Foundation
import os.log

os_log("Safe4Sure daemon started")

let info = collectDeviceInfo()
if let jsonData = try? JSONEncoder().encode(info),
   let jsonString = String(data: jsonData, encoding: .utf8) {
    os_log("Device info: %{public}@", jsonString)
}

reportDeviceInfo(info)

startAppBlockingMonitor()

startPolicySync(deviceSerial: info.serialNumber)

fetchAndReconcileInstalledApps(deviceSerial: info.serialNumber)

Timer.scheduledTimer(withTimeInterval: 120.0, repeats: true) { _ in
    fetchAndReconcileInstalledApps(deviceSerial: info.serialNumber)
}

refreshBrowserBlocklist()

Timer.scheduledTimer(withTimeInterval: 300.0, repeats: true) { _ in   // every 5 minutes
    refreshBrowserBlocklist()
}

Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { _ in
    EnforcementState.shared.refresh()
}

Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { _ in
    checkEnrollmentStatus(deviceSerial: info.serialNumber)
}

RunLoop.current.run()
