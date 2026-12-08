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
        case .autoBackupOff, .overdue, .cannotCheck: Self.day
        case .backupFailed: .infinity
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

    private var observations: [BackupAlert.ID: Observation] = [:]
    private var failedAttempts: [UUID: Set<Date>] = [:]

    mutating func due(
        _ current: Set<BackupAlert>,
        now: Date,
        preserving suppressed: Set<BackupAlert.ID> = []
    ) -> (send: Set<BackupAlert>, resolved: Set<BackupAlert.ID>) {
        let active = Set(current.map(\.id))
        let known = Set(observations.keys)
        let resolved = current.contains(.cannotCheck) ? [] : known.subtracting(active).subtracting(suppressed)
        for id in resolved {
            observations.removeValue(forKey: id)
        }

        var send: Set<BackupAlert> = []
        for alert in current {
            let observation = observations[alert.id, default: Observation(firstSeen: now)]
            observations[alert.id] = observation

            if case .backupFailed(let id, _, let attempt) = alert {
                if failedAttempts[id]?.contains(attempt) != true {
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
        observations[alert.id]?.lastSent = now
        if case .backupFailed(let id, _, let attempt) = alert {
            failedAttempts[id, default: []].insert(attempt)
        }
    }
}
