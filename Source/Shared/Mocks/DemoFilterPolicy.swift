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

/// An enforcing policy that drops every flow of `/usr/bin/curl` and answers every lookup
/// of ``blockedHost`` with NXDOMAIN, to check the content filter and the DNS proxy on a
/// test Mac (docs/TEST-DEVICES.md). DEBUG only, and only when the app is launched with
/// ``launchArgument``; it never ships in Release.
enum DemoFilterPolicy {
    static let launchArgument = "-WardAxisDemoFilterPolicy"
    
    /// A name under the reserved `.test` TLD (RFC 6761), so no real name is blocked.
    static let blockedHost = "blocked.wardaxis.test"
    
    /// Revision 3, so it replaces the provider's audit baseline (ADR 0027 D2) and the
    /// revision-2 document that an earlier build saved.
    static let policy = SecurityPolicy(
        identifier: "demo-deny-curl",
        revision: 3,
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
            ),
            PolicyRule(
                identifier: "deny-blocked-host",
                priority: 100,
                enabled: true,
                audit: false,
                action: .deny,
                match: PolicyMatch(destinationHosts: [blockedHost])
            )
        ]
    )
    
    /// Saves a document that the provider must refuse, so every flow is denied and the
    /// diagnostics screen shows a failed provider. Wins over ``launchArgument``.
    static let refusedLaunchArgument = "-WardAxisDemoRefusedFilterPolicy"
    
    /// Well-formed JSON with a schema version that no build reads, so the decode refuses it.
    static let refusedDocument = Data(#"{"schema":"wardaxis.security-policy","schemaVersion":999,"body":{}}"#.utf8)
    
    /// Read from the process arguments, not `UserDefaults`, so a stored default never turns it on.
    static func document(arguments: [String] = ProcessInfo.processInfo.arguments) -> Data? {
        if arguments.contains(refusedLaunchArgument) {
            return refusedDocument
        }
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
