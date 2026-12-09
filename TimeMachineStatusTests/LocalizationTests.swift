//
//  LocalizationTests.swift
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

private let newKeys = [
    "notification_backup_stalled_title",
    "notification_backup_stalled_body_%@_%@",
    "notification_disk_unreachable_title",
    "notification_disk_unreachable_body_%@_%@",
    "notification_wont_fit_title",
    "notification_wont_fit_body_%@_%@_%@"
]

private let languages = ["en", "de", "it"]

private func placeholderCount(_ text: String) -> Int {
    let pattern = #/%(\d+\$)?@/#
    return text.matches(of: pattern).count
}

struct LocalizationTests {
    /// The string catalog source, read next to this file so the check doesn't depend on the build output.
    private func catalog() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("TimeMachineStatus/Localizable.xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return try #require(json?["strings"] as? [String: Any])
    }

    @Test(arguments: newKeys)
    func translated(key: String) throws {
        let entry = try #require(try catalog()[key] as? [String: Any])
        let localizations = try #require(entry["localizations"] as? [String: Any])
        for language in languages {
            let unit = try #require(
                (localizations[language] as? [String: Any])?["stringUnit"] as? [String: Any],
                "\(key) has no \(language)"
            )
            #expect(unit["state"] as? String == "translated", "\(key) \(language)")
            let value = try #require(unit["value"] as? String)
            #expect(!value.isEmpty)
            #expect(placeholderCount(value) == placeholderCount(key), "\(key) \(language)")
        }
    }

    @Test(arguments: languages)
    func compiledIntoBundle(language: String) throws {
        let bundle = try Fixtures.localizedBundle(language)
        for key in newKeys {
            let value = bundle.localizedString(forKey: key, value: nil, table: nil)
            #expect(value != key, "\(key) missing in \(language)")
        }
    }
}
