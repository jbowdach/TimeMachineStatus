//
//  BackupActivityMonitorTests.swift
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

private let minute: TimeInterval = 60
private let hour: TimeInterval = 60 * minute

/// Drives a monitor with an injected clock.
private struct Harness {
    var monitor = BackupActivityMonitor(thresholds: .standard)
    var now = Date(timeIntervalSince1970: 1_796_666_400)
    var preferences: Preferences?
    var preferencesReadAt: Date?
    var findings = BackupActivityFindings.none

    init(preferences: Preferences?) {
        self.preferences = preferences
    }

    @discardableResult
    mutating func observe(_ sample: TMStatusSample?) -> BackupActivityFindings {
        findings = monitor.observe(
            sample: sample,
            preferences: preferences,
            preferencesReadAt: preferencesReadAt,
            now: now
        )
        return findings
    }

    /// Advances the clock in `step`s for `duration`, observing the sample after each step.
    @discardableResult
    mutating func run(
        _ sample: TMStatusSample?,
        for duration: TimeInterval,
        step: TimeInterval = minute
    ) -> BackupActivityFindings {
        var elapsed: TimeInterval = 0
        while elapsed + step <= duration + 0.000_1 {
            now += step
            elapsed += step
            observe(sample)
        }
        return findings
    }
}

private func copying(bytes: Int64?, total: Int64? = nil, phaseStart: Date? = nil) -> TMStatusSample {
    TMStatusSample(
        running: true,
        phase: "Copying",
        destinationID: Fixtures.disk1,
        dateOfStateChange: phaseStart,
        percent: -1,
        bytes: bytes,
        totalBytes: total
    )
}

private func phase(_ name: String, destination: UUID? = Fixtures.disk1) -> TMStatusSample {
    TMStatusSample(running: true, phase: name, destinationID: destination, percent: -1)
}

private let idle = TMStatusSample(running: false, percent: -1)

private func withBackups() throws -> Preferences {
    try Fixtures.preferences(
        lastDestinationID: Fixtures.disk1,
        destinations: [Fixtures.destination(Fixtures.disk1, snapshots: [Date(timeIntervalSince1970: 1_790_000_000)])]
    )
}

struct BackupActivityMonitorTests {
    // 1
    @Test func findingChangesWithoutCountersStallsAtThreeHours() throws {
        var harness = Harness(preferences: try Fixtures.preferences("prefs-quota-share.plist"))
        let sample = try Fixtures.status("status-findingchanges-no-counters.txt")
        harness.observe(sample)
        #expect(harness.run(sample, for: 2 * hour + 59 * minute).stall == nil)
        let stall = harness.run(sample, for: minute).stall
        #expect(stall?.kind == .findingChanges)
        #expect(stall?.destinationID == Fixtures.disk1)
        #expect(stall?.quietFor == 3 * hour)
    }

    // 2
    @Test func findingChangesWithFrozenCountersStallsAtNinetyMinutes() throws {
        var harness = Harness(preferences: try withBackups())
        var sample = try Fixtures.status("status-findingchanges-counters.txt")
        harness.observe(sample)
        #expect(harness.run(sample, for: 89 * minute).stall == nil)
        #expect(harness.run(sample, for: minute).stall?.kind == .findingChanges)

        var reset = Harness(preferences: try withBackups())
        reset.observe(sample)
        reset.run(sample, for: 80 * minute)
        sample.changedItemCount = 5_121
        // The first sample with the new count resets the clock to zero.
        #expect(reset.run(sample, for: 90 * minute).stall == nil)
        #expect(reset.run(sample, for: minute).stall != nil)
    }

    // 3
    @Test func slowCopyNeverStalls() throws {
        var harness = Harness(preferences: try withBackups())
        var bytes: Int64 = 0
        harness.observe(copying(bytes: bytes))
        for _ in 0..<(12 * 60 / 50) {
            #expect(harness.run(copying(bytes: bytes), for: 50 * minute).stall == nil)
            bytes += 1
        }
    }

    // 4
    @Test func frozenCopyStallsAfterAnHour() throws {
        var harness = Harness(preferences: try withBackups())
        harness.observe(copying(bytes: 100))
        #expect(harness.run(copying(bytes: 100), for: 59 * minute).stall == nil)
        #expect(harness.run(copying(bytes: 100), for: minute).stall?.kind == .copying)
    }

