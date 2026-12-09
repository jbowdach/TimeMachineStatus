//
//  BackupAlertTests.swift
//  TimeMachineStatusTests
//
//  Created on 09.12.26.
//
//  Copyright © 2026 Lukas Pistrol. All rights reserved.
//
//  See LICENSE.md for license information.
//

import Foundation
import Testing

private let hour: TimeInterval = 60 * 60
private let now = Date(timeIntervalSince1970: 1_796_666_400)

private func findings() -> BackupActivityFindings {
    BackupActivityFindings(
        stall: .init(destinationID: Fixtures.disk1, kind: .findingChanges, quietFor: 3 * hour),
        unreachable: [Fixtures.disk1: now - 2 * hour, nil: now - hour],
        wontFit: [Fixtures.disk1: .init(
            destinationID: Fixtures.disk1,
            needed: Fixtures.realTotalBytes - Fixtures.realCopiedBytes,
            available: Fixtures.realAvailableBytes,
            at: now
        )]
    )
}

private func evaluate(
    _ preferences: Preferences?,
    isReadable: Bool = true,
    activity: BackupActivityFindings
) -> Set<BackupAlert> {
    BackupAlert.evaluate(
        preferences: preferences,
        isReadable: isReadable,
        lastUpdated: now,
        runningDestinationID: Fixtures.disk1,
        isRunning: true,
        overdueAfter: 7 * BackupAlert.day,
        activity: activity,
        now: now
    )
}

private let stalled = BackupAlert.backupStalled(destinationID: Fixtures.disk1, name: "Backup Disk", quietFor: 3 * hour)

