//
//  BackupAlert.swift
//  TimeMachineStatus
//
//  Created by Jason Bowdach on 07.12.26.
//
//  Copyright © 2026 Lukas Pistrol. All rights reserved.
//
//  See LICENSE.md for license information.
//

import Foundation
import UserNotifications

enum BackupNotificationAvailability {
    case available
    case needsPermission
    case needsSettings

    init(status: UNAuthorizationStatus, alertSetting: UNNotificationSetting, alertStyle: UNAlertStyle) {
        if status == .notDetermined {
            self = .needsPermission
        } else if status == .authorized, alertSetting == .enabled, alertStyle == .banner || alertStyle == .alert {
            self = .available
        } else {
            self = .needsSettings
        }
    }
}

enum BackupAlert: Hashable {
    case backupFailed(destinationID: UUID, name: String?, attempt: Date)
    case autoBackupOff
    case overdue(lastBackup: Date?)
    case cannotCheck
    case diskNearlyFull(destinationID: UUID, name: String?)
    case backupStalled(destinationID: UUID?, name: String?, quietFor: TimeInterval)
    case diskUnreachable(destinationID: UUID?, name: String?, since: Date)
    case wontFit(destinationID: UUID, name: String?, needed: Int64, available: Int64)

    enum ID: Hashable, Codable {
        case backupFailed(UUID)
        case autoBackupOff
        case overdue
        case cannotCheck
        case diskNearlyFull(UUID)
        case backupStalled
        case diskUnreachable(UUID?)
        case wontFit(UUID)

        var notificationIdentifier: String {
            switch self {
            case .backupFailed(let id): "backup_failed_\(id.uuidString)"
            case .autoBackupOff: "auto_backup_off"
            case .overdue: "backup_overdue"
            case .cannotCheck: "backup_cannot_check"
            case .diskNearlyFull(let id): "backup_disk_nearly_full_\(id.uuidString)"
            case .backupStalled: "backup_stalled"
            case .diskUnreachable(let id): "backup_disk_unreachable_\(id?.uuidString ?? "unknown")"
            case .wontFit(let id): "backup_wont_fit_\(id.uuidString)"
            }
        }
    }

    var id: ID {
        switch self {
        case .backupFailed(let id, _, _): .backupFailed(id)
        case .autoBackupOff: .autoBackupOff
        case .overdue: .overdue
        case .cannotCheck: .cannotCheck
        case .diskNearlyFull(let id, _): .diskNearlyFull(id)
        case .backupStalled: .backupStalled
        case .diskUnreachable(let id, _, _): .diskUnreachable(id)
        case .wontFit(let id, _, _, _): .wontFit(id)
        }
    }

    var hold: TimeInterval {
        switch self {
        case .autoBackupOff, .overdue, .cannotCheck: 10 * 60
        case .backupFailed, .diskNearlyFull, .backupStalled, .diskUnreachable, .wontFit: 0
        }
    }

    var repeatInterval: TimeInterval {
        switch self {
        case .diskNearlyFull: 7 * Self.day
        case .autoBackupOff, .overdue, .cannotCheck, .backupFailed: Self.day
        case .backupStalled, .diskUnreachable, .wontFit: Self.day
        }
    }

    /// These alerts come and go with each backup attempt, so their repeat interval
    /// also applies after they resolve: hourly retries alert at most once a day.
    var cooldownSurvivesResolution: Bool {
        switch self {
        case .backupStalled, .diskUnreachable, .wontFit: true
        case .backupFailed, .autoBackupOff, .overdue, .cannotCheck, .diskNearlyFull: false
        }
    }

    static let day: TimeInterval = 24 * 60 * 60

    // Time Machine fills disks on purpose, so a higher threshold nags healthy setups.
    private static let minimumFreeFraction = 0.05
    private static let minimumFreeBytes = 10_000_000_000.0

    static func evaluate(
        preferences: Preferences?,
        isReadable: Bool,
        lastUpdated: Date?,
        runningDestinationID: UUID?,
        isRunning: Bool,
        overdueAfter: TimeInterval,
        activity: BackupActivityFindings = .none,
        now: Date
    ) -> Set<Self> {
        guard isReadable, let lastUpdated, now.timeIntervalSince(lastUpdated) <= 60 * 60 else {
            return [.cannotCheck]
        }

        var alerts: Set<Self> = []
        if preferences?.autoBackup == false {
            alerts.insert(.autoBackupOff)
        } else if !isRunning {
            let latest = preferences?.latestBackupDate
            if latest.map({ now.timeIntervalSince($0) > overdueAfter }) ?? true {
                alerts.insert(.overdue(lastBackup: latest))
            }
        }

        for destination in preferences?.destinations ?? [] {
            let id = destination.destinationID
            guard !isRunning || (runningDestinationID != nil && runningDestinationID != id) else { continue }

            let name = destination.lastKnownVolumeName
            if let attempt = destination.attemptDates?.max(),
               destination.snapshotDates?.max().map({ attempt > $0 }) ?? true {
                alerts.insert(.backupFailed(destinationID: id, name: name, attempt: attempt))
            }

            if diskIsNearlyFull(destination) {
                alerts.insert(.diskNearlyFull(destinationID: id, name: name))
            }
        }

        alerts.formUnion(activityAlerts(activity, preferences: preferences))
        return alerts
    }

