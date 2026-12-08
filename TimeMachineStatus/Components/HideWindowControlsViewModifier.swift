//
//  HideWindowControlsViewModifier.swift
//  TimeMachineStatus
//
//  Created by Lukas Pistrol on 02.10.24.
//        
//  Copyright © 2024 Lukas Pistrol. All rights reserved.
//        
//  See LICENSE.md for license information.
//  

import SwiftUI

private struct WindowControlsHider: NSViewRepresentable {
    let types: [NSWindow.ButtonType]

    func makeNSView(context: Context) -> WindowView {
        WindowView()
    }

    func updateNSView(_ view: WindowView, context: Context) {
        view.types = types
        view.hideControls()
    }

    final class WindowView: NSView {
        var types: [NSWindow.ButtonType] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            hideControls()
        }

        func hideControls() {
            for type in types {
                window?.standardWindowButton(type)?.isHidden = true
            }
        }
    }
}

extension View {
    func hideWindowControls(
        _ types: [NSWindow.ButtonType] = [
            .closeButton,
            .miniaturizeButton,
            .zoomButton
        ]
    ) -> some View {
        background(WindowControlsHider(types: types))
    }
}
