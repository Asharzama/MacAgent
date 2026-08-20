import Foundation
import os.log

struct EnforcementConfig: Codable {
    var enforcementEnabled: Bool
}

final class EnforcementState {
    static let shared = EnforcementState()

    private var enabled: Bool = true
    private let queue = DispatchQueue(label: "com.safe4sure.enforcementstate", attributes: .concurrent)
    private let configPath = "/Library/Application Support/Safe4Sure/config.json"

    private init() {
        loadFromDisk()
    }

    var isEnabled: Bool {
        queue.sync { enabled }
    }

    func refresh() {
        loadFromDisk()
    }

    func forceDisable() {
        queue.async(flags: .barrier) {
            self.enabled = false
        }
    }
    
    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: configPath)),
              let config = try? JSONDecoder().decode(EnforcementConfig.self, from: data) else {
            // No config file yet — default to enabled (safe default for production;
            // during dev you'll create the file explicitly to disable)
            queue.async(flags: .barrier) { self.enabled = true }
            return
        }

        queue.async(flags: .barrier) {
            let changed = self.enabled != config.enforcementEnabled
            self.enabled = config.enforcementEnabled
            if changed {
                appLog("Enforcement state changed: \(config.enforcementEnabled ? "ENABLED" : "DISABLED")")
            }
        }
    }
}