    @Test func frozenFirstBackupGetsTwiceAsLong() throws {
        let firstBackup = try Fixtures.preferences(
            lastDestinationID: Fixtures.disk1,
            destinations: [Fixtures.destination(Fixtures.disk1)]
        )
        var harness = Harness(preferences: firstBackup)
        harness.observe(copying(bytes: 100))
        #expect(harness.run(copying(bytes: 100), for: 119 * minute).stall == nil)
        #expect(harness.run(copying(bytes: 100), for: minute).stall != nil)
    }

    @Test func copyWithoutCountersStallsAtThreeHours() throws {
        var harness = Harness(preferences: try withBackups())
        harness.observe(copying(bytes: nil))
        #expect(harness.run(copying(bytes: nil), for: 3 * hour - minute).stall == nil)
        #expect(harness.run(copying(bytes: nil), for: minute).stall != nil)
    }

    // 5
    @Test func sleepGapIsNotCounted() throws {
        var harness = Harness(preferences: try withBackups())
        let sample = copying(bytes: 100)
        harness.observe(sample)
        harness.run(sample, for: 50 * minute)
        harness.now += 8 * hour
        #expect(harness.observe(sample).stall == nil)
        #expect(harness.run(sample, for: 9 * minute).stall == nil)
        #expect(harness.run(sample, for: minute).stall != nil)
    }

    // 6
    @Test func newPhaseResetsTheClock() throws {
        var harness = Harness(preferences: try withBackups())
        let first = copying(bytes: 100, phaseStart: Date(timeIntervalSince1970: 1_796_666_400))
        harness.observe(first)
        harness.run(first, for: 50 * minute)
        let restarted = copying(bytes: 100, phaseStart: Date(timeIntervalSince1970: 1_796_669_400))
        // The first sample of the new phase starts its clock at zero.
        #expect(harness.run(restarted, for: 60 * minute).stall == nil)
        #expect(harness.run(restarted, for: minute).stall != nil)

        var other = Harness(preferences: try withBackups())
        other.observe(phase("Finishing"))
        other.run(phase("Finishing"), for: 50 * minute)
        #expect(other.run(phase("PreparingSourceVolumes"), for: 60 * minute).stall == nil)
        #expect(other.run(phase("PreparingSourceVolumes"), for: minute).stall?.kind == .preparing)
    }

    // 7
    @Test func thinningAndUnknownPhases() throws {
        var thinning = Harness(preferences: try withBackups())
        thinning.observe(phase("ThinningPostBackup"))
        #expect(thinning.run(phase("ThinningPostBackup"), for: 2 * hour + 59 * minute).stall == nil)
        #expect(thinning.run(phase("ThinningPostBackup"), for: minute).stall?.kind == .thinning)

        var unknown = Harness(preferences: try withBackups())
        unknown.observe(phase("SomeNewPhase"))
        #expect(unknown.run(phase("SomeNewPhase"), for: 6 * hour - minute).stall == nil)
        #expect(unknown.run(phase("SomeNewPhase"), for: minute).stall?.kind == .unknown)
    }

    @Test func stallClearsWhenTheBackupStops() throws {
        var harness = Harness(preferences: try withBackups())
        harness.observe(copying(bytes: 100))
        #expect(harness.run(copying(bytes: 100), for: hour).stall != nil)
        #expect(harness.run(copying(bytes: 101), for: minute).stall == nil)
        #expect(harness.run(copying(bytes: 101), for: hour).stall != nil)
        harness.now += minute
        #expect(harness.observe(idle).stall == nil)
    }

    // 8
    @Test func findingTheDiskForFifteenMinutesMeansUnreachable() throws {
        var harness = Harness(preferences: try withBackups())
        let start = harness.now
        harness.observe(phase("FindingBackupVol"))
        #expect(harness.run(phase("FindingBackupVol"), for: 14 * minute).unreachable.isEmpty)
        let findings = harness.run(phase("FindingBackupVol"), for: minute)
        #expect(findings.unreachable == [Fixtures.disk1: start])
        #expect(findings.stall == nil)

        #expect(harness.run(phase("MountingDiskImage"), for: minute).unreachable.isEmpty)
    }

    @Test func unreachableStaysAfterTheSessionEnds() throws {
        var harness = Harness(preferences: try withBackups())
        harness.observe(phase("Starting"))
        harness.run(phase("FindingBackupVol"), for: 15 * minute)
        #expect(harness.run(idle, for: minute).unreachable[Fixtures.disk1] != nil)
        harness.run(phase("Copying"), for: minute)
        #expect(harness.findings.unreachable.isEmpty)
    }