struct BackupAlertTests {
    @Test func evaluateMapsFindings() throws {
        let alerts = evaluate(try Fixtures.preferences("prefs-quota-share.plist"), activity: findings())
        #expect(alerts.contains(stalled))
        #expect(alerts.contains(.diskUnreachable(destinationID: Fixtures.disk1, name: "Backup Disk", since: now - 2 * hour)))
        #expect(alerts.contains(.diskUnreachable(destinationID: nil, name: nil, since: now - hour)))
        #expect(alerts.contains(.wontFit(
            destinationID: Fixtures.disk1,
            name: "Backup Disk",
            needed: Fixtures.realTotalBytes - Fixtures.realCopiedBytes,
            available: Fixtures.realAvailableBytes
        )))
    }

    @Test func cannotCheckStillExcludesEverythingElse() throws {
        let alerts = evaluate(try Fixtures.preferences("prefs-quota-share.plist"), isReadable: false, activity: findings())
        #expect(alerts == [.cannotCheck])
    }

    @Test func noFindingsAddNothing() throws {
        let alerts = evaluate(try Fixtures.preferences("prefs-quota-share.plist"), activity: .none)
        #expect(alerts.allSatisfy { !$0.cooldownSurvivesResolution })
    }

    @Test func newAlertsSendImmediatelyAndRepeatDaily() {
        var ledger = BackupAlertLedger()
        #expect(ledger.due([stalled], now: now).send == [stalled])
        ledger.recordSent(stalled, now: now)
        #expect(ledger.due([stalled], now: now + hour).send.isEmpty)
        #expect(ledger.due([stalled], now: now + 23 * hour).send.isEmpty)
        #expect(ledger.due([stalled], now: now + BackupAlert.day).send == [stalled])
    }

    @Test func cooldownSurvivesResolution() {
        var ledger = BackupAlertLedger()
        _ = ledger.due([stalled], now: now)
        ledger.recordSent(stalled, now: now)

        let resolved = ledger.due([], now: now + hour)
        #expect(resolved.resolved == [.backupStalled])
        #expect(ledger.due([stalled], now: now + 2 * hour).send.isEmpty)
        _ = ledger.due([], now: now + 3 * hour)
        #expect(ledger.due([stalled], now: now + BackupAlert.day).send == [stalled])
    }

    @Test func existingAlertsKeepTheirRules() {
        var ledger = BackupAlertLedger()
        let overdue = BackupAlert.overdue(lastBackup: nil)
        #expect(ledger.due([overdue], now: now).send.isEmpty)
        #expect(ledger.due([overdue], now: now + 10 * 60).send == [overdue])
        ledger.recordSent(overdue, now: now + 10 * 60)
        _ = ledger.due([], now: now + hour)
        _ = ledger.due([overdue], now: now + 2 * hour)
        // Without a surviving cooldown it may send again once its hold passes.
        #expect(ledger.due([overdue], now: now + 2 * hour + 10 * 60).send == [overdue])
    }

    @Test func legacyLedgerDecodes() throws {
        var ledger = try JSONDecoder().decode(BackupAlertLedger.self, from: Fixtures.data("ledger-legacy.json"))
        let legacyStart = Date(timeIntervalSinceReferenceDate: 786_000_000)
        let overdue = BackupAlert.overdue(lastBackup: nil)
        #expect(ledger.due([overdue], now: legacyStart + 12 * 60).send.isEmpty)
        #expect(ledger.due([stalled], now: legacyStart + 12 * 60).send == [stalled])
    }

    @Test func newFormatRoundTrips() throws {
        var ledger = BackupAlertLedger()
        _ = ledger.due([stalled], now: now)
        ledger.recordSent(stalled, now: now)
        _ = ledger.due([], now: now + hour)

        var decoded = try JSONDecoder().decode(BackupAlertLedger.self, from: JSONEncoder().encode(ledger))
        #expect(decoded == ledger)
        #expect(decoded.due([stalled], now: now + 2 * hour).send.isEmpty)
    }

    @Test func cooldownsArePrunedAfterAWeek() throws {
        var ledger = BackupAlertLedger()
        _ = ledger.due([stalled], now: now)
        ledger.recordSent(stalled, now: now)
        _ = ledger.due([], now: now + 8 * BackupAlert.day)
        let empty = try JSONEncoder().encode(BackupAlertLedger())
        #expect(try JSONEncoder().encode(ledger) == empty)
    }

    @Test func notificationIdentifiersAreUnique() {
        let ids: [BackupAlert.ID] = [
            .backupFailed(Fixtures.disk1), .backupFailed(Fixtures.disk2),
            .autoBackupOff, .overdue, .cannotCheck,
            .diskNearlyFull(Fixtures.disk1), .diskNearlyFull(Fixtures.disk2),
            .backupStalled,
            .diskUnreachable(Fixtures.disk1), .diskUnreachable(Fixtures.disk2), .diskUnreachable(nil),
            .wontFit(Fixtures.disk1), .wontFit(Fixtures.disk2)
        ]
        #expect(Set(ids.map(\.notificationIdentifier)).count == ids.count)
        #expect(BackupAlert.ID.diskUnreachable(nil).notificationIdentifier == "backup_disk_unreachable_unknown")
    }

    @Test func wontFitText() throws {
        let alert = BackupAlert.wontFit(
            destinationID: Fixtures.disk1,
            name: "Backup Disk",
            needed: Fixtures.realTotalBytes - Fixtures.realCopiedBytes,
            available: Fixtures.realAvailableBytes
        )
        let text = try #require(alert.notificationText(
            preferences: nil,
            now: now,
            bundle: Fixtures.localizedBundle("en"),
            locale: Locale(identifier: "en_US")
        ))
        #expect(text.title == "Backup won't fit")
        #expect(text.body.contains("1.76 TB"))
        // The plan expected "488.9 GB"; the shared .file byte style prints two decimals.
        #expect(text.body.contains("488.88 GB"))
        #expect(text.body.contains("\"Backup Disk\""))
    }

    @Test func stalledAndUnreachableText() throws {
        let english = try Fixtures.localizedBundle("en")
        let locale = Locale(identifier: "en_US")
        let stall = try #require(stalled.notificationText(preferences: nil, now: now, bundle: english, locale: locale))
        #expect(stall.title == "Backup seems stuck")
        #expect(stall.body.contains("3 hours"))

        let unreachable = BackupAlert.diskUnreachable(destinationID: nil, name: nil, since: now - 45 * 60)
        let text = try #require(unreachable.notificationText(preferences: nil, now: now, bundle: english, locale: locale))
        #expect(text.title == "Can't reach backup disk")
        #expect(text.body.contains("\"your backup disk\""))
        #expect(text.body.contains("45 minutes"))
    }
}
