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
    /// The raw fields of the latest `tmutil status` reading, or nil when it could not be read.
    var statusSample: TMStatusSample? { get }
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
    var statusSample: TMStatusSample?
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
        statusSample: TMStatusSample? = nil,
        preferences: Preferences? = nil,
        lastUpdated: Date? = nil,
        error: UserfacingError? = nil,
        canReadPreferences: Bool = true
    ) {
        self.status = status
        self.statusSample = statusSample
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
    @ObservationIgnored private(set) var statusSample: TMStatusSample?
    var preferences: Preferences?
    var lastUpdated: Date?
    var error: UserfacingError? { preferencesError ?? statusError }
    private var preferencesError: UserfacingError?
    private var statusError: UserfacingError?
    private(set) var canReadPreferences = false
    private(set) var didReadPreferences = false

    private var lastRead: Date?
    private var isPolling = false
    private var needsImmediatePoll = false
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
        guard !isPolling else {
            if force { needsImmediatePoll = true }
            return
        }
        schedulePoll(after: force ? 0 : isIdle ? 15 : 2)
    }

    private func schedulePoll(after interval: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                await self?.poll()
            }
        }
    }

    private func poll() async {
        guard !isPolling else { return }
        isPolling = true
        let wasRunning = status.running
        await updateStatus()
        isPolling = false
        let pollImmediately = needsImmediatePoll
        needsImmediatePoll = false
        start(force: pollImmediately)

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

    private func updateStatus() async {
        let output: Data
        do {
            output = try await Self.readCommand(Constants.Commands.tmutilExecutable, arguments: ["status"])
        } catch {
            statusSample = nil
            log.error("Error updating status: \(error)")
            statusError = .debugError(error: error)
            return
        }

        // The alerts read the raw sample, so they keep working when the state classes can't decode it.
        statusSample = TMStatusSample.parse(output)
        do {
            status = try BackupState.getState(from: output)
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
                try await Self.readCommand(
                    Constants.Commands.defaultsExecutable,
                    arguments: Constants.Commands.exportPreferences
                )
            } directRead: {
                try Data(contentsOf: Constants.URLs.timeMachinePreferencesPlist)
            } logFailure: { source, error in
                // Keep preference contents out of diagnostics.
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

extension TMUtilityImpl {
    enum CommandError: Error {
        case timedOut
        case failed(status: Int32)
    }

    nonisolated static func readCommand(_ executable: URL, arguments: [String]) async throws -> Data {
        try await Task.detached(priority: .utility) {
            let process = Process()
            let output = Pipe()
            process.executableURL = executable
            process.arguments = arguments
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()

            let timeout = DispatchWorkItem {
                // Run the executable directly so stopping it also closes its output pipe.
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
            defer { timeout.cancel() }
            let data: Data
            do {
                data = try output.fileHandleForReading.readToEnd() ?? Data()
            } catch {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
                throw error
            }
            process.waitUntilExit()
            if process.terminationReason == .uncaughtSignal, process.terminationStatus == SIGKILL {
                throw CommandError.timedOut
            }
            guard process.terminationStatus == 0 else {
                throw CommandError.failed(status: process.terminationStatus)
            }
            return data
        }.value
    }
}
