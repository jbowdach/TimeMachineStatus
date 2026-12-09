//
//  StatusSample.swift
//  TimeMachineStatus
//
//  Created on 09.12.26.
//
//  Copyright © 2026 Lukas Pistrol. All rights reserved.
//
//  See LICENSE.md for license information.
//

import Foundation

/// The raw fields of one `tmutil status` reading that the backup alerts need.
///
/// Unlike `BackupState`, every field is optional, so an unexpected or partial
/// output still yields a sample instead of an error.
struct TMStatusSample: Equatable {
    var running: Bool
    var phase: String?
    var destinationID: UUID?
    var dateOfStateChange: Date?
    /// Top-level `Percent`. `-1` means unknown.
    var percent: Double?
    var changedItemCount: Int?
    var fractionDone: Double?
    /// `Progress.Percent` while copying. `-1` means unknown.
    var progressPercent: Double?
    var bytes: Int64?
    var files: Int64?
    var totalBytes: Int64?
    var totalFiles: Int64?

    init(
        running: Bool,
        phase: String? = nil,
        destinationID: UUID? = nil,
        dateOfStateChange: Date? = nil,
        percent: Double? = nil,
        changedItemCount: Int? = nil,
        fractionDone: Double? = nil,
        progressPercent: Double? = nil,
        bytes: Int64? = nil,
        files: Int64? = nil,
        totalBytes: Int64? = nil,
        totalFiles: Int64? = nil
    ) {
        self.running = running
        self.phase = phase
        self.destinationID = destinationID
        self.dateOfStateChange = dateOfStateChange
        self.percent = percent
        self.changedItemCount = changedItemCount
        self.fractionDone = fractionDone
        self.progressPercent = progressPercent
        self.bytes = bytes
        self.files = files
        self.totalBytes = totalBytes
        self.totalFiles = totalFiles
    }

    /// Parses `tmutil status` output: one heading line followed by an old-style property list.
    /// Returns nil when the output is not a property list or has no `Running` value.
    static func parse(_ data: Data) -> Self? {
        let text = String(decoding: data, as: UTF8.self)
        let body: Substring
        if text.drop(while: \.isWhitespace).hasPrefix("{") {
            body = Substring(text)
        } else if let newline = text.firstIndex(of: "\n") {
            body = text[text.index(after: newline)...]
        } else {
            return nil
        }

        guard let plistData = body.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil),
              let values = plist as? [String: Any],
              let running = string(values["Running"])
        else { return nil }

        let progress = values["Progress"] as? [String: Any] ?? [:]
        return Self(
            running: running == "1" || running.lowercased() == "true",
            phase: string(values["BackupPhase"]),
            destinationID: string(values["DestinationID"]).flatMap(UUID.init(uuidString:)),
            dateOfStateChange: string(values["DateOfStateChange"]).flatMap(dateFormatter.date(from:)),
            percent: double(values["Percent"]),
            changedItemCount: int64(values["ChangedItemCount"]).map { Int(clamping: $0) },
            fractionDone: double(values["FractionDone"]),
            progressPercent: double(progress["Percent"]),
            bytes: int64(progress["bytes"]),
            files: int64(progress["files"]),
            totalBytes: int64(progress["totalBytes"]),
            totalFiles: int64(progress["totalFiles"])
        )
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return formatter
    }()

    private static func string(_ value: Any?) -> String? {
        switch value {
        case let string as String: string
        case let number as NSNumber: number.stringValue
        default: nil
        }
    }

    private static func double(_ value: Any?) -> Double? {
        string(value).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    }

    private static func int64(_ value: Any?) -> Int64? {
        guard let text = string(value)?.trimmingCharacters(in: .whitespaces) else { return nil }
        if let integer = Int64(text) { return integer }
        guard let number = Double(text), number.isFinite else { return nil }
        return Int64(exactly: number.rounded(.towardZero))
    }
}
