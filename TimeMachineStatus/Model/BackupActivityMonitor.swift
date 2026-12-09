//
//  BackupActivityMonitor.swift
//  TimeMachineStatus
//
//  Created on 09.12.26.
//
//  Copyright © 2026 Lukas Pistrol. All rights reserved.
//
//  See LICENSE.md for license information.
//

import Foundation

/// What the monitor concluded from the status samples seen so far.
struct BackupActivityFindings: Equatable {
    struct Stall: Equatable {
        let destinationID: UUID?
        let kind: BackupActivityMonitor.StallKind
        let quietFor: TimeInterval
    }

    struct WontFit: Equatable {
        let destinationID: UUID
        var needed: Int64
        var available: Int64
        /// When the condition was first recorded.
        let at: Date
    }

    var stall: Stall?
    /// Destinations Time Machine could not reach, with the time of the first failing evidence.
    /// The key is nil when the destination could not be attributed.
    var unreachable: [UUID?: Date] = [:]
    var wontFit: [UUID: WontFit] = [:]

    static let none = Self()
}

/// Watches the `tmutil status` samples of a backup session and decides whether it
/// is stuck, can't reach its disk, or won't fit.
///
/// Pure value type: the caller injects every sample, the settings and the clock.
/// It only counts time it actually observed, so sleep and suspended polling never
/// count toward a threshold. Its state lives in memory; after a relaunch the
/// clocks start again from zero.
struct BackupActivityMonitor {
    enum StallKind: String, Equatable {
        case preparing, mounting, findingChanges, copying, finishing, stopping, thinning, unknown
    }

    enum PhaseClass: Equatable {
        /// `Starting`, `FindingBackupVol` or `MountingBackupVol`: Time Machine is still looking for the disk.
        case reach
        /// `MountingDiskImage`: the disk was reached.
        case mounting
        case work(StallKind)
        case thinning
        case unknown

        init(phase: String?) {
            switch phase {
            case "Starting", "FindingBackupVol", "MountingBackupVol": self = .reach
            case "MountingDiskImage": self = .mounting
            case "PreparingSourceVolumes": self = .work(.preparing)
            case "FindingChanges": self = .work(.findingChanges)
            case "Copying": self = .work(.copying)
            case "Finishing": self = .work(.finishing)
            case "Stopping": self = .work(.stopping)
            case "ThinningPostBackup", "LazyThinning": self = .thinning
            default: self = .unknown
            }
        }

        var stallKind: StallKind? {
            switch self {
            case .reach: nil
            case .mounting: .mounting
            case .work(let kind): kind
            case .thinning: .thinning
            case .unknown: .unknown
            }
        }

        /// The phase shows that Time Machine reached the backup disk.
        /// `PreparingSourceVolumes` can come before the disk search, and `Stopping` also
        /// shows when Time Machine gives up, so neither proves the disk was reached.
        var isReachEvidence: Bool {
            switch self {
            case .mounting, .thinning: true
            case .work(let kind): kind != .preparing && kind != .stopping
            case .reach, .unknown: false
            }
        }
    }

    struct Thresholds: Equatable {
        var copyingWithProgress: TimeInterval = 60 * 60
        var copyingWithoutProgress: TimeInterval = 3 * 60 * 60
        var findingChangesWithProgress: TimeInterval = 90 * 60
        var findingChangesWithoutProgress: TimeInterval = 3 * 60 * 60
        /// Preparing, mounting, finishing and stopping.
        var shortPhase: TimeInterval = 60 * 60
        var thinning: TimeInterval = 3 * 60 * 60
        var unknownPhase: TimeInterval = 6 * 60 * 60
        /// A first backup gets this much longer before it counts as stuck.
        var firstBackupFactor: Double = 2
        /// Time spent in `Starting` or `FindingBackupVol` before the disk counts as unreachable.
        var reach: TimeInterval = 15 * 60
        var failedSessionCount = 2
        var failedSessionSpan: TimeInterval = 60 * 60
        var wontFitDebounce: TimeInterval = 120
        var wontFitMarginBytes: Int64 = 1_000_000_000
        /// Gaps between samples longer than this come from sleep or a failed read and are not counted.
        var maxCountedGap: TimeInterval = 300

        static let standard = Self()

        /// The standard thresholds, or in Debug builds the thresholds divided by
        /// `TMS_ALERT_TIME_SCALE` for manual testing (60 turns minutes into seconds).
        static var current: Self {
            #if DEBUG
            if let raw = ProcessInfo.processInfo.environment["TMS_ALERT_TIME_SCALE"],
               let scale = Double(raw), scale > 0 {
                return standard.scaled(by: scale)
            }
            #endif
            return standard
        }

