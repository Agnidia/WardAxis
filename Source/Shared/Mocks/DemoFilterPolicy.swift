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
    
    /// With ``launchArgument``, sends every DNS query to ``upstreamResolver`` instead of the
    /// resolver the application addressed.
    static let upstreamResolverLaunchArgument = "-WardAxisDemoUpstreamResolver"
    
    /// A public resolver, so a test Mac can tell its answers from the system resolver's.
    static let upstreamResolver = DNSResolverEndpoint(address: "1.1.1.1", port: 53)
    
    /// Revision 3 replaces the audit baseline (ADR 0027 D2) and any earlier revision.
    static let policy = makePolicy(revision: 3, upstreamResolver: nil)
    
    /// Revision 4, one above ``policy``: a running provider applies only a newer revision and
    /// reports an equal one as unchanged, so the resolver takes effect without a restart. The
    /// way back to ``policy`` (revision 3) is refused as a replay until the provider restarts.
    static let policyWithUpstreamResolver = makePolicy(revision: 4, upstreamResolver: upstreamResolver)
    
    private static func makePolicy(revision: Int64, upstreamResolver: DNSResolverEndpoint?) -> SecurityPolicy {
        SecurityPolicy(
            identifier: "demo-deny-curl",
            revision: revision,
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
            ],
            dnsResolvers: upstreamResolver.map { [$0] }
        )
    }
    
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
        let chosen = arguments.contains(upstreamResolverLaunchArgument) ? policyWithUpstreamResolver : policy
        do {
            return try SchemaCodec.encode(chosen)
        } catch {
            // DEBUG only: a demo policy that no longer encodes must stop the run, not silently
            // leave the provider on its allow-all baseline.
            preconditionFailure("DemoFilterPolicy no longer encodes: \(error)")
        }
    }
}
#endif
