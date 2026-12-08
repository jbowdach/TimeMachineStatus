//
//  LaunchItemProvider.swift
//  TimeMachineStatus
//
//  Created by Lukas Pistrol on 13.11.23.
//        
//  Copyright © 2023 Lukas Pistrol. All rights reserved.
//        
//  See LICENSE.md for license information.
//  

import Foundation
import Logging
import ServiceManagement

@MainActor
class LaunchItemProvider: ObservableObject {
    private let log = Logger(label: "\(Constants.BundleIds.main).LaunchItemProvider")
    private let launchItem = SMAppService.loginItem(identifier: Constants.BundleIds.helper)

    @Published private(set) var launchAtLogin = false
    @Published private(set) var requiresApproval = false

    init() {
        refresh()
    }

    func refresh() {
        guard !isPreview else { return }
        let status = launchItem.status
        launchAtLogin = status == .enabled
        requiresApproval = status == .requiresApproval
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard !isPreview else { return }
        do {
            if enabled {
                try launchItem.register()
            } else {
                try launchItem.unregister()
            }
        } catch {
            log.error("Could not change the login item: \(error)")
        }
        refresh()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
