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

    enum ID: Hashable, Codable {
        case backupFailed(UUID)
        case autoBackupOff
        case overdue
        case cannotCheck
        case diskNearlyFull(UUID)

        var notificationIdentifier: String {
            switch self {
            case .backupFailed(let id): "backup_failed_\(id.uuidString)"
            case .autoBackupOff: "auto_backup_off"
            case .overdue: "backup_overdue"
            case .cannotCheck: "backup_cannot_check"
            case .diskNearlyFull(let id): "backup_disk_nearly_full_\(id.uuidString)"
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
        }
    }

    var hold: TimeInterval {
        switch self {
        case .autoBackupOff, .overdue, .cannotCheck: 10 * 60
        case .backupFailed, .diskNearlyFull: 0
        }
    }

    var repeatInterval: TimeInterval {
        switch self {
        case .diskNearlyFull: 7 * Self.day
        case .autoBackupOff, .overdue, .cannotCheck, .backupFailed: Self.day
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

    private enum CodingKeys: String, CodingKey {
        case observations, failures, failedAttempts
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
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(observations, forKey: .observations)
        try container.encode(failures, forKey: .failures)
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
                      observation.lastSent.map({ now.timeIntervalSince($0) >= alert.repeatInterval }) ?? true {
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
        }
    }
}