    private static func activityAlerts(_ activity: BackupActivityFindings, preferences: Preferences?) -> Set<Self> {
        func name(_ id: UUID?) -> String? {
            guard let id else { return nil }
            return preferences?.destinations?.first { $0.destinationID == id }?.lastKnownVolumeName
        }

        var alerts: Set<Self> = []
        if let stall = activity.stall {
            alerts.insert(.backupStalled(
                destinationID: stall.destinationID,
                name: name(stall.destinationID),
                quietFor: stall.quietFor
            ))
        }
        for (id, since) in activity.unreachable {
            alerts.insert(.diskUnreachable(destinationID: id, name: name(id), since: since))
        }
        for (id, record) in activity.wontFit {
            alerts.insert(.wontFit(destinationID: id, name: name(id), needed: record.needed, available: record.available))
        }
        return alerts
    }

    private static func diskIsNearlyFull(_ destination: Destination) -> Bool {
        guard let available = destination.bytesAvailable else { return false }
        let free = Double(available)
        let capacity = destination.quotaGB.map { $0 * 1_000_000_000 }
            ?? destination.bytesUsed.map { Double($0) + free }
        guard let capacity, capacity > 0 else { return false }
        return free < max(capacity * minimumFreeFraction, minimumFreeBytes)
    }
}

extension BackupAlert {
    /// The notification title and body, or nil when the alert can't be described
    /// with the current settings.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    func notificationText(
        preferences: Preferences?,
        now: Date,
        bundle: Bundle = .main,
        locale: Locale = .autoupdatingCurrent
    ) -> (title: String, body: String)? {
        func disk(_ name: String?) -> String {
            name ?? String(localized: "notification_unnamed_disk", bundle: bundle)
        }
        func bytes(_ count: Int64) -> String {
            count.formatted(.byteCount(style: .file).locale(locale))
        }

        switch self {
        case .backupFailed(_, let name, _):
            let disk = disk(name)
            return (
                String(localized: "notification_backup_failed_title", bundle: bundle),
                String(localized: "notification_backup_failed_body_\(disk)", bundle: bundle)
            )
        case .autoBackupOff:
            return (
                String(localized: "notification_auto_backup_off_title", bundle: bundle),
                String(localized: "notification_auto_backup_off_body", bundle: bundle)
            )
        case .overdue(let lastBackup):
            let title = String(localized: "notification_overdue_title", bundle: bundle)
            if let lastBackup {
                let relative = lastBackup.formatted(.relativeDate)
                return (title, String(localized: "notification_overdue_body_\(relative)", bundle: bundle))
            }
            return (title, String(localized: "notification_never_backed_up_body", bundle: bundle))
        case .cannotCheck:
            return (
                String(localized: "notification_cannot_check_title", bundle: bundle),
                String(localized: "notification_cannot_check_body", bundle: bundle)
            )
        case .diskNearlyFull(let id, let name):
            guard let available = preferences?.destinations?.first(where: { $0.destinationID == id })?.bytesAvailable
            else { return nil }

            let disk = disk(name)
            let free = Int64(available).formatted(.byteCount(style: .file))
            return (
                String(localized: "notification_disk_nearly_full_title", bundle: bundle),
                String(localized: "notification_disk_nearly_full_body_\(disk)_\(free)", bundle: bundle)
            )
        case .backupStalled(_, let name, let quietFor):
            let disk = disk(name)
            let duration = Self.formatDuration(quietFor, locale: locale)
            return (
                String(localized: "notification_backup_stalled_title", bundle: bundle),
                String(localized: "notification_backup_stalled_body_\(disk)_\(duration)", bundle: bundle)
            )
        case .diskUnreachable(_, let name, let since):
            let disk = disk(name)
            let duration = Self.formatDuration(max(0, now.timeIntervalSince(since)), locale: locale)
            return (
                String(localized: "notification_disk_unreachable_title", bundle: bundle),
                String(localized: "notification_disk_unreachable_body_\(disk)_\(duration)", bundle: bundle)
            )
        case .wontFit(_, let name, let needed, let available):
            let disk = disk(name)
            let neededText = bytes(needed)
            let availableText = bytes(available)
            return (
                String(localized: "notification_wont_fit_title", bundle: bundle),
                String(localized: "notification_wont_fit_body_\(neededText)_\(disk)_\(availableText)", bundle: bundle)
            )
        }
    }

    /// A rounded duration such as "3 hours" or "45 minutes".
    static func formatDuration(_ interval: TimeInterval, locale: Locale) -> String {
        let formatter = DateComponentsFormatter()
        var calendar = Calendar.current
        calendar.locale = locale
        formatter.calendar = calendar
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.hour, .minute]
        formatter.maximumUnitCount = 1
        return formatter.string(from: max(interval, 0)) ?? ""
    }
}

