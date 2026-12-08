//
//  AppDelegate.swift
//  TimeMachineStatus
//
//  Created by Lukas Pistrol on 2023-11-10.
//
//  Copyright © 2023 Lukas Pistrol. All rights reserved.
//
//  See LICENSE.md for license information.
//

import Combine
import Sparkle
import SwiftUI
import UserNotifications

var isPreview: Bool {
    return ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
}

class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    @Published private(set) var setupRequest = 0

    private func requestSetup() {
        popover.performClose(nil)
        setupRequest += 1
    }


    var statusItem: NSStatusItem?
    var hostingView: NSHostingView<StatusBarItem>?

    private lazy var popover: NSPopover = {
        let menuView = MenuView(utility: utility, updater: updaterController.updater) { [weak self] in
            self?.requestSetup()
        }
        let popover = NSPopover()
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: menuView)
        popover.animates = false
        popover.behavior = .semitransient
        popover.setValue(true, forKeyPath: "shouldHideAnchor") // hide arrow
        return popover
    }()

    private lazy var detachedWindowController: DetachedWindowController = {
        let menuView = MenuView(utility: utility, updater: updaterController.updater) { [weak self] in
            self?.requestSetup()
        }
        let windowController = DetachedWindowController(
            window: .init(contentViewController: NSHostingController(
                rootView: menuView
            ))
        )
        return windowController
    }()

    @MainActor let utility: TMUtilityImpl = .init()
    @MainActor let notifier: NotificationProviderImpl = .init()

    var updaterController: SPUStandardUpdaterController!

    override init() {
        super.init()
        self.updaterController = .init(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: self
        )
    }

    private var sizePassthrough = PassthroughSubject<CGSize, Never>()
    private var sizeCancellable: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // dont launch an extra instance of the menu bar item when in Xcode SwiftUI Preview
        if !isPreview {
            notifier.openAppSettings = { [weak self] in self?.openSettings() ?? false }
            UNUserNotificationCenter.current().delegate = notifier
            utility.notifier = notifier
            setupStatusItem()
        }

        // subscribe to size changes of the menu bar item
        sizeCancellable = sizePassthrough.sink { [weak self] size in
            guard let self else { return }
            let frame = NSRect(origin: .zero, size: .init(width: size.width, height: 24))
            self.hostingView?.frame = frame
            self.statusItem?.button?.frame = frame
        }

        // dismiss the popover when mouse clicks anywhere outside the app
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.popover.performClose(event)
        }
    }

    private func openSettings() -> Bool {
        // Use the Settings command installed by SwiftUI for the app's Settings scene.
        NSApp.activate()
        let settings = NSApp.mainMenu?.items.first?.submenu?.items.first {
            $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command
        }
        guard let settings, let action = settings.action else { return false }
        return NSApp.sendAction(action, to: settings.target, from: settings)
    }

    private func setupStatusItem() {
        let itemView = StatusBarItem(sizePassthrough: sizePassthrough, utility: utility)
        let hostingView = NSHostingView(rootView: itemView)
        hostingView.frame = .init(x: 0, y: 0, width: 80, height: 24)
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.frame = hostingView.frame
        statusItem.button?.addSubview(hostingView)

        self.statusItem = statusItem
        self.hostingView = hostingView

        self.statusItem?.button?.target = self
        self.statusItem?.button?.action = #selector(openPopover)
    }

    @MainActor @objc
    private func openPopover(_ sender: NSButton) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            utility.start(force: true)
            if let detachedWindow = detachedWindowController.window, detachedWindow.isVisible {
                detachedWindow.orderFrontRegardless()
            } else {
                popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
                // fixes popover not being fully visible on the right side of the screen
                if let popoverFrame = popover.contentViewController?.view.window?.frame,
                   let screenFrame = popover.contentViewController?.view.window?.screen?.frame,
                   (popoverFrame.origin.x + Constants.Sizes.popoverWidth + 25) > screenFrame.width {
                    popover.contentViewController?.view.window?.setFrameOrigin(
                        NSPoint(x: screenFrame.width - Constants.Sizes.popoverWidth - 25, y: popoverFrame.origin.y)
                    )
                }
                popover.contentViewController?.view.window?.becomeKey()
            }
        }
    }
}

// MARK: - Sparkle

extension AppDelegate: SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool {
        return true
    }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        return true
    }
}

// MARK: - PopoverDelegate

extension AppDelegate: NSPopoverDelegate {
    func popoverShouldDetach(_ popover: NSPopover) -> Bool {
        return true
    }

    func detachableWindow(for popover: NSPopover) -> NSWindow? {
        return detachedWindowController.window
    }
}

class DetachedWindowController: NSWindowController {
    init(window: NSWindow) {
        super.init(window: window)

        window.styleMask = [
            .closable,
            .titled,
            .fullSizeContentView
        ]
        window.titlebarAppearsTransparent = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
