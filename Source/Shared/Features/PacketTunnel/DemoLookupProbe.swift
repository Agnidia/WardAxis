//
//  DemoLookupProbe.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG && (os(iOS) || os(tvOS))
import Darwin
import SwiftUI

/// Looks up two fixed names through the system resolver and shows the outcome on the DNS
/// Protection tab, so the device check can see what the tunnel answers on a device without
/// Safari, such as an Apple TV (docs/TEST-DEVICES.md, ADR 0039). DEBUG only, and only with
/// ``DemoFilterPolicy/lookupProbeLaunchArgument``.
///
/// The names are constants, never input, and no result is logged. The app's own lookups go through
/// the tunnel like any other app's, because the tunnel matches every domain.
enum DemoLookupProbe {
    /// What one lookup ended in. Only the class leaves the probe: no address is kept.
    enum Outcome: Equatable, Sendable {
        case resolves
        /// NXDOMAIN or no address: what a blocked name gets from the tunnel.
        case notFound
        /// Any other resolver error, such as the SERVFAIL of a tunnel with no upstream.
        case failed
        case timedOut
        
        /// Fixed English text: the check reads it, and the probe never ships.
        var text: String {
            switch self {
            case .resolves: "Resolves"
            case .notFound: "Not found"
            case .failed: "Failed"
            case .timedOut: "Timed out"
            }
        }
    }
    
    struct Target: Identifiable, Sendable {
        let id: String
        let host: String
    }
    
    /// The denied name first, then one the policy allows.
    static let targets = [
        Target(id: "packetTunnel.probe.blocked", host: DemoFilterPolicy.probeBlockedHost),
        Target(id: "packetTunnel.probe.allowed", host: "example.com")
    ]
    
    static var isEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains(DemoFilterPolicy.lookupProbeLaunchArgument)
    }
    
    /// A lookup the resolver does not finish in time reads as timed out; the blocking call
    /// itself runs on to the resolver's own timeout on a background queue.
    static func lookUp(_ host: String, timeout: Duration = .seconds(8)) async -> Outcome {
        await withTaskGroup(of: Outcome.self) { group in
            group.addTask { await resolve(host) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return .timedOut
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            return first
        }
    }
    
    private static func resolve(_ host: String) async -> Outcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo()
                hints.ai_family = AF_UNSPEC
                hints.ai_socktype = SOCK_STREAM
                var result: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo(host, nil, &hints, &result)
                if let result {
                    freeaddrinfo(result)
                }
                continuation.resume(returning: outcome(of: status))
            }
        }
    }
    
    static func outcome(of status: Int32) -> Outcome {
        switch status {
        case 0: .resolves
        case EAI_NONAME: .notFound
        default: .failed
        }
    }
}

/// The probe's rows. Looks the names up again every few seconds while the tab is on screen, so
/// the check needs no control to press, which matters on tvOS.
@MainActor
struct DemoLookupProbeSection: View {
    @State private var outcomes: [String: DemoLookupProbe.Outcome] = [:]
    
    var body: some View {
        Section {
            ForEach(DemoLookupProbe.targets) { target in
                LabeledContent {
                    Text(verbatim: outcomes[target.id]?.text ?? "Checking")
                } label: {
                    Text(verbatim: target.host)
                }
                .accessibilityIdentifier(target.id)
            }
        } header: {
            Text(verbatim: "Lookup check (DEBUG)")
        }
        .task {
            while !Task.isCancelled {
                for target in DemoLookupProbe.targets {
                    outcomes[target.id] = await DemoLookupProbe.lookUp(target.host)
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}
#endif
