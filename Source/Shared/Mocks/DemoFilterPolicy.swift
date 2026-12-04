//
//  DemoFilterPolicy.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Foundation
import WardAxisCore
import WardAxisPolicy

/// An enforcing policy that drops every flow of `/usr/bin/curl`, to check the
/// content filter on a test Mac (docs/TEST-DEVICES.md). DEBUG only, and only when
/// the app is launched with ``launchArgument``; it never ships in Release.
enum DemoFilterPolicy {
    static let launchArgument = "-WardAxisDemoFilterPolicy"

    /// Revision 2, so it replaces the provider's audit baseline (ADR 0027 D2).
    static let policy = SecurityPolicy(
        identifier: "demo-deny-curl",
        revision: 2,
        mode: .enforce,
        defaultAction: .allow,
        rules: [
            PolicyRule(
                identifier: "deny-curl",
                priority: 100,
                enabled: true,
                audit: false,
                action: .deny,
                match: PolicyMatch(application: ApplicationMatcher(
                    signingIdentifier: "com.apple.curl",
                    teamIdentifier: nil,
                    isPlatformBinary: true
                ))
            )
        ]
    )

    /// Read from the process arguments, not `UserDefaults`, so a stored default never turns it on.
    static func document(arguments: [String] = ProcessInfo.processInfo.arguments) -> Data? {
        guard arguments.contains(launchArgument) else {
            return nil
        }
        do {
            return try SchemaCodec.encode(policy)
        } catch {
            // DEBUG only: a demo policy that no longer encodes must stop the run, not silently
            // leave the provider on its allow-all baseline.
            preconditionFailure("DemoFilterPolicy no longer encodes: \(error)")
        }
    }
}
#endif
