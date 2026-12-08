//
//  SetupStep.swift
//  TimeMachineStatus
//
//  Created by Jason Bowdach on 07.12.26.
//
//  Copyright © 2026 Lukas Pistrol. All rights reserved.
//
//  See LICENSE.md for license information.
//

enum SetupStep: String, CaseIterable {
    case access
    case notifications
    case login

    static func missing(
        canRead: Bool,
        alertsOn: Bool,
        availability: BackupNotificationAvailability,
        loginEnabled: Bool
    ) -> Set<Self> {
        var missing: Set<Self> = []
        if !canRead { missing.insert(.access) }
        if !alertsOn || availability != .available { missing.insert(.notifications) }
        if !loginEnabled { missing.insert(.login) }
        return missing
    }

    static func shouldShow(missing: Set<Self>, skipped: Set<Self>) -> Bool {
        !missing.isSubset(of: skipped)
    }

    static func pruned(skipped: Set<Self>, missing: Set<Self>) -> Set<Self> {
        skipped.intersection(missing)
    }

    static func decodeSkipped(_ value: String) -> Set<Self> {
        Set(value.split(separator: ",").compactMap { Self(rawValue: String($0)) })
    }

    static func encodeSkipped(_ steps: Set<Self>) -> String {
        allCases.filter { steps.contains($0) }.map(\.rawValue).joined(separator: ",")
    }
}
