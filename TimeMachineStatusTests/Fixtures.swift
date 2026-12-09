//
//  Fixtures.swift
//  TimeMachineStatusTests
//
//  Created on 09.12.26.
//
//  Copyright © 2026 Lukas Pistrol. All rights reserved.
//
//  See LICENSE.md for license information.
//

import Foundation

final class FixtureToken {}

struct FixtureError: Error, CustomStringConvertible {
    let description: String
}

/// Scrubbed test data: synthetic destination IDs, "Backup Disk" and an `.invalid` share URL.
enum Fixtures {
    static let bundle = Bundle(for: FixtureToken.self)

    static let disk1 = UUID(uuid: (
        0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11
    ))
    static let disk2 = UUID(uuid: (
        0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22
    ))

    /// Real-case numbers: the size of the backup and the free space Time Machine reported.
    static let realTotalBytes: Int64 = 1_761_614_233_600
    static let realCopiedBytes: Int64 = 1_048_576
    static let realAvailableBytes: Int64 = 488_875_739_689

    static func data(_ name: String) throws -> Data {
        guard let url = bundle.url(forResource: name, withExtension: nil, subdirectory: "Fixtures") else {
            throw FixtureError(description: "Missing fixture \(name)")
        }
        return try Data(contentsOf: url)
    }

    static func status(_ name: String) throws -> TMStatusSample {
        guard let sample = TMStatusSample.parse(try data(name)) else {
            throw FixtureError(description: "Fixture \(name) did not parse")
        }
        return sample
    }

    static func preferences(_ name: String) throws -> Preferences {
        try PropertyListDecoder().decode(Preferences.self, from: data(name))
    }

    /// Builds settings like `defaults export` returns them.
    static func preferences(
        lastDestinationID: UUID? = nil,
        destinations: [[String: Any]]
    ) throws -> Preferences {
        var root: [String: Any] = [
            "AutoBackup": true,
            "AutoBackupInterval": 3_600,
            "PreferencesVersion": 4,
            "Destinations": destinations
        ]
        if let lastDestinationID {
            root["LastDestinationID"] = lastDestinationID.uuidString
        }
        let data = try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
        return try PropertyListDecoder().decode(Preferences.self, from: data)
    }

    static func destination(
        _ id: UUID,
        available: Int64? = nil,
        used: Int64? = nil,
        snapshots: [Date] = [],
        attempts: [Date] = []
    ) -> [String: Any] {
        var destination: [String: Any] = [
            "DestinationID": id.uuidString,
            "LastKnownVolumeName": "Backup Disk",
            "SnapshotDates": snapshots,
            "AttemptDates": attempts
        ]
        if let available { destination["BytesAvailable"] = available }
        if let used { destination["BytesUsed"] = used }
        return destination
    }

    /// The English strings compiled into the test bundle, independent of the system language.
    static func localizedBundle(_ language: String) throws -> Bundle {
        guard let path = bundle.path(forResource: language, ofType: "lproj"),
              let localized = Bundle(path: path)
        else { throw FixtureError(description: "Missing \(language).lproj") }
        return localized
    }
}
