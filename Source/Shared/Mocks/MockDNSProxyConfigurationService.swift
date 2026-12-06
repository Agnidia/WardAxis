//
//  MockDNSProxyConfigurationService.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Foundation

/// Keeps the configuration in memory, as macOS keeps it across app launches; never calls the OS.
@MainActor
final class MockDNSProxyConfigurationService: DNSProxyConfigurationServiceProtocol {
    nonisolated static let providerIdentifier = "com.example.host.dnsproxy"
    
    /// What macOS has saved. Two view models over one mock model two launches of the app.
    var stored: DNSProxyConfigurationState
    /// Thrown by the next calls of each kind instead of acting.
    var loadError: DNSProxyConfigurationError?
    var saveError: DNSProxyConfigurationError?
    var removeError: DNSProxyConfigurationError?
    /// The document ``savePolicy()`` saves, as the live service holds it.
    var policyDocument: Data?
    /// `true` holds each save until ``releaseSave()``, as the macOS allow prompt does.
    var holdsSaves = false
    
    private(set) var loadCount = 0
    private(set) var savedValues: [Bool] = []
    private(set) var removeCount = 0
    private(set) var savedPolicies: [Data?] = []
    private var continuations: [AsyncStream<Void>.Continuation] = []
    private var heldSave: CheckedContinuation<Void, Never>?
    
    init(stored: DNSProxyConfigurationState = .notConfigured) {
        self.stored = stored
    }
    
    func load() async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        loadCount += 1
        if let loadError {
            throw loadError
        }
        return stored
    }
    
    func setEnabled(_ isEnabled: Bool) async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        if let saveError {
            throw saveError
        }
        if holdsSaves {
            await withCheckedContinuation { heldSave = $0 }
        }
        switch stored {
        case .foreign:
            throw .foreignConfiguration
        case .notConfigured where !isEnabled:
            return stored
        case .notConfigured, .saved:
            savedValues.append(isEnabled)
            stored = .saved(DNSProxyConfiguration(providerBundleIdentifier: Self.providerIdentifier, isEnabled: isEnabled, policyDocument: policyDocument))
            return stored
        }
    }
    
    func savePolicy() async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        if let saveError {
            throw saveError
        }
        guard let configuration = DNSProxyConfigurationService.policyUpdate(of: stored, policyDocument: policyDocument) else {
            return stored
        }
        savedPolicies.append(policyDocument)
        stored = .saved(configuration)
        return stored
    }
    
    func remove() async throws(DNSProxyConfigurationError) {
        removeCount += 1
        if let removeError {
            throw removeError
        }
        stored = .notConfigured
    }
    
    func changes() -> AsyncStream<Void> {
        AsyncStream { continuations.append($0) }
    }
    
    var isSaveHeld: Bool {
        heldSave != nil
    }
    
    func releaseSave() {
        heldSave?.resume()
        heldSave = nil
    }
    
    var observerCount: Int {
        continuations.count
    }
    
    /// Simulates a change made outside the app, for example in System Settings.
    func emitChange(_ state: DNSProxyConfigurationState) {
        stored = state
        continuations.forEach { $0.yield() }
    }
}
#endif
