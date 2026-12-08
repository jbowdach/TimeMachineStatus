//
//  InitializeView.swift
//  TimeMachineStatus
//
//  Created by Lukas Pistrol on 02.10.24.
//        
//  Copyright © 2024 Lukas Pistrol. All rights reserved.
//        
//  See LICENSE.md for license information.
//  

import SwiftUI

struct InitializeView: View {
    @Environment(\.dismissWindow) private var dismissWindow

    @AppStorage(StorageKeys.notificationsEnabled.id)
    private var notificationsEnabled = StorageKeys.notificationsEnabled.default

    @AppStorage(StorageKeys.setupSkippedSteps.id)
    private var setupSkippedSteps = StorageKeys.setupSkippedSteps.default

    let utility: any TMUtility
    let notifier: any NotificationProvider
    @ObservedObject var launchItemProvider: LaunchItemProvider
    @State private var showPicker = false

    private var missingSteps: Set<SetupStep> {
        SetupStep.missing(
            canRead: utility.canReadPreferences,
            alertsOn: notificationsEnabled,
            availability: notifier.availability,
            loginEnabled: launchItemProvider.launchAtLogin
        )
    }

    private var showsAccess: Bool {
        utility.didReadPreferences && missingSteps.contains(.access)
    }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Image(.icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 64, height: 64)
                Text("setup_title")
                    .font(.title2.bold())
                Text(showsAccess ? "setup_intro_with_access" : "setup_intro")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            VStack(spacing: 8) {
                if showsAccess {
                    row(
                        "setup_access_title",
                        hint: "setup_access_hint",
                        done: false,
                        button: "button_grant_access"
                    ) { showPicker = true }
                }
                notificationsRow
                loginRow
            }
            Text("setup_footer")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(missingSteps.isEmpty ? "setup_done" : "setup_skip") {
                setupSkippedSteps = SetupStep.encodeSkipped(missingSteps)
                close()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(20)
        .frame(width: 420)
        .backgroundVisualEffect(.hudWindow)
        .onAppear { if !isPreview { NSApp.activate() } }
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
        .task(id: missingSteps) {
            guard missingSteps.isEmpty, !isPreview else { return }
            do {
                try await Task.sleep(for: .seconds(1))
                close()
            } catch is CancellationError {
                // A step became incomplete or the window closed.
            } catch {
                return
            }
        }
        .preferencesFileImporter($showPicker) { utility.start(force: true) }
        .hideWindowControls()
    }

    private var notificationsRow: some View {
        let denied = notifier.availability == .needsSettings
        return row(
            "setup_alerts_title",
            hint: denied ? "setup_alerts_denied" : "setup_alerts_hint",
            done: !missingSteps.contains(.notifications),
            button: denied ? "settings_button_notification_settings" : "button_turn_on"
        ) {
            notificationsEnabled = true
            if denied {
                NSWorkspace.shared.open(Constants.URLs.notificationSettings)
            } else {
                Task { await notifier.requestAuthorization() }
            }
        }
    }

    private var loginRow: some View {
        let requiresApproval = launchItemProvider.requiresApproval
        return row(
            "setup_login_title",
            hint: requiresApproval ? "setup_login_approval" : "setup_login_hint",
            done: !missingSteps.contains(.login),
            button: requiresApproval ? "setup_open_login_items" : "button_turn_on"
        ) {
            if requiresApproval {
                launchItemProvider.openLoginItemsSettings()
            } else {
                launchItemProvider.setLaunchAtLogin(true)
            }
        }
    }

    private func row(
        _ title: LocalizedStringKey,
        hint: LocalizedStringKey,
        done: Bool,
        button: LocalizedStringKey,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            done.image
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(button, action: action)
                .disabled(done)
        }
        .padding(10)
        .card(.background.secondary)
    }

    private func refresh() async {
        launchItemProvider.refresh()
        await notifier.refreshAuthorization()
    }

    private func close() {
        dismissWindow(id: "setup", value: true)
    }
}

#Preview("All Missing") {
    InitializeView(
        utility: TMUtilityMock(canReadPreferences: false),
        notifier: NotificationProviderMock(availability: .needsPermission),
        launchItemProvider: LaunchItemProvider()
    )
}

#Preview("Partly Done") {
    InitializeView(
        utility: TMUtilityMock(),
        notifier: NotificationProviderMock(),
        launchItemProvider: LaunchItemProvider()
    )
}

#Preview("Notifications Denied") {
    InitializeView(
        utility: TMUtilityMock(),
        notifier: NotificationProviderMock(availability: .needsSettings),
        launchItemProvider: LaunchItemProvider()
    )
}
