//
//  NotificationProvider.swift
//  TimeMachineStatus
//
//  Created by Jason Bowdach on 07.12.26.
//
//  Copyright © 2026 Lukas Pistrol. All rights reserved.
//
//  See LICENSE.md for license information.
//

import AppKit
import Logging
import SwiftUI
import UserNotifications

@MainActor
protocol NotificationProvider {
    var isDenied: Bool { get }

    func requestAuthorization() async
    func refreshAuthorization() async
    func check(utility: any TMUtility)
}

@MainActor
@Observable
class NotificationProviderMock: NotificationProvider {
    let isDenied: Bool

    init(isDenied: Bool = false) {
        self.isDenied = isDenied
    }

    func requestAuthorization() async {}
    func refreshAuthorization() async {}
    func check(utility: any TMUtility) {}
}

@MainActor
@Observable
class NotificationProviderImpl: NSObject, NotificationProvider, UNUserNotificationCenterDelegate {
    private(set) var isDenied = false
    @ObservationIgnored var openAppSettings: (() -> Bool)?

    @ObservationIgnored
    @AppStorage(StorageKeys.notificationsEnabled.id)
    private var isEnabled = StorageKeys.notificationsEnabled.default

    @ObservationIgnored
    @AppStorage(StorageKeys.notificationsOverdueDays.id)
    private var overdueDays = StorageKeys.notificationsOverdueDays.default

    @ObservationIgnored
    @AppStorage(StorageKeys.notificationLedger.id)
    private var ledgerData = StorageKeys.notificationLedger.default

    private let center = UNUserNotificationCenter.current()
    private let log = Logger(label: "\(Bundle.identifier).NotificationProvider")
    @ObservationIgnored private var isChecking = false
    @ObservationIgnored private lazy var ledger = loadLedger()

    func requestAuthorization() async {
        do {
            if await authorizationStatus() == .notDetermined, isEnabled {
                _ = try await center.requestAuthorization(options: [.alert, .sound])
            }
        } catch {
            log.error("Error requesting notification authorization: \(error)")
        }
        await refreshAuthorization()
    }

    func refreshAuthorization() async {
        _ = await authorizationStatus()
    }

    private func authorizationStatus() async -> UNAuthorizationStatus {
        let status = await center.notificationSettings().authorizationStatus
        isDenied = status == .denied
        return status
    }

    func check(utility: any TMUtility) {
        guard isEnabled, !isChecking else { return }
        isChecking = true
        Task {
            defer { isChecking = false }
            let authorization = await authorizationStatus()
            guard isEnabled else { return }
            await updateAlerts(utility: utility, canSend: authorization == .authorized)
        }
    }

    private func updateAlerts(utility: any TMUtility, canSend: Bool) async {
        let now = Date.now
        let preferences = utility.preferences
        let running = utility.status.running
        let runningID = utility.status.activeDestinationID
        let alerts = BackupAlert.evaluate(
            preferences: preferences,
            isReadable: utility.canReadPreferences,
            lastUpdated: utility.lastUpdated,
            runningDestinationID: runningID,
            isRunning: running,
            overdueAfter: Double(overdueDays) * BackupAlert.day,
            now: now
        )
        let suppressed = suppressedAlerts(preferences: preferences, running: running, runningID: runningID)
        let previous = ledger
        let (send, resolved) = ledger.due(alerts, now: now, preserving: suppressed)
        if !resolved.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: resolved.map(\.notificationIdentifier))
        }
        if ledger != previous {
            saveLedger()
        }

        guard canSend else { return }
        for alert in send {
            guard isEnabled else { break }
            await deliver(alert, preferences: preferences)
        }
    }

    private func suppressedAlerts(
        preferences: Preferences?,
        running: Bool,
        runningID: UUID?
    ) -> Set<BackupAlert.ID> {
        guard running else { return [] }

        var suppressed: Set<BackupAlert.ID> = []
        if preferences?.autoBackup != false {
            suppressed.insert(.overdue)
        }
        for destination in preferences?.destinations ?? []
        where runningID == nil || runningID == destination.destinationID {
            suppressed.insert(.backupFailed(destination.destinationID))
            suppressed.insert(.diskNearlyFull(destination.destinationID))
        }
        return suppressed
    }

    private func deliver(_ alert: BackupAlert, preferences: Preferences?) async {
        let content = UNMutableNotificationContent()
        content.sound = .default
        switch alert {
        case .backupFailed(_, let name, _):
            let disk = name ?? String(localized: "notification_unnamed_disk")
            content.title = String(localized: "notification_backup_failed_title")
            content.body = String(localized: "notification_backup_failed_body_\(disk)")
        case .autoBackupOff:
            content.title = String(localized: "notification_auto_backup_off_title")
            content.body = String(localized: "notification_auto_backup_off_body")
        case .overdue(let lastBackup):
            content.title = String(localized: "notification_overdue_title")
            if let lastBackup {
                let relative = lastBackup.formatted(.relativeDate)
                content.body = String(localized: "notification_overdue_body_\(relative)")
            } else {
                content.body = String(localized: "notification_never_backed_up_body")
            }
        case .cannotCheck:
            content.title = String(localized: "notification_cannot_check_title")
            content.body = String(localized: "notification_cannot_check_body")
        case .diskNearlyFull(let id, let name):
            guard let bytes = preferences?.destinations?.first(where: { $0.destinationID == id })?.bytesAvailable
            else { return }

            let disk = name ?? String(localized: "notification_unnamed_disk")
            let free = bytes.formatted(.byteCount(style: .file))
            content.title = String(localized: "notification_disk_nearly_full_title")
            content.body = String(localized: "notification_disk_nearly_full_body_\(disk)_\(free)")
        }

        let request = UNNotificationRequest(identifier: alert.id.notificationIdentifier, content: content, trigger: nil)
        do {
            try await center.add(request)
            ledger.recordSent(alert, now: .now)
            saveLedger()
        } catch {
            log.error("Error sending notification: \(error)")
        }
    }

    private func loadLedger() -> BackupAlertLedger {
        guard !ledgerData.isEmpty else { return BackupAlertLedger() }
        do {
            return try JSONDecoder().decode(BackupAlertLedger.self, from: ledgerData)
        } catch {
            log.error("Error reading notification ledger: \(error)")
            return BackupAlertLedger()
        }
    }

    private func saveLedger() {
        do {
            let data = try JSONEncoder().encode(ledger)
            if data != ledgerData {
                ledgerData = data
            }
        } catch {
            log.error("Error saving notification ledger: \(error)")
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let identifier = response.notification.request.identifier
        await MainActor.run {
            if identifier == BackupAlert.ID.cannotCheck.notificationIdentifier {
                if openAppSettings?() != true {
                    log.error("Could not open app settings")
                }
            } else if !NSWorkspace.shared.open(Constants.URLs.timeMachineSystemSettings) {
                log.error("Could not open Time Machine settings")
            }
        }
    }
}
