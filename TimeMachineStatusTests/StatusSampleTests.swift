//
//  StatusSampleTests.swift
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

struct StatusSampleTests {
    @Test func idle() throws {
        let sample = try Fixtures.status("status-idle.txt")
        #expect(sample == TMStatusSample(running: false, percent: -1))
    }

    @Test func findingChangesWithoutCounters() throws {
        let sample = try Fixtures.status("status-findingchanges-no-counters.txt")
        #expect(sample.running)
        #expect(sample.phase == "FindingChanges")
        #expect(sample.destinationID == Fixtures.disk1)
        #expect(sample.dateOfStateChange == Date(timeIntervalSince1970: 1_796_666_400))
        #expect(sample.percent == -1)
        #expect(sample.changedItemCount == nil)
        #expect(sample.fractionDone == nil)
        #expect(sample.bytes == nil)
    }

    @Test func findingChangesWithCounters() throws {
        let sample = try Fixtures.status("status-findingchanges-counters.txt")
        #expect(sample.changedItemCount == 5_120)
        #expect(sample.fractionDone == 0.42)
    }

    @Test func copyingReadsProgressAsInt64() throws {
        let sample = try Fixtures.status("status-copying-wont-fit.txt")
        #expect(sample.phase == "Copying")
        #expect(sample.progressPercent == 0.000_1)
        #expect(sample.bytes == Fixtures.realCopiedBytes)
        #expect(sample.files == 12)
        #expect(sample.totalBytes == Fixtures.realTotalBytes)
        #expect(sample.totalFiles == 2_400_000)
    }

    @Test func missingDestinationID() throws {
        let sample = try Fixtures.status("status-findingbackupvol-no-destination.txt")
        #expect(sample.running)
        #expect(sample.phase == "FindingBackupVol")
        #expect(sample.destinationID == nil)
    }

    @Test func garbageIsNil() throws {
        #expect(TMStatusSample.parse(try Fixtures.data("status-garbage.txt")) == nil)
        #expect(TMStatusSample.parse(Data()) == nil)
        #expect(TMStatusSample.parse(Data("Backup session status:\n{ Percent = 1; }".utf8)) == nil)
    }

    @Test func outputWithoutHeading() {
        let sample = TMStatusSample.parse(Data("{ Running = 1; BackupPhase = Copying; }".utf8))
        #expect(sample?.running == true)
        #expect(sample?.phase == "Copying")
    }

    @Test(arguments: [
        "status-findingchanges-no-counters.txt",
        "status-findingchanges-counters.txt",
        "status-copying-wont-fit.txt",
        "status-idle.txt"
    ])
    func backupStateDecodes(fixture: String) throws {
        // Regression: the menu showed an error card for FindingChanges without counters.
        let state = try BackupState.getState(from: Fixtures.data(fixture))
        #expect(!(state is BackupState.Unknown))
    }
}