    // 9
    @Test func repeatedReachOnlySessionsMeanUnreachable() throws {
        var harness = Harness(preferences: try withBackups())
        let firstEnd = harness.now + 2 * minute
        harness.observe(phase("Starting"))
        harness.run(phase("FindingBackupVol"), for: minute)
        harness.run(idle, for: minute)
        #expect(harness.findings.unreachable.isEmpty)

        harness.run(idle, for: 58 * minute)
        harness.run(phase("Starting"), for: minute)
        harness.run(phase("FindingBackupVol"), for: minute)
        #expect(harness.run(idle, for: minute).unreachable == [Fixtures.disk1: firstEnd])

        harness.preferences = try Fixtures.preferences(
            lastDestinationID: Fixtures.disk1,
            destinations: [Fixtures.destination(Fixtures.disk1, snapshots: [harness.now])]
        )
        #expect(harness.run(idle, for: minute).unreachable.isEmpty)
    }

    @Test func sessionsThatGiveUpWhileStoppingMeanUnreachable() throws {
        var harness = Harness(preferences: try withBackups())
        harness.observe(phase("Starting"))
        harness.run(phase("FindingBackupVol"), for: minute)
        harness.run(phase("Stopping"), for: minute)
        harness.run(idle, for: minute)
        harness.run(idle, for: 58 * minute)
        harness.run(phase("Starting"), for: minute)
        harness.run(phase("MountingBackupVol"), for: minute)
        harness.run(phase("Stopping"), for: minute)
        #expect(harness.run(idle, for: minute).unreachable.keys.contains(Fixtures.disk1))
    }

    @Test func preparingBeforeTheDiskSearchIsNotProofOfReach() throws {
        var harness = Harness(preferences: try withBackups())
        harness.observe(phase("PreparingSourceVolumes"))
        #expect(harness.run(phase("FindingBackupVol"), for: 16 * minute).unreachable.keys.contains(Fixtures.disk1))
    }

    @Test func reachOnlySessionsCloserThanAnHourDontCount() throws {
        var harness = Harness(preferences: try withBackups())
        for _ in 0..<3 {
            harness.run(phase("FindingBackupVol"), for: minute)
            harness.run(idle, for: 10 * minute)
        }
        #expect(harness.findings.unreachable.isEmpty)
    }

    // 10
    @Test func attribution() throws {
        let unattributed = TMStatusSample(running: true, phase: "FindingBackupVol")
        let single = try Fixtures.preferences(destinations: [Fixtures.destination(Fixtures.disk1)])
        #expect(BackupActivityMonitor.attribute(sample: unattributed, preferences: single) == Fixtures.disk1)

        let two = try Fixtures.preferences(destinations: [
            Fixtures.destination(Fixtures.disk1),
            Fixtures.destination(Fixtures.disk2)
        ])
        #expect(BackupActivityMonitor.attribute(sample: unattributed, preferences: two) == nil)

        let last = try Fixtures.preferences(lastDestinationID: Fixtures.disk2, destinations: [
            Fixtures.destination(Fixtures.disk1),
            Fixtures.destination(Fixtures.disk2)
        ])
        #expect(BackupActivityMonitor.attribute(sample: unattributed, preferences: last) == Fixtures.disk2)

        let own = TMStatusSample(running: true, destinationID: Fixtures.disk1)
        #expect(BackupActivityMonitor.attribute(sample: own, preferences: last) == Fixtures.disk1)
    }

    // 11
    @Test func wontFitWithRealNumbers() throws {
        var harness = Harness(preferences: try Fixtures.preferences("prefs-quota-share.plist"))
        let sample = try Fixtures.status("status-copying-wont-fit.txt")
        harness.preferencesReadAt = harness.now - minute
        harness.observe(sample)
        harness.now += 30
        harness.preferencesReadAt = harness.now
        harness.run(sample, for: 30, step: 30)
        #expect(harness.findings.wontFit.isEmpty)
        harness.run(sample, for: minute)
        #expect(harness.findings.wontFit.isEmpty)
        let record = harness.run(sample, for: minute).wontFit[Fixtures.disk1]
        #expect(record?.needed == Fixtures.realTotalBytes - Fixtures.realCopiedBytes)
        #expect(record?.available == Fixtures.realAvailableBytes)
        let recordedAt = harness.now

        // Sticky after the backup stops.
        #expect(harness.run(idle, for: minute).wontFit[Fixtures.disk1] != nil)

        // A newer backup clears it.
        harness.preferences = try Fixtures.preferences(
            lastDestinationID: Fixtures.disk1,
            destinations: [Fixtures.destination(
                Fixtures.disk1,
                available: Fixtures.realAvailableBytes,
                used: 1_317_501_792_256,
                snapshots: [recordedAt + minute]
            )]
        )
        #expect(harness.run(idle, for: minute).wontFit.isEmpty)
    }