        #if DEBUG
        func scaled(by scale: Double) -> Self {
            var scaled = self
            scaled.copyingWithProgress /= scale
            scaled.copyingWithoutProgress /= scale
            scaled.findingChangesWithProgress /= scale
            scaled.findingChangesWithoutProgress /= scale
            scaled.shortPhase /= scale
            scaled.thinning /= scale
            scaled.unknownPhase /= scale
            scaled.reach /= scale
            scaled.failedSessionSpan /= scale
            scaled.wontFitDebounce /= scale
            return scaled
        }
        #endif

        func stallThreshold(for phase: PhaseClass, hasProgressCounters: Bool) -> TimeInterval? {
            switch phase {
            case .reach: nil
            case .mounting: shortPhase
            case .work(.copying): hasProgressCounters ? copyingWithProgress : copyingWithoutProgress
            case .work(.findingChanges):
                hasProgressCounters ? findingChangesWithProgress : findingChangesWithoutProgress
            case .work: shortPhase
            case .thinning: thinning
            case .unknown: unknownPhase
            }
        }
    }

    private struct PhaseIdentity: Equatable {
        let phase: String?
        let destinationID: UUID?
        let dateOfStateChange: Date?
    }

    private struct PhaseState {
        let identity: PhaseIdentity
        let firstObservedAt: Date
        var counters: [Double?]
        var quietObserved: TimeInterval = 0
        var wontFitPendingSince: Date?
    }

    private struct Session {
        var destinationID: UUID?
        var reachedDisk = false
        var reachObserved: TimeInterval = 0
        var reachStartedAt: Date?
    }

    let thresholds: Thresholds
    private var lastSampleAt: Date?
    private var phase: PhaseState?
    private var session: Session?
    private var failedSessions: [UUID?: [Date]] = [:]
    private var findings = BackupActivityFindings.none

