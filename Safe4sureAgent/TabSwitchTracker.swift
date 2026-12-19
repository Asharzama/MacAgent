import AppKit
import Foundation
import os.log

final class TabSwitchTracker {
    static let shared = TabSwitchTracker()

    private static let ignoredBundleIDs: Set<String> = [
        "com.apple.loginwindow"
    ]

    private let service = TabSwitchService.shared
    private var isRunning = false
    private var userId: String = ""
    private var deviceId: Int = 0

    private var currentBundleID: String?
    private var activeEvent: TabSwitchEvent?
    private var pendingTask: Task<Void, Never>?

    private var workspaceObservers: [NSObjectProtocol] = []
    private var appObservers: [NSObjectProtocol] = []

    private init() {}

    func start(userId: String, deviceId: Int) {
        guard !isRunning else { return }
        guard !userId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            os_log("TabSwitchTracker skipped start: empty userId")
            return
        }

        isRunning = true
        self.userId = userId
        self.deviceId = deviceId

        registerObservers()

        let startupDate = Date()
        let frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let initialBundleID = frontmostBundleID.flatMap { Self.ignoredBundleIDs.contains($0) ? nil : $0 }
        currentBundleID = initialBundleID

        enqueue { [weak self] in
            guard let self = self else { return }
            if let unfinished = await self.service.getLatestUnfinishedTabSwitchEvent(
                userId: userId,
                deviceId: deviceId
            ) {
                await self.closeEvent(unfinished, at: startupDate)
            }

            if initialBundleID != nil {
                await self.openEvent(at: startupDate)
            }
        }

        os_log("TabSwitchTracker started for userId=%{public}@ deviceId=%d", userId, deviceId)
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()

        for observer in appObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        appObservers.removeAll()

        let stopDate = Date()
        currentBundleID = nil
        enqueue { [weak self] in
            guard let self = self, let active = self.activeEvent else { return }
            await self.closeEvent(active, at: stopDate)
            self.activeEvent = nil
        }

        os_log("TabSwitchTracker stopped")
    }

    private func registerObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter

        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      let bundleID = app.bundleIdentifier else {
                    return
                }
                Task { @MainActor [weak self] in
                    self?.handleAppActivated(bundleID: bundleID)
                }
            }
        )

        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleSessionPaused()
                }
            }
        )

        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.sessionDidResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleSessionPaused()
                }
            }
        )

        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.sessionDidBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleSessionResumed()
                }
            }
        )

        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleSessionResumed()
                }
            }
        )

        appObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.stop()
                }
            }
        )
    }

    private func handleAppActivated(bundleID: String) {
        guard isRunning else { return }

        let nextBundleID = Self.ignoredBundleIDs.contains(bundleID) ? nil : bundleID
        guard nextBundleID != currentBundleID else { return }

        let switchTime = Date()
        currentBundleID = nextBundleID

        enqueue { [weak self] in
            guard let self = self else { return }
            if let active = self.activeEvent {
                await self.closeEvent(active, at: switchTime)
                self.activeEvent = nil
            }
            if nextBundleID != nil {
                await self.openEvent(at: switchTime)
            }
        }
    }

    private func handleSessionPaused() {
        guard isRunning, currentBundleID != nil else { return }

        let pauseTime = Date()
        currentBundleID = nil

        enqueue { [weak self] in
            guard let self = self, let active = self.activeEvent else { return }
            await self.closeEvent(active, at: pauseTime)
            self.activeEvent = nil
        }
    }

    private func handleSessionResumed() {
        guard isRunning, currentBundleID == nil else { return }
        guard let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              !Self.ignoredBundleIDs.contains(bundleID) else {
            return
        }

        let resumeTime = Date()
        currentBundleID = bundleID

        enqueue { [weak self] in
            guard let self = self, self.activeEvent == nil else { return }
            await self.openEvent(at: resumeTime)
        }
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = pendingTask
        pendingTask = Task { @MainActor in
            await previous?.value
            await operation()
        }
    }

    private func openEvent(at startTime: Date) async {
        let payload = TabSwitchEvent(
            id: 0,
            userId: userId,
            deviceId: deviceId,
            startTime: startTime,
            endTime: nil,
            duration: nil
        )
        if let created = await service.postTabSwitchEvent(payload) {
            activeEvent = created
        }
    }

    private func closeEvent(_ event: TabSwitchEvent, at endTime: Date) async {
        let elapsed = max(0, endTime.timeIntervalSince(event.startTime))
        let updatePayload = TabSwitchEvent(
            id: event.id,
            userId: event.userId.isEmpty ? userId : event.userId,
            deviceId: event.deviceId == 0 ? deviceId : event.deviceId,
            startTime: event.startTime,
            endTime: endTime,
            duration: formatAsHHMMSS(elapsed)
        )
        _ = await service.updateTabSwitchEvent(eventId: event.id, updateData: updatePayload)
    }
}
