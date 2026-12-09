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
    var availability: BackupNotificationAvailability { get }

    func requestAuthorization() async
    func refreshAuthorization() async
    func check(utility: any TMUtility)
}

@MainActor
@Observable
class NotificationProviderMock: NotificationProvider {
    let availability: BackupNotificationAvailability

    init(availability: BackupNotificationAvailability = .available) {
        self.availability = availability
    }

    func requestAuthorization() async {}
    func refreshAuthorization() async {}
    func check(utility: any TMUtility) {}
}

@MainActor
@Observable
class NotificationProviderImpl: NSObject, NotificationProvider, UNUserNotificationCenterDelegate {
    private(set) var availability: BackupNotificationAvailability = .needsSettings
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
    @ObservationIgnored private var isRequestingAuthorization = false
    @ObservationIgnored private lazy var ledger = loadLedger()
    @ObservationIgnored private var monitor = BackupActivityMonitor()

    func requestAuthorization() async {
        guard isEnabled, !isRequestingAuthorization else { return }
        isRequestingAuthorization = true
        defer { isRequestingAuthorization = false }

        do {
            if await readAvailability() == .needsPermission, isEnabled {
                _ = try await center.requestAuthorization(options: [.alert, .sound])
            }
        } catch {
            log.error("Error requesting notification authorization: \(error)")
        }
        await refreshAuthorization()
    }

    func refreshAuthorization() async {
        _ = await readAvailability()
    }

    private func readAvailability() async -> BackupNotificationAvailability {
        let settings = await center.notificationSettings()
        let availability = BackupNotificationAvailability(
            status: settings.authorizationStatus,
            alertSetting: settings.alertSetting,
            alertStyle: settings.alertStyle
        )
        self.availability = availability
        return availability
    }

    func check(utility: any TMUtility) {
        guard isEnabled, !isChecking else { return }
        isChecking = true
        Task {
            defer { isChecking = false }
            let availability = await readAvailability()
            guard isEnabled else { return }
            await updateAlerts(utility: utility, canSend: availability == .available)
        }
    }

    private func updateAlerts(utility: any TMUtility, canSend: Bool) async {
        let now = Date.now
        let preferences = utility.preferences
        let running = utility.status.running
        let runningID = utility.status.activeDestinationID
        let activity = monitor.observe(
            sample: utility.statusSample,
            preferences: preferences,
            preferencesReadAt: utility.lastUpdated,
            now: now
        )
        let alerts = BackupAlert.evaluate(
            preferences: preferences,
            isReadable: utility.canReadPreferences,
            lastUpdated: utility.lastUpdated,
            runningDestinationID: runningID,
            isRunning: running,
            overdueAfter: Double(overdueDays) * BackupAlert.day,
            activity: activity,
            now: now
        )
        let suppressed = suppressedAlerts(preferences: preferences, running: running, runningID: runningID)
        let previous = ledger
        let (send, resolved) = ledger.due(
            alerts,
            now: now,
            destinations: preferences?.destinations ?? [],
            preserving: suppressed
        )
        if !resolved.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: resolved.map(\.notificationIdentifier))
        }
        if ledger != previous {
            saveLedger(ledger)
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
        guard let text = alert.notificationText(preferences: preferences, now: .now) else { return }
        let content = UNMutableNotificationContent()
        content.sound = .default
        content.title = text.title
        content.body = text.body

        let request = UNNotificationRequest(identifier: alert.id.notificationIdentifier, content: content, trigger: nil)
        do {
            try await center.add(request)
            ledger.recordSent(alert, now: .now)
            saveLedger(ledger)
        } catch {
            log.error("Error sending notification: \(error)")
        }
    }

    private func loadLedger() -> BackupAlertLedger {
        guard !ledgerData.isEmpty else { return BackupAlertLedger() }
        do {
            let loaded = try JSONDecoder().decode(BackupAlertLedger.self, from: ledgerData)
            saveLedger(loaded)
            return loaded
        } catch {
            log.error("Error reading notification ledger: \(error)")
            return BackupAlertLedger()
        }
    }

    private func saveLedger(_ ledger: BackupAlertLedger) {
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
