//
//  DemoDecisionEventSource.swift
//
//  Created on 29.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Foundation
import WardAxisCore
import WardAxisPolicy

/// Decisions from a demo policy run through the real engine, so each explanation is one
/// the engine built. Every event is `.synthetic`; hosts and addresses are documentation ranges.
actor DemoDecisionEventSource: SecurityEventSourceProtocol {
    private var delivered = false
    
    /// Delivers the demo set once, as a provider drains its buffer.
    func nextBatch(maximumCount: Int) -> [SecurityEvent] {
        guard !delivered else {
            return []
        }
        delivered = true
        return Array(Self.events().prefix(max(0, maximumCount)))
    }
    
    /// A fixed start, so the demo rows show the same times on every run.
    static let demoEpoch = Date(timeIntervalSince1970: 1_796_000_000)
    
    static func events(start: Date = demoEpoch) -> [SecurityEvent] {
        let enforcing = store(mode: .enforce, revision: 12)
        let auditing = store(mode: .audit, revision: 3)
        let samples: [(PolicySnapshotStore, Sample)] = [
            (enforcing, Sample(host: "tracker.example.net", address: "192.0.2.66", port: 443, transport: .tcp)),
            (enforcing, Sample(host: "www.example.org", address: "198.51.100.7", port: 443, transport: .tcp)),
            (enforcing, Sample(host: "api.example.com", address: "203.0.113.9", port: 8443, transport: .tcp)),
            (enforcing, Sample(host: nil, address: "2001:db8::53", port: 53, transport: .udp)),
            (auditing, Sample(host: "ads.example.net", address: "192.0.2.80", port: 443, transport: .tcp)),
            (PolicySnapshotStore(), Sample(host: "www.example.org", address: "198.51.100.7", port: 443, transport: .tcp))
        ]
        return samples.enumerated().map { index, entry in
            let (store, sample) = entry
            let verdict = store.decide(sample.flow)
            return SecurityEvent(
                identifier: demoIdentifier(index + 1),
                occurredAt: start.addingTimeInterval(TimeInterval(index * 60)),
                provenance: .synthetic,
                kind: .flowDecision,
                application: nil,
                flow: verdict.flowSummary(remoteHost: sample.host ?? sample.address, remotePort: sample.port, transport: sample.transport),
                policy: nil
            )
        }
    }
    
    /// Stable per index, so previews and tests see the same identifiers on every run.
    private static func demoIdentifier(_ number: Int) -> UUID {
        let digits = String(number)
        let node = String(repeating: "0", count: max(0, 12 - digits.count)) + digits
        guard let identifier = UUID(uuidString: "00000000-0000-4000-8000-\(node)") else {
            preconditionFailure("A demo index of at most 12 digits always forms a valid UUID")
        }
        return identifier
    }
    
    private struct Sample {
        let host: String?
        let address: String
        let port: Int
        let transport: TransportProtocol
        
        /// The DNS sample has no host name, as an IP-only flow reports none.
        var flow: PolicyFlow {
            PolicyFlow(
                host: host.map { .known(FlowHost(normalizing: $0)) } ?? .unknown,
                address: .known(FlowAddress(reported: address)),
                transport: .known(transport),
                port: .known(FlowPort(UInt16(port)))
            )
        }
    }
    
    private static func store(mode: PolicyMode, revision: Int64) -> PolicySnapshotStore {
        let store = PolicySnapshotStore()
        let rules = [
            PolicyRule(identifier: "block-tracker", priority: 500, enabled: true, audit: false, action: .deny, match: PolicyMatch(destinationHosts: ["tracker.example.net"])),
            PolicyRule(identifier: "block-ads", priority: 400, enabled: true, audit: false, action: .deny, match: PolicyMatch(destinationHosts: ["*.example.net"])),
            PolicyRule(identifier: "allow-web", priority: 100, enabled: true, audit: false, action: .allow, match: PolicyMatch(transport: .tcp, destinationPorts: [PortRange(first: 443, last: 443)]))
        ]
        // A fixed, valid demo policy; a refusal leaves the store empty, which the demo shows as no policy.
        _ = try? store.publish(SecurityPolicy(identifier: "demo-policy", revision: revision, mode: mode, defaultAction: .deny, rules: rules))
        return store
    }
}
#endif
