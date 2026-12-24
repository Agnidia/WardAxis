//
//  SafariRulesStatusServiceProtocol.swift
//
//  Created on 23.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import WardAxisPolicy

/// What one read of the Safari extension's report found.
enum SafariRulesStatusReading: Sendable, Equatable {
    case notReported
    /// A report exists or may exist, and it cannot be used.
    case unreadable
    case reported(SafariRulesStatus)
}

/// Reads what the Safari extension last reported about its block rules (ADR 0044).
///
/// Trust boundary: TB2. Any App Group member can write the report, so a caller only shows it.
protocol SafariRulesStatusServiceProtocol: Sendable {
    func read() async -> SafariRulesStatusReading
    
    /// Whether the extension is on in Safari, asked from the system and not from the report, so a group
    /// member cannot forge it. `nil` when the system does not say.
    func isExtensionEnabled() async -> Bool?
}