    init(thresholds: Thresholds = .current) {
        self.thresholds = thresholds
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    mutating func observe(
        sample: TMStatusSample?,
        preferences: Preferences?,
        preferencesReadAt: Date?,
        now: Date
    ) -> BackupActivityFindings {
        // A failed status read tells nothing: keep the state and the clocks as they are.
        guard let sample else { return findings }

        let gap = lastSampleAt.map { now.timeIntervalSince($0) } ?? 0
        let counted = gap > 0 && gap <= thresholds.maxCountedGap ? gap : 0
        lastSampleAt = now

        clearBySnapshots(preferences: preferences)

        guard sample.running else {
            if let ended = session, !ended.reachedDisk {
                recordFailedSession(destinationID: ended.destinationID, at: now)
            }
            session = nil
            phase = nil
            findings.stall = nil
            return findings
        }

        let destinationID = Self.attribute(sample: sample, preferences: preferences)
        let destination = destinationID.flatMap { id in preferences?.destinations?.first { $0.destinationID == id } }
        let continuesSession = session != nil
        var current = session ?? Session()
        if let destinationID { current.destinationID = destinationID }

        let phaseClass = PhaseClass(phase: sample.phase)
        let counters = Self.progressCounters(sample)
        let identity = PhaseIdentity(
            phase: sample.phase,
            destinationID: sample.destinationID,
            dateOfStateChange: sample.dateOfStateChange
        )
        var state: PhaseState
        if let previous = phase, previous.identity == identity {
            state = previous
            if state.counters != counters {
                state.counters = counters
                state.quietObserved = 0
            } else {
                state.quietObserved += counted
            }
        } else {
            state = PhaseState(identity: identity, firstObservedAt: now, counters: counters)
        }

        if phaseClass == .reach, !current.reachedDisk {
            if continuesSession { current.reachObserved += counted }
            if current.reachStartedAt == nil { current.reachStartedAt = now }
            if current.reachObserved >= thresholds.reach {
                let key = current.destinationID
                findings.unreachable[key] = findings.unreachable[key] ?? current.reachStartedAt ?? now
            }
        } else if phaseClass.isReachEvidence {
            current.reachedDisk = true
            markReachable(current.destinationID)
        }

        findings.stall = nil
        if let kind = phaseClass.stallKind,
           var threshold = thresholds.stallThreshold(
               for: phaseClass,
               hasProgressCounters: counters.contains { $0 != nil }
           ) {
            if let destination, destination.snapshotDates?.isEmpty ?? true {
                threshold *= thresholds.firstBackupFactor
            }
            if state.quietObserved >= threshold {
                findings.stall = .init(destinationID: current.destinationID, kind: kind, quietFor: state.quietObserved)
            }
        }

        if phaseClass == .work(.copying), let destinationID, let destination {
            evaluateWontFit(
                sample: sample,
                destinationID: destinationID,
                destination: destination,
                state: &state,
                preferencesReadAt: preferencesReadAt,
                now: now
            )
        }

        phase = state
        session = current
        return findings
    }

    /// The destination the sample belongs to: its own ID, then the last destination
    /// Time Machine used, then the only configured destination.
    static func attribute(sample: TMStatusSample, preferences: Preferences?) -> UUID? {
        if let id = sample.destinationID { return id }
        if let id = preferences?.lastDestinationID { return id }
        if let destinations = preferences?.destinations, destinations.count == 1 {
            return destinations[0].destinationID
        }
        return nil
    }

    /// The values that move while the phase makes progress. Any change resets the stall clock.
    private static func progressCounters(_ sample: TMStatusSample) -> [Double?] {
        let known: (Double?) -> Double? = { value in value.flatMap { $0 >= 0 ? $0 : nil } }
        switch sample.phase {
        case "Copying":
            return [
                sample.bytes.map(Double.init),
                sample.files.map(Double.init),
                known(sample.progressPercent),
                known(sample.percent)
            ]
        case "FindingChanges":
            return [sample.changedItemCount.map(Double.init), sample.fractionDone]
        default:
            return []
        }
    }

    // swiftlint:disable:next function_parameter_count
    private mutating func evaluateWontFit(
        sample: TMStatusSample,
        destinationID: UUID,
        destination: Destination,
        state: inout PhaseState,
        preferencesReadAt: Date?,
        now: Date
    ) {
        guard let total = sample.totalBytes, total > 0,
              let available = destination.bytesAvailable.map(Int64.init),
              // Settings read before this copy started still show the space from before the backup.
              let preferencesReadAt, preferencesReadAt > state.firstObservedAt
        else { return }

        let needed = max(0, total - (sample.bytes ?? 0))
        let capacity: Double? = destination.quotaGB.map { $0 * 1_000_000_000 }
            ?? destination.bytesUsed.map { Double($0) + Double(available) }
        let backups = destination.snapshotDates?.count ?? 0
        // A full disk with many backups is normal: Time Machine thins old ones to fit a small backup.
        let wontFit = needed > available + thresholds.wontFitMarginBytes
            && (backups <= 1 || capacity.map { Double(needed) > 0.5 * $0 } ?? false)

        guard wontFit else {
            state.wontFitPendingSince = nil
            if let record = findings.wontFit[destinationID], state.firstObservedAt > record.at {
                findings.wontFit.removeValue(forKey: destinationID)
            }
            return
        }

        guard let pendingSince = state.wontFitPendingSince else {
            state.wontFitPendingSince = now
            return
        }
        guard now.timeIntervalSince(pendingSince) >= thresholds.wontFitDebounce else { return }

        if var record = findings.wontFit[destinationID] {
            record.needed = needed
            record.available = available
            findings.wontFit[destinationID] = record
        } else {
            findings.wontFit[destinationID] = .init(
                destinationID: destinationID,
                needed: needed,
                available: available,
                at: now
            )
        }
    }

    private mutating func recordFailedSession(destinationID: UUID?, at date: Date) {
        var dates = failedSessions[destinationID, default: []]
        dates.append(date)
        failedSessions[destinationID] = dates
        if dates.count >= thresholds.failedSessionCount,
           let first = dates.first, let last = dates.last,
           last.timeIntervalSince(first) >= thresholds.failedSessionSpan {
            findings.unreachable[destinationID] = findings.unreachable[destinationID] ?? first
        }
    }

    private mutating func markReachable(_ destinationID: UUID?) {
        findings.unreachable.removeValue(forKey: destinationID)
        failedSessions.removeValue(forKey: destinationID)
        // An unattributed "can't reach" is about whichever disk Time Machine uses; reaching one clears it.
        findings.unreachable.removeValue(forKey: nil)
        failedSessions.removeValue(forKey: nil)
    }

    /// A backup that finished after the evidence shows the disk was reachable and had room.
    private mutating func clearBySnapshots(preferences: Preferences?) {
        guard let preferences else { return }
        func latestSnapshot(_ id: UUID?) -> Date? {
            guard let id else { return preferences.latestBackupDate }
            return preferences.destinations?.first { $0.destinationID == id }?.snapshotDates?.max()
        }

        for (id, since) in findings.unreachable {
            if let latest = latestSnapshot(id), latest > since {
                findings.unreachable.removeValue(forKey: id)
            }
        }
        for (id, dates) in failedSessions {
            guard let latest = latestSnapshot(id) else { continue }
            let remaining = dates.filter { $0 > latest }
            failedSessions[id] = remaining.isEmpty ? nil : remaining
        }
        for (id, record) in findings.wontFit {
            if let latest = latestSnapshot(id), latest > record.at {
                findings.wontFit.removeValue(forKey: id)
            }
        }
    }
}
