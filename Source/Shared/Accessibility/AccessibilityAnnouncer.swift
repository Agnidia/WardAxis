//
//  AccessibilityAnnouncer.swift
//
//  Created on 30.01.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if canImport(UIKit)
import UIKit
#endif

#if os(macOS)
import AppKit
#endif

/// Posts VoiceOver announcements for dynamic content and status changes.
@MainActor
enum AccessibilityAnnouncer {
    /// Posts an announcement while VoiceOver runs. `delay` lets it land after a view transition.
    static func announce(_ message: String, delay: Duration = .zero) {
        guard isVoiceOverRunning else { return }
        
        Task {
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            postAnnouncement(message)
        }
    }
    
    /// Posts a screen-change announcement and optionally focuses `element`. Use it when the content
    /// changes significantly, such as a new screen or modal.
    static func screenChanged(to element: Any? = nil) {
        guard isVoiceOverRunning else { return }
#if canImport(UIKit)
        UIAccessibility.post(notification: .screenChanged, argument: element)
#elseif os(macOS)
        if let element {
            NSAccessibility.post(element: element as Any, notification: .focusedUIElementChanged)
        }
#endif
    }
    
    /// Posts a layout-change announcement and optionally focuses `element`. Use it when the layout
    /// changes but the content stays similar, such as a section appearing or a list updating.
    static func layoutChanged(focusOn element: Any? = nil) {
        guard isVoiceOverRunning else { return }
#if canImport(UIKit)
        UIAccessibility.post(notification: .layoutChanged, argument: element)
#elseif os(macOS)
        if let element {
            NSAccessibility.post(element: element as Any, notification: .layoutChanged)
        }
#endif
    }
    
    /// Announces an error message with appropriate urgency.
    ///
    /// - Parameter message: The error message to announce.
    static func announceError(_ message: String) {
        guard isVoiceOverRunning else { return }
        
        postAnnouncement(String(localized: "Error: \(message)"))
    }
    
    /// High priority on macOS, so the announcement interrupts what VoiceOver is reading.
    private static func postAnnouncement(_ message: String) {
#if canImport(UIKit)
        UIAccessibility.post(notification: .announcement, argument: message)
#elseif os(macOS)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: message,
            .priority: NSAccessibilityPriorityLevel.high
        ])
#endif
    }
    
    /// Checks if VoiceOver is currently running.
    static var isVoiceOverRunning: Bool {
#if canImport(UIKit)
        UIAccessibility.isVoiceOverRunning
#elseif os(macOS)
        NSWorkspace.shared.isVoiceOverEnabled
#else
        false
#endif
    }
}
