//
//  DNSProxyPolicyClient.swift
//
//  Created on 07.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
import WardAxisFilter
import WardAxisPolicy

/// Calls `apply` on the DNSProxy extension's Mach service (ADR 0033 D6b).
///
/// Off macOS every call fails with ``DNSProxyPolicyError/unsupportedPlatform``.
/// Inert until called: the service name and the peer requirement are resolved on each call, from
/// the bundle and the app's own signature, so nothing reads a signature at container build.
final class DNSProxyPolicyClient: DNSProxyPolicyClientProtocol {
    /// How long a call waits for the extension before it reports it as unavailable.
    static let defaultTimeout: Duration = .seconds(2)
    
    private let bundle: Bundle
    private let timeout: Duration
    
    init(bundle: Bundle, timeout: Duration = DNSProxyPolicyClient.defaultTimeout) {
        self.bundle = bundle
        self.timeout = timeout
    }
    
    func apply(_ document: Data?) async throws(DNSProxyPolicyError) -> DNSPolicyApplyOutcome {
        let payload = document ?? Data()
        // Defence in depth: `DNSProxyConfigurationService` owns the size bound and refuses first. This check
        // runs before anything is resolved or dialled, so no caller can make the app send what the provider must refuse.
        guard payload.count <= SchemaLimits.maximumDocumentSize else {
            throw .documentTooLarge
        }
#if os(macOS)
        guard let endpoint = ProviderChannelClient.endpoint(in: bundle, component: .dnsProxy) else {
            throw .invalidConfiguration
        }
        let code: Int = try await ProviderChannelClient.call(
            to: endpoint,
            component: .dnsProxy,
            interface: (any DNSProxyChannelXPC).self,
            remote: (any DNSProxyChannelXPC).self,
            failure: DNSProxyPolicyError.self,
            timeout: timeout
        ) { remote, reply in
            remote.apply(document: payload, reply: reply)
        }
        // A code the app does not know is the peer's fault, never a success.
        guard let outcome = DNSPolicyApplyOutcome(rawValue: code) else {
            throw .invalidReply
        }
        return outcome
#else
        throw .unsupportedPlatform
#endif
    }
}
