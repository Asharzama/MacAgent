import Foundation
import IOKit

func getDeviceSerialNumber() -> String {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
    defer { IOObjectRelease(service) }
    guard let cfValue = IORegistryEntryCreateCFProperty(service, "IOPlatformSerialNumber" as CFString, kCFAllocatorDefault, 0) else {
        return "Unknown"
    }
    return (cfValue.takeRetainedValue() as? String) ?? "Unknown"
}
