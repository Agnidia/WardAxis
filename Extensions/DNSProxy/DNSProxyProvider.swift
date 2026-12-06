//
//  DNSProxyProvider.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import NetworkExtension
import WardAxisDNS
import WardAxisTelemetry

/// A pass-through DNS proxy: each flow goes to the resolver it was addressed to.
///
/// Trust boundary: TB10, every DNS query on the Mac once the proxy runs. The provider
/// applies no policy, keeps no cache and chooses no upstream. Every message is parsed
/// with `WardAxisDNS`, and one that does not parse, or a response that does not answer
/// its query, is dropped. Fail closed: a flow that is not UDP or TCP, and a flow over
/// the cap, is accepted and then closed. Returning `false` would hand the decision back
/// to the system, so the provider closes the flow itself.
///
/// The log carries counters and the fixed name of a drop reason only: never a domain
/// name, an address, or a byte of a message.
final class DNSProxyProvider: NEDNSProxyProvider {
    private static let logger = Log(category: .dns)
    
    private let flows = DNSFlowRegistry(limit: DNSProxyLimits.maximumConcurrentFlows)
    private let budget = DNSExchangeBudget()
    private let statistics = DNSProxyStatistics()
    
    override func startProxy(options _: [String: Any]? = nil, completionHandler: @escaping (Error?) -> Void) {
        flows.open()
        Self.logger.info("DNS proxy started", privacy: .public)
        completionHandler(nil)
    }
    
    override func stopProxy(with _: NEProviderStopReason) async {
        flows.closeAll()
        Self.logger.info("DNS proxy stopped: \(statistics.summary)", privacy: .public)
    }
    
    override func handleNewFlow(_ flow: NEAppProxyFlow) -> Bool {
        switch flow {
        case let udp as NEAppProxyUDPFlow:
            admit(DNSUDPFlowRelay(flow: udp, statistics: statistics, budget: budget), refusing: udp)
        case let tcp as NEAppProxyTCPFlow:
            admit(DNSTCPFlowRelay(flow: tcp, statistics: statistics, budget: budget), refusing: tcp)
        default:
            refuse(flow)
        }
        return true
    }
    
    /// The provider retains the flow once it returns `true`, so every path ends with the
    /// flow either running or closed.
    private func admit(_ relay: some DNSFlowRelay, refusing flow: NEAppProxyFlow) {
        guard flows.admit({ await relay.run() }) else {
            refuse(flow)
            return
        }
        statistics.count(.flowsAccepted)
    }
    
    private func refuse(_ flow: NEAppProxyFlow) {
        statistics.count(.flowsRefused)
        let refusal = NSError(domain: NEAppProxyErrorDomain, code: NEAppProxyFlowError.refused.rawValue)
        flow.closeReadWithError(refusal)
        flow.closeWriteWithError(refusal)
    }
}
