//
//  TimeMachineStatusApp.swift
//  TimeMachineStatus
//
//  Created by Lukas Pistrol on 2023-11-10.
//
//  Copyright © 2023 Lukas Pistrol. All rights reserved.
//
//  See LICENSE.md for license information.
//  

import Logging
import LoggingOSLog
@_exported import SFSafeSymbols
import SwiftUI

@main
struct TimeMachineStatusApp: App {

    @AppStorage(StorageKeys.logLevel.id)
    private var logLevel: Logging.Logger.Level = StorageKeys.logLevel.default

    @Environment(\.openWindow) private var openWindow
    @StateObject private var launchItemProvider = LaunchItemProvider()
    @State private var autoCloseSetupOnCompletion = false

    @AppStorage(StorageKeys.notificationsEnabled.id)
    private var notificationsEnabled = StorageKeys.notificationsEnabled.default

    @AppStorage(StorageKeys.setupSkippedSteps.id)
    private var setupSkippedSteps = StorageKeys.setupSkippedSteps.default

    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        LoggingSystem.bootstrap { [logLevel] id in
            var mpx = MultiplexLogHandler([
                LoggingOSLog(label: id)
            ])
            #if DEBUG
            mpx.logLevel = .trace
            #else
            mpx.logLevel = logLevel
            #endif
            return mpx
        }
    }

    var body: some Scene {
        initializeScene
        settingsScene
    }

    private var initializeScene: some Scene {
        WindowGroup("setup_title", id: "setup", for: Bool.self) { _ in
            InitializeView(
                utility: appDelegate.utility,
                notifier: appDelegate.notifier,
                launchItemProvider: launchItemProvider,
                autoCloseOnCompletion: autoCloseSetupOnCompletion
            )
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commandsRemoved()
        .defaultSize(width: 420, height: 300)
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .onChange(of: appDelegate.setupRequest) {
            showSetup(autoCloseOnCompletion: false)
        }
        .onChange(of: appDelegate.utility.didReadPreferences, initial: true) {
            guard appDelegate.utility.didReadPreferences, !isPreview else { return }
            Task {
                launchItemProvider.refresh()
                await appDelegate.notifier.refreshAuthorization()
                if appDelegate.setupRequest == 0,
                   SetupStep.shouldShow(missing: missingSteps, skipped: SetupStep.decodeSkipped(setupSkippedSteps)) {
                    showSetup(autoCloseOnCompletion: true)
                }
            }
        }
        .onChange(of: missingSteps, initial: true) {
            let skipped = SetupStep.decodeSkipped(setupSkippedSteps)
            let pruned = SetupStep.pruned(skipped: skipped, missing: missingSteps)
            if pruned != skipped { setupSkippedSteps = SetupStep.encodeSkipped(pruned) }
        }
    }

    private var missingSteps: Set<SetupStep> {
        SetupStep.missing(
            canRead: appDelegate.utility.canReadPreferences,
            alertsOn: notificationsEnabled,
            availability: appDelegate.notifier.availability,
            loginEnabled: launchItemProvider.launchAtLogin
        )
    }

    private func showSetup(autoCloseOnCompletion: Bool) {
        autoCloseSetupOnCompletion = autoCloseOnCompletion
        openWindow(id: "setup", value: true)
        NSApp.activate()
    }

    private var settingsScene: some Scene {
        Settings {
            SettingsView(
                updater: appDelegate.updaterController.updater,
                utility: appDelegate.utility,
                notifier: appDelegate.notifier,
                launchItemProvider: launchItemProvider
            )
        }
    }
}
