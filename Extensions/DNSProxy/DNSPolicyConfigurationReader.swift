//
//  DNSPolicyConfigurationReader.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import NetworkExtension
import Synchronization
import WardAxisDNS
import WardAxisDNSPolicy
import WardAxisPolicy

/// Reads the policy the app saved in its own DNS proxy configuration, as a typed
/// ``ProviderPolicyDocument``, so the untyped configuration dictionary never leaves this scope.
///
/// Trust boundary: TB2. The provider loads its own manager, since `NEDNSProxyProvider` has no
/// `protocolConfiguration`. The document still passes the bounded decode and validation in
/// ``ProviderPolicyLoader``; this type adds no trust.
///
/// `loadFromPreferences` can post `NEDNSProxyConfigurationDidChange` (ADR 0033 D6), so every
/// read runs inside a ``DNSOwnReadWindow``. One reader belongs to one provider instance.
final class DNSPolicyConfigurationReader: Sendable {
    /// Bounds the read, so a preferences call that never returns cannot hold `startProxy`
    /// open; a read past it counts as unreadable and fails closed.
    static let loadTimeout: Duration = .seconds(5)
    
    private let window = Mutex(DNSOwnReadWindow())
    
    /// `nil` when the configuration could not be read: an error, no answer within
    /// ``loadTimeout``, or no saved configuration at all. The caller fails closed.
    func read() async -> ProviderPolicyDocument? {
        window.withLock { $0.begin() }
        defer { window.withLock { $0.end(at: .now) } }
        do {
            try await withDeadline(Self.loadTimeout) {
                try await NEDNSProxyManager.shared().loadFromPreferences()
            }
        } catch {
            return nil
        }
        guard let provider = NEDNSProxyManager.shared().providerProtocol else {
            return nil
        }
        return ProviderPolicyDocument(providerConfiguration: provider.providerConfiguration)
    }
    
    /// Whether a change notification now came from elsewhere and so needs a reload.
    func isExternalChange() -> Bool {
        window.withLock { $0.shouldDeliver(at: .now) }
    }
}
