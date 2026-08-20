import Foundation
import IOKit

struct MacDeviceInfo: Codable {
    let serialNumber: String
    let hardwareUUID: String
    let modelIdentifier: String
    let deviceName: String
    let osVersion: String
    let cpuBrand: String
    let totalRAMGB: Double
    let macAddress: String?
}

func getIOPlatformInfo(_ key: String) -> String {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
    defer { IOObjectRelease(service) }
    guard let cfValue = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0) else {
        return "Unknown"
    }
    return (cfValue.takeRetainedValue() as? String) ?? "Unknown"
}

func getModelIdentifier() -> String {
    var size = 0
    sysctlbyname("hw.model", nil, &size, nil, 0)
    var model = [CChar](repeating: 0, count: size)
    sysctlbyname("hw.model", &model, &size, nil, 0)
    return String(cString: model)
}

func getCPUBrand() -> String {
    var size = 0
    sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
    var buf = [CChar](repeating: 0, count: size)
    sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
    return String(cString: buf)
}

func getPrimaryMACAddress() -> String? {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/sbin/ifconfig")
    task.arguments = ["en0"]
    let pipe = Pipe()
    task.standardOutput = pipe
    try? task.run()
    task.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    guard let output = String(data: data, encoding: .utf8) else { return nil }
    for line in output.split(separator: "\n") where line.contains("ether") {
        return line.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "ether ", with: "")
    }
    return nil
}

func collectDeviceInfo() -> MacDeviceInfo {
    let serial = getIOPlatformInfo("IOPlatformSerialNumber")
    let uuid = getIOPlatformInfo("IOPlatformUUID")
    let model = getModelIdentifier()
    let name = Host.current().localizedName ?? "Unknown"
    let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
    let cpu = getCPUBrand()
    let ramBytes = ProcessInfo.processInfo.physicalMemory
    let ramGB = Double(ramBytes) / 1_073_741_824.0
    let mac = getPrimaryMACAddress()

    return MacDeviceInfo(
        serialNumber: serial,
        hardwareUUID: uuid,
        modelIdentifier: model,
        deviceName: name,
        osVersion: osVersion,
        cpuBrand: cpu,
        totalRAMGB: (ramGB * 100).rounded() / 100,
        macAddress: mac
    )
}
