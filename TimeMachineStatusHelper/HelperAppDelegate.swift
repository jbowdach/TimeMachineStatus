//
//  HelperAppDelegate.swift
//  TimeMachineStatus
//
//  Created by Lukas Pistrol on 13.11.23.
//        
//  Copyright © 2023 Lukas Pistrol. All rights reserved.
//        
//  See LICENSE.md for license information.
//  

import Cocoa

class HelperAppDelegate: NSObject, NSApplicationDelegate {

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        // The helper is embedded in the main app's Contents/Library/LoginItems.
        let url = Bundle.main.bundleURL.deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .resolvingSymlinksInPath()
        guard Bundle(url: url)?.bundleIdentifier == Constants.BundleIds.main else { return }
        let isRunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleURL?.resolvingSymlinksInPath() == url
        }
        guard !isRunning else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }
}
