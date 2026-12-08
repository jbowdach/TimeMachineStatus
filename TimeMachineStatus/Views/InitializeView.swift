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
    var autoCloseOnCompletion = false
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

    private var nextStep: SetupStep? {
        SetupStep.allCases.first { missingSteps.contains($0) && ($0 != .access || showsAccess) }
    }

    private var accessDenied: Bool {
        if case .preferencesFilePermissionNotGranted = utility.error { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 4) {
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
            Form {
                Section {
                    if showsAccess {
                        row(
                            .access,
                            title: "setup_access_title",
                            hint: "setup_access_hint",
                            denied: accessDenied,
                            button: "button_grant_access",
                            buttonBelow: true
                        ) { showPicker = true }
                    }
                    notificationsRow
                    loginRow
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 16) {
                Text("setup_footer")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if missingSteps.isEmpty {
                    Button("setup_done", action: close)
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("setup_skip") {
                        setupSkippedSteps = SetupStep.encodeSkipped(missingSteps)
                        close()
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 20)
        .padding(.horizontal, 8)
        .frame(width: 420)
        .onAppear { if !isPreview { NSApp.activate() } }
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
        .task(id: autoCloseOnCompletion && missingSteps.isEmpty) {
            guard autoCloseOnCompletion, missingSteps.isEmpty, !isPreview else { return }
            do {
                try await Task.sleep(for: .seconds(1))
                try Task.checkCancellation()
                close()
            } catch {
                // The window closed, a step became incomplete, or setup was opened from the menu.
            }
        }
        .preferencesFileImporter($showPicker) { utility.start(force: true) }
        .hideWindowControls()
    }

    private var notificationsRow: some View {
        let denied = notifier.availability == .needsSettings
        return row(
            .notifications,
            title: "setup_alerts_title",
            hint: denied ? "setup_alerts_denied" : "setup_alerts_hint",
            denied: denied,
            button: denied ? "settings_button_notification_settings" : "button_turn_on",
            buttonBelow: denied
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
            .login,
            title: "setup_login_title",
            hint: requiresApproval ? "setup_login_approval" : "setup_login_hint",
            button: requiresApproval ? "setup_open_login_items" : "button_turn_on",
            buttonBelow: requiresApproval
        ) {
            if requiresApproval {
                launchItemProvider.openLoginItemsSettings()
            } else {
                launchItemProvider.setLaunchAtLogin(true)
            }
        }
    }

    @ViewBuilder
    private func row(
        _ step: SetupStep,
        title: LocalizedStringKey,
        hint: LocalizedStringKey,
        denied: Bool = false,
        button: LocalizedStringKey,
        buttonBelow: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let status: StepStatus = missingSteps.contains(step) ? (denied ? .denied : .pending) : .done
        let summary = HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemSymbol: status.symbol)
                .foregroundStyle(status.color)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(status.label))

        let control = Button(button, action: action)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(Text("\(Text(button)) — \(Text(title))"))

        if status == .done {
            summary.frame(maxWidth: .infinity, alignment: .leading)
        } else if buttonBelow {
            VStack(alignment: .leading, spacing: 8) {
                summary
                styleAction(control, prominent: step == nextStep)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else {
            HStack(spacing: 10) {
                summary
                Spacer(minLength: 0)
                styleAction(control, prominent: step == nextStep)
            }
        }
    }

    @ViewBuilder
    private func styleAction(_ button: some View, prominent: Bool) -> some View {
        if prominent {
            button
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        } else {
            button
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
        }
    }

    private enum StepStatus {
        case pending, done, denied

        var symbol: SFSymbol {
            switch self {
            case .pending: .circle
            case .done: .checkmarkCircleFill
            case .denied: .xmarkCircleFill
            }
        }

        var color: Color {
            switch self {
            case .pending: .secondary
            case .done: .green
            case .denied: .red
            }
        }

        var label: LocalizedStringKey {
            switch self {
            case .pending: "setup_status_pending"
            case .done: "setup_status_done"
            case .denied: "setup_status_denied"
            }
        }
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
