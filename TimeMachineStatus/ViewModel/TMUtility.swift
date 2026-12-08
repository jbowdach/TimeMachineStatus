//
//  TMUtility.swift
//  TimeMachineStatus
//
//  Created by Lukas Pistrol on 2023-11-10.
//
//  Copyright © 2023 Lukas Pistrol. All rights reserved.
//
//  See LICENSE.md for license information.
//  

import Foundation
import Logging
import ShellOut

@MainActor
protocol TMUtility {
    var status: BackupState._State { get set }
    var preferences: Preferences? { get set }
    var lastUpdated: Date? { get set }
    var canReadPreferences: Bool { get }
    var didReadPreferences: Bool { get }
    var error: UserfacingError? { get }
    var hasFailedBackup: Bool { get }

    var isIdle: Bool { get }

    func start(force: Bool)
    func startBackup(id: UUID?)
    func stopBackup()
    func launchTimeMachine()
}

extension TMUtility {
    func startBackup() {
        startBackup(id: nil)
    }
}

@MainActor
@Observable
class TMUtilityMock: TMUtility {
    var status: BackupState._State = BackupState.None()
    var preferences: Preferences?
    var lastUpdated: Date?
    var error: UserfacingError?
    var canReadPreferences: Bool { _canReadPreferences }
    var didReadPreferences: Bool { true }
    var hasFailedBackup: Bool { false }

    private var _canReadPreferences: Bool

    var isIdle: Bool { !status.running }

    init(
        status: BackupState._State = BackupState.None(),
        preferences: Preferences? = nil,
        lastUpdated: Date? = nil,
        error: UserfacingError? = nil,
        canReadPreferences: Bool = true
    ) {
        self.status = status
        self.preferences = preferences
        self.lastUpdated = lastUpdated
        self.error = error
        self._canReadPreferences = canReadPreferences
    }

    func start(force: Bool = false) {}

    func startBackup(id: UUID? = nil) {}

    func stopBackup() {}

    func launchTimeMachine() {}
}

@MainActor
@Observable
class TMUtilityImpl: TMUtility {
    var status: BackupState._State = BackupState.None()
    var preferences: Preferences?
    var lastUpdated: Date?
    var error: UserfacingError? { preferencesError ?? statusError }
    private var preferencesError: UserfacingError?
    private var statusError: UserfacingError?
    private(set) var canReadPreferences = false
    private(set) var didReadPreferences = false

    private var lastRead: Date?
    private var isReadingPreferences = false
    private var needsPreferencesRead = false

    let log = Logger(label: "\(Bundle.identifier).TMUtility")

    var isIdle: Bool { !status.running }

    private var timer: Timer?

    @ObservationIgnored var notifier: (any NotificationProvider)?

    var hasFailedBackup: Bool {
        guard let preferences else { return false }
        guard preferences.lastDestinationID != nil else { return false }
        return (preferences.destinations ?? []).contains { $0.lastBackupFailed }
    }

    init() {
        start(force: true)
    }

    deinit {
        Task { [weak self] in
            guard let timer = await self?.timer else { return }
            timer.invalidate()
        }
    }

    func start(force: Bool = false) {
        if force { needsPreferencesRead = true }
        schedulePoll(after: force ? 0 : isIdle ? 15 : 2)
    }

    private func schedulePoll(after interval: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.poll()
            }
        }
    }

    private func poll() {
        let wasRunning = status.running
        updateStatus()
        start()

        needsPreferencesRead = shouldReadPreferences(
            lastRead: lastRead,
            now: .now,
            force: needsPreferencesRead,
            wasRunning: wasRunning,
            isRunning: status.running
        )
        if needsPreferencesRead, !isReadingPreferences {
            needsPreferencesRead = false
            lastRead = .now
            isReadingPreferences = true
            Task {
                await readPreferences()
                isReadingPreferences = false
                notifier?.check(utility: self)
            }
        } else if didReadPreferences {
            notifier?.check(utility: self)
        }
    }

    private func updateStatus() {
        do {
            status = try BackupState.getState()
            statusError = nil
            log.trace("Got state: \(status.statusString)")
        } catch {
            log.error("Error updating status: \(error)")
            statusError = .debugError(error: error)
        }
    }

    private func readPreferences() async {
        defer { didReadPreferences = true }
        do {
            preferences = try await Preferences.read {
                try await Task.detached {
                    try Self.exportPreferences()
                }.value
            } directRead: {
                try Data(contentsOf: Constants.URLs.timeMachinePreferencesPlist)
            } logFailure: { source, error in
                // ShellOut errors can contain the plist, including private paths and volume names.
                log.error("Error reading preferences via \(source) (code \((error as NSError).code))")
            }
            lastUpdated = .now
            canReadPreferences = true
            preferencesError = nil
        } catch {
            canReadPreferences = false
            preferencesError = .preferencesReadFailure(error)
        }
    }

    nonisolated private static func exportPreferences() throws -> Data {
        let process = Process()
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
        defer { timeout.cancel() }
        // Replace the shell so the timeout signals defaults itself.
        return try Data(shellOut(to: "exec " + Constants.Commands.exportPreferences, process: process).utf8)
    }

    func startBackup(id: UUID? = nil) {
        do {
            if let id {
                log.info("Starting backup with id: \(id)")
                let result = try shellOut(to: Constants.Commands.startBackup(id: id))
                log.trace("Started backup: \(result)")
            } else {
                log.info("Starting backup")
                let result = try shellOut(to: Constants.Commands.startBackup())
                log.trace("Started backup: \(result)")
            }
            start(force: true)
        } catch {
            log.error("Error starting backup: \(error)")
        }
    }

    func stopBackup() {
        do {
            log.info("Stopping backup")
            let result = try shellOut(to: Constants.Commands.stopBackup)
            log.trace("Stopped backup: \(result)")
            start(force: true)
        } catch {
            log.error("Error stopping backup: \(error)")
        }
    }

    func launchTimeMachine() {
        do {
            log.info("Launching time machine")
            let result = try shellOut(to: Constants.Commands.launchTimeMachine)
            log.trace("Launched time machine: \(result)")
        } catch {
            log.error("Error launching time machine: \(error)")
        }
    }
}
