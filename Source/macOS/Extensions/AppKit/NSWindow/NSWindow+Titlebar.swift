//
//  NSWindow+Titlebar.swift
//
//  Created on 03.01.2025.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if os(macOS)

import AppKit

/// Appearance helpers for macOS windows.
public extension NSWindow {    
    /// Hides the top shadow by removing the titlebar container view, found by its
    /// `NSTitlebarContainerView` class name suffix.
    func hideTopShadow() {
        let titlebarContainerViewName = "NSTitlebarContainerView"
        
        guard let titlebarContainerView = contentView?.superview?.subviews.first(where: { $0.className.hasSuffix(titlebarContainerViewName) }) else {
            return
        }
        
        titlebarContainerView.removeFromSuperview()
    }
    
    /// Hides the title bar. The title text is hidden and the bar is transparent with a clear
    /// background. The window keeps its shadow for depth.
    func hideTitleBar() {
        titleVisibility = .hidden
        
        titlebarAppearsTransparent = true
        
        backgroundColor = .clear
        
        hasShadow = true
    }
}

#endif
