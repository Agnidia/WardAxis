//
//  SafariRulesNotifierProtocol.swift
//
//  Created on 22.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// Tells the Safari extension that the shared policy may have changed (ADR 0043 D1).
///
/// Trust boundary: TB6. The message carries no rules and no policy, so it can only start a check; the
/// extension decides from the App Group what to install.
protocol SafariRulesNotifierProtocol: Sendable {
    /// Best effort: a message that is not delivered costs at most one period of the extension's own
    /// check, so the call never fails.
    func requestRulesCheck() async
}