struct BackupAlertLedger: Codable, Equatable {
    private struct Observation: Codable, Equatable {
        let firstSeen: Date
        var lastSent: Date?
    }

    private struct Failure: Codable, Equatable {
        let attempt: Date
        var lastSent: Date?
    }

    private var observations: [BackupAlert.ID: Observation] = [:]
    private var failures: [UUID: Failure] = [:]
    /// Last send per alert whose repeat interval outlives its resolution.
    private var cooldowns: [BackupAlert.ID: Date] = [:]

    private static let cooldownRetention: TimeInterval = 7 * BackupAlert.day

    private enum CodingKeys: String, CodingKey {
        case observations, failures, failedAttempts, cooldowns
    }

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        observations = try container.decode([BackupAlert.ID: Observation].self, forKey: .observations)
        if let saved = try container.decodeIfPresent([UUID: Failure].self, forKey: .failures) {
            failures = saved
        } else {
            let legacy = try container.decode([UUID: Set<Date>].self, forKey: .failedAttempts)
            for (id, attempts) in legacy {
                if let attempt = attempts.max() {
                    failures[id] = Failure(attempt: attempt, lastSent: observations[.backupFailed(id)]?.lastSent)
                }
            }
        }
        cooldowns = try container.decodeIfPresent([BackupAlert.ID: Date].self, forKey: .cooldowns) ?? [:]
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(observations, forKey: .observations)
        try container.encode(failures, forKey: .failures)
        try container.encode(cooldowns, forKey: .cooldowns)
    }

    mutating func due(
        _ current: Set<BackupAlert>,
        now: Date,
        destinations: [Destination] = [],
        preserving suppressed: Set<BackupAlert.ID> = []
    ) -> (send: Set<BackupAlert>, resolved: Set<BackupAlert.ID>) {
        let active = Set(current.map(\.id))
        let known = Set(observations.keys)
        let canCheck = !current.contains(.cannotCheck)
        let resolved = canCheck ? known.subtracting(active).subtracting(suppressed) : []
        if canCheck {
            for destination in destinations {
                let id = destination.destinationID
                if !suppressed.contains(.backupFailed(id)),
                   let failure = failures[id], failure.lastSent != nil,
                   let success = destination.snapshotDates?.max(), success > failure.attempt {
                    failures[id]?.lastSent = nil
                }
            }
        }
        for id in resolved {
            observations.removeValue(forKey: id)
        }
        cooldowns = cooldowns.filter { now.timeIntervalSince($0.value) < Self.cooldownRetention }

        var send: Set<BackupAlert> = []
        for alert in current {
            let observation = observations[alert.id, default: Observation(firstSeen: now)]
            observations[alert.id] = observation

            if case .backupFailed(let id, _, let attempt) = alert {
                let failure = failures[id]
                if failure.map({ attempt > $0.attempt }) ?? true,
                   failure?.lastSent.map({ now.timeIntervalSince($0) >= alert.repeatInterval }) ?? true {
                    send.insert(alert)
                }
            } else if now.timeIntervalSince(observation.firstSeen) >= alert.hold,
                      observation.lastSent.map({ now.timeIntervalSince($0) >= alert.repeatInterval }) ?? true,
                      !alert.cooldownSurvivesResolution
                        || cooldowns[alert.id].map({ now.timeIntervalSince($0) >= alert.repeatInterval }) ?? true {
                send.insert(alert)
            }
        }
        return (send, resolved)
    }

    mutating func recordSent(_ alert: BackupAlert, now: Date) {
        if case .backupFailed(let id, _, let attempt) = alert {
            if failures[id].map({ attempt > $0.attempt }) ?? true {
                failures[id] = Failure(attempt: attempt, lastSent: now)
            }
        } else {
            observations[alert.id]?.lastSent = now
            if alert.cooldownSurvivesResolution {
                cooldowns[alert.id] = now
            }
        }
    }
}
