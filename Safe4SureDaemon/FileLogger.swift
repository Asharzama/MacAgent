import Foundation
import os.log

final class FileLogger {
    static let shared = FileLogger()

    private let logURL = URL(fileURLWithPath: "/Library/Application Support/Safe4Sure/log.txt")
    private let queue = DispatchQueue(label: "com.safe4sure.filelogger")
    private let maxSizeBytes = 5 * 1024 * 1024   // 5MB cap, then rotate

    private init() {
        ensureLogFileExists()
    }

    func log(_ message: String) {
        queue.async {
            self.rotateIfNeeded()

            let dateFormatter = ISO8601DateFormatter()
            dateFormatter.timeZone = .current
            let timestamp = dateFormatter.string(from: Date())
            let line = "[\(timestamp)] \(message)\n"

            guard let data = line.data(using: .utf8) else { return }

            if let handle = try? FileHandle(forWritingTo: self.logURL) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: self.logURL)
                self.fixPermissions()
            }
        }
    }

    private func ensureLogFileExists() {
        let dir = logURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        fixPermissions()
    }

    private func fixPermissions() {
        // World-readable and writable so any user (or the daemon itself, always root) can open/append
        try? FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: logURL.path)
    }

    private func rotateIfNeeded() {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: logURL.path),
              let size = attributes[.size] as? Int, size > maxSizeBytes else { return }

        let archivedURL = logURL.deletingLastPathComponent().appendingPathComponent("log_previous.txt")
        try? FileManager.default.removeItem(at: archivedURL)
        try? FileManager.default.moveItem(at: logURL, to: archivedURL)
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        fixPermissions()
    }
}

// Convenience function so call sites read cleanly, and logs to BOTH os_log (Console.app) and the file
func appLog(_ message: String) {
    os_log("%{public}@", message)
    FileLogger.shared.log(message)
}
