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
    
    /// With ``launchArgument``, lists ``unreachableResolver`` then ``upstreamResolver``, so each
    /// query fails over after one try. Wins over ``upstreamResolverLaunchArgument``.
    static let failoverResolverLaunchArgument = "-WardAxisDemoFailoverResolver"
    
    /// With ``launchArgument``, lists only ``unreachableResolver``, so each query ends in SERVFAIL.
    /// Wins over ``failoverResolverLaunchArgument``.
    static let unreachableResolverLaunchArgument = "-WardAxisDemoUnreachableResolver"
    
    /// An address in TEST-NET-1 (RFC 5737): valid for a policy, and no host answers there.
    static let unreachableResolver = DNSResolverEndpoint(address: "192.0.2.1", port: 53)
    
    /// Revision 5: the unreachable resolver first, then ``upstreamResolver``.
    static let policyWithFailoverResolver = makePolicy(revision: 5, resolvers: [unreachableResolver, upstreamResolver])
    
    /// Revision 6: only the unreachable resolver.
    static let policyWithUnreachableResolver = makePolicy(revision: 6, resolvers: [unreachableResolver])
    
    /// With ``launchArgument``, saves ``policyWithProbeBlock`` and shows the lookup probe of the
    /// DNS Protection tab (``DemoLookupProbe``). Wins over ``unreachableResolverLaunchArgument``.
    static let lookupProbeLaunchArgument = "-WardAxisDemoLookupProbe"
    
    /// A documentation name that resolves on the open internet (RFC 2606), so a check on a device
    /// tells a blocked lookup from a name that does not exist. ``blockedHost`` cannot do that:
    /// it is not found either way.
    static let probeBlockedHost = "example.net"
    
    /// Revision 7, above every other demo revision, so a provider that keeps its highest accepted
    /// revision (the packet tunnel) never refuses it as a replay after another demo policy. It has
    /// host rules only: the tunnel decides with an unknown application, to which the curl rule
    /// would apply, denying every lookup (ADR 0040 D3).
    static let policyWithProbeBlock = SecurityPolicy(
        identifier: "demo-deny-hosts",
        revision: 7,
        mode: .enforce,
        defaultAction: .allow,
        rules: [blockedHostRule(hosts: [blockedHost, probeBlockedHost])],
        dnsResolvers: nil
    )
    
    private static func makePolicy(revision: Int64, upstreamResolver: DNSResolverEndpoint?) -> SecurityPolicy {
        makePolicy(revision: revision, resolvers: upstreamResolver.map { [$0] })
    }
    
    private static func makePolicy(revision: Int64, resolvers: [DNSResolverEndpoint]?) -> SecurityPolicy {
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
                blockedHostRule(hosts: [blockedHost])
            ],
            dnsResolvers: resolvers
        )
    }
    
    private static func blockedHostRule(hosts: [String]) -> PolicyRule {
        PolicyRule(
            identifier: "deny-blocked-host",
            priority: 100,
            enabled: true,
            audit: false,
            action: .deny,
            match: PolicyMatch(destinationHosts: hosts)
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
        let chosen = if arguments.contains(lookupProbeLaunchArgument) {
            policyWithProbeBlock
        } else if arguments.contains(unreachableResolverLaunchArgument) {
            policyWithUnreachableResolver
        } else if arguments.contains(failoverResolverLaunchArgument) {
            policyWithFailoverResolver
        } else if arguments.contains(upstreamResolverLaunchArgument) {
            policyWithUpstreamResolver
        } else {
            policy
        }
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
