//
//  MockDNSProxyPreferences.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Foundation
import WardAxisPolicy

/// Keeps the stored configuration in memory and the working copy apart from it, as
/// `NEDNSProxyManager` does: a load copies the stored one in, staging changes the copy only, and a
/// save stores it. Never calls the OS.
@MainActor
final class MockDNSProxyPreferences: DNSProxyPreferencesProtocol {
    struct Snapshot {
        var providerBundleIdentifier: String?
        var providerConfiguration: [String: Any]?
        var isEnabled = false
        var displayName: String?
    }
    
    /// What macOS has stored.
    var stored: Snapshot
    /// Thrown by the next calls of each kind instead of acting.
    var loadError: any Error?
    var saveError: any Error?
    
    private(set) var saveCount = 0
    private(set) var removeCount = 0
    private var copy: Snapshot
    
    init(stored: Snapshot = Snapshot()) {
        self.stored = stored
        copy = stored
    }
    
    /// A configuration of `providerBundleIdentifier` stored with `policyDocument` under the key the provider reads.
    convenience init(providerBundleIdentifier: String, isEnabled: Bool, policyDocument: Data?) {
        self.init(stored: Snapshot(
            providerBundleIdentifier: providerBundleIdentifier,
            providerConfiguration: ProviderPolicyConfiguration.dictionary(for: policyDocument),
            isEnabled: isEnabled
        ))
    }
    
    var providerBundleIdentifier: String? {
        copy.providerBundleIdentifier
    }
    
    var providerConfiguration: [String: Any]? {
        copy.providerConfiguration
    }
    
    var isEnabled: Bool {
        copy.isEnabled
    }
    
    func load() async throws {
        if let loadError {
            throw loadError
        }
        copy = stored
    }
    
    func stage(providerBundleIdentifier: String, providerConfiguration: [String: Any]?, displayName: String?, isEnabled: Bool) {
        copy = Snapshot(
            providerBundleIdentifier: providerBundleIdentifier,
            providerConfiguration: providerConfiguration,
            isEnabled: isEnabled,
            displayName: displayName
        )
    }
    
    func save() async throws {
        saveCount += 1
        if let saveError {
            throw saveError
        }
        stored = copy
    }
    
    func remove() async throws {
        removeCount += 1
        stored = Snapshot()
        copy = Snapshot()
    }
}
#endif