    @Test func wontFitIgnoresSettingsFromBeforeTheCopy() throws {
        var harness = Harness(preferences: try Fixtures.preferences("prefs-quota-share.plist"))
        let sample = try Fixtures.status("status-copying-wont-fit.txt")
        harness.preferencesReadAt = harness.now - 1
        harness.observe(sample)
        #expect(harness.run(sample, for: 10 * minute).wontFit.isEmpty)
    }

    @Test func wontFitStaysQuietOnAHealthyFullDisk() throws {
        var harness = Harness(preferences: try Fixtures.preferences("prefs-healthy-full.plist"))
        let sample = TMStatusSample(
            running: true,
            phase: "Copying",
            destinationID: Fixtures.disk2,
            bytes: 0,
            totalBytes: 30_000_000_000
        )
        harness.observe(sample)
        harness.preferencesReadAt = harness.now + 1
        #expect(harness.run(sample, for: 10 * minute).wontFit.isEmpty)
    }

    @Test func wontFitNeedsMoreThanAGigabyteOverTheFreeSpace() throws {
        let needed: Int64 = 600_000_000_000
        func run(available: Int64) throws -> BackupActivityFindings {
            var harness = Harness(preferences: try Fixtures.preferences(
                lastDestinationID: Fixtures.disk1,
                destinations: [Fixtures.destination(
                    Fixtures.disk1,
                    available: available,
                    used: 100_000_000_000,
                    snapshots: [Date(timeIntervalSince1970: 1_790_000_000)]
                )]
            ))
            let sample = copying(bytes: 0, total: needed)
            harness.observe(sample)
            harness.preferencesReadAt = harness.now + 1
            return harness.run(sample, for: 10 * minute)
        }
        #expect(try run(available: needed - 1_000_000_000).wontFit.isEmpty)
        #expect(try run(available: needed - 1_000_000_001).wontFit[Fixtures.disk1] != nil)
    }

    @Test func wontFitClearsWhenALaterCopyFits() throws {
        var harness = Harness(preferences: try Fixtures.preferences("prefs-quota-share.plist"))
        let sample = try Fixtures.status("status-copying-wont-fit.txt")
        harness.observe(sample)
        harness.preferencesReadAt = harness.now + 1
        #expect(harness.run(sample, for: 5 * minute).wontFit[Fixtures.disk1] != nil)
        harness.run(idle, for: minute)

        var smaller = sample
        smaller.dateOfStateChange = harness.now
        smaller.totalBytes = 10_000_000_000
        harness.run(smaller, for: minute)
        harness.preferencesReadAt = harness.now + 1
        #expect(harness.run(smaller, for: minute).wontFit.isEmpty)
    }

    // 12
    @Test func nilSampleDoesNotAdvanceTheClock() throws {
        var harness = Harness(preferences: try withBackups())
        let sample = copying(bytes: 100)
        harness.observe(sample)
        harness.run(sample, for: 50 * minute)
        #expect(harness.run(nil, for: 20 * minute).stall == nil)
        #expect(harness.run(sample, for: minute).stall == nil)
        #expect(harness.run(sample, for: 9 * minute).stall == nil)
        #expect(harness.run(sample, for: minute).stall != nil)
    }

    @Test func nilSampleKeepsFindings() throws {
        var harness = Harness(preferences: try withBackups())
        harness.observe(copying(bytes: 100))
        let stalled = harness.run(copying(bytes: 100), for: hour)
        #expect(stalled.stall != nil)
        #expect(harness.run(nil, for: minute) == stalled)
    }

    #if DEBUG
    @Test func timeScaleDividesThresholds() {
        let scaled = BackupActivityMonitor.Thresholds.standard.scaled(by: 60)
        #expect(scaled.findingChangesWithoutProgress == 3 * minute)
        #expect(scaled.reach == 15)
        #expect(scaled.maxCountedGap == BackupActivityMonitor.Thresholds.standard.maxCountedGap)
    }
    #endif
}
