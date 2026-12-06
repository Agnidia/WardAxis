//
//  DNSProxyConfigurationService.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisPolicy
import WardAxisTelemetry
#if os(macOS)
import NetworkExtension
#endif

/// Saves the DNS proxy configuration through `NEDNSProxyManager`.
///
/// Off macOS every call fails with ``DNSProxyConfigurationError/unsupportedPlatform``.
@MainActor
final class DNSProxyConfigurationService: DNSProxyConfigurationServiceProtocol {
    private let providerIdentifier: Result<String, DNSProxyConfigurationError>
    private let displayName: String?
    private let policyDocument: Data?
    private var ownChanges = OwnChangeWindow()
    private let calls = SerialCalls()
    
    /// Upper bound for the name macOS shows in System Settings.
    static let maxDisplayNameLength = 64
    
    /// `policyDocument` is saved with every configuration; `nil` leaves the provider on
    /// its audit baseline (ADR 0033).
    init(bundle: Bundle, policyDocument: Data? = nil) {
        self.policyDocument = policyDocument
        do throws(SystemExtensionError) {
            providerIdentifier = try .success(SystemExtensionIdentifier.resolve(in: bundle, component: .dnsProxy))
        } catch {
            providerIdentifier = .failure(.invalidIdentifier)
        }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
        displayName = name.map { String($0.prefix(Self.maxDisplayNameLength)) }
    }
    
    /// The configuration ``savePolicy()`` saves; `nil` when it must save nothing.
    nonisolated static func policyUpdate(of state: DNSProxyConfigurationState, policyDocument: Data?) -> DNSProxyConfiguration? {
        guard case .saved(let saved) = state, saved.isEnabled, saved.policyDocument != policyDocument else {
            return nil
        }
        return DNSProxyConfiguration(providerBundleIdentifier: saved.providerBundleIdentifier, isEnabled: true, policyDocument: policyDocument)
    }
    
    /// Classifies a configuration read from macOS. Fails closed: a configuration is
    /// the app's own only when its provider is exactly the validated DNSProxy ID.
    nonisolated static func state(
        of configuration: DNSProxyConfiguration?,
        ownProviderIdentifier: String
    ) -> DNSProxyConfigurationState {
        guard let configuration else { return .notConfigured }
        guard configuration.providerBundleIdentifier == ownProviderIdentifier else { return .foreign }
        return .saved(configuration)
    }

#if os(macOS)
    private static let logger = Log(category: .dns)
    
    func load() async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        await calls.enter()
        defer { calls.leave() }
        let ownID = try providerIdentifier.get()
        let manager = try await loadedManager()
        return Self.state(of: manager, ownProviderIdentifier: ownID)
    }
    
    func setEnabled(_ isEnabled: Bool) async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        await calls.enter()
        defer { calls.leave() }
        let ownID = try providerIdentifier.get()
        let manager = try await loadedManager()
        switch Self.state(of: manager, ownProviderIdentifier: ownID) {
        case .foreign:
            throw .foreignConfiguration
        case .notConfigured where !isEnabled:
            return .notConfigured
        case .notConfigured, .saved:
            break
        }
        try await save(
            DNSProxyConfiguration(providerBundleIdentifier: ownID, isEnabled: isEnabled, policyDocument: policyDocument),
            to: manager
        )
        Self.logger.info("DNS proxy configuration saved, enabled: \(isEnabled)", privacy: .public)
        return Self.state(of: manager, ownProviderIdentifier: ownID)
    }
    
    func savePolicy() async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        await calls.enter()
        defer { calls.leave() }
        let ownID = try providerIdentifier.get()
        let manager = try await loadedManager()
        let state = Self.state(of: manager, ownProviderIdentifier: ownID)
        guard let configuration = Self.policyUpdate(of: state, policyDocument: policyDocument) else {
            return state
        }
        try await save(configuration, to: manager)
        Self.logger.info("DNS proxy policy saved", privacy: .public)
        return Self.state(of: manager, ownProviderIdentifier: ownID)
    }
    
    func remove() async throws(DNSProxyConfigurationError) {
        await calls.enter()
        defer { calls.leave() }
        _ = try providerIdentifier.get()
        let manager = try await loadedManager()
        guard Self.read(manager) != nil else { return }
        do {
            try await ownCall { try await manager.removeFromPreferences() }
        } catch {
            throw logged(Self.map(error), "remove")
        }
        Self.logger.info("DNS proxy configuration removed", privacy: .public)
    }
    
    func changes() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let task = Task { @MainActor [weak self] in
                for await _ in NotificationCenter.default.notifications(named: .NEDNSProxyConfigurationDidChange) {
                    guard let self else { break }
                    if ownChanges.shouldDeliver(at: .now) {
                        continuation.yield()
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    
    private func loadedManager() async throws(DNSProxyConfigurationError) -> NEDNSProxyManager {
        let manager = NEDNSProxyManager.shared()
        do {
            try await ownCall { try await manager.loadFromPreferences() }
        } catch {
            throw logged(Self.map(error), "load")
        }
        return manager
    }
    
    /// Marks `call` as the app's own, so the notification it causes does not start
    /// another read.
    private func ownCall(_ call: () async throws -> Void) async throws {
        ownChanges.begin()
        defer { ownChanges.end(at: .now) }
        try await call()
    }
    
    private func save(_ configuration: DNSProxyConfiguration, to manager: NEDNSProxyManager) async throws(DNSProxyConfigurationError) {
        let provider = NEDNSProxyProviderProtocol()
        provider.providerBundleIdentifier = configuration.providerBundleIdentifier
        provider.providerConfiguration = ProviderPolicyConfiguration.dictionary(for: configuration.policyDocument)
        manager.providerProtocol = provider
        manager.localizedDescription = displayName
        manager.isEnabled = configuration.isEnabled
        do {
            try await ownCall { try await manager.saveToPreferences() }
        } catch {
            throw logged(Self.map(error), "save")
        }
    }
    
    private static func state(of manager: NEDNSProxyManager, ownProviderIdentifier: String) -> DNSProxyConfigurationState {
        state(of: read(manager), ownProviderIdentifier: ownProviderIdentifier)
    }
    
    /// With nothing saved, the manager still hands out an empty provider protocol with no
    /// bundle identifier. Such a protocol routes lookups nowhere, so it reads as no
    /// configuration, never as a foreign one that only removal can clear.
    private static func read(_ manager: NEDNSProxyManager) -> DNSProxyConfiguration? {
        guard let provider = manager.providerProtocol,
              let identifier = provider.providerBundleIdentifier, !identifier.isEmpty
        else { return nil }
        return DNSProxyConfiguration(
            providerBundleIdentifier: identifier,
            isEnabled: manager.isEnabled,
            policyDocument: ProviderPolicyDocument(providerConfiguration: provider.providerConfiguration).data
        )
    }
    
    private func logged(_ error: DNSProxyConfigurationError, _ operation: StaticString) -> DNSProxyConfigurationError {
        Self.logger.error("DNS proxy configuration \(operation) failed: \(error.logName)", privacy: .public)
        return error
    }
    
    /// Maps an `NEDNSProxyManagerError` to ``DNSProxyConfigurationError``; any other error is `.unknown`.
    nonisolated static func map(_ error: any Error) -> DNSProxyConfigurationError {
        let nsError = error as NSError
        guard nsError.domain == NEDNSProxyErrorDomain,
              let code = NEDNSProxyManagerError(rawValue: nsError.code)
        else {
            return .unknown(code: nsError.code)
        }
        return switch code {
        case .configurationInvalid: .configurationInvalid
        case .configurationDisabled: .configurationDisabled
        case .configurationStale: .configurationStale
        case .configurationCannotBeRemoved: .configurationCannotBeRemoved
        @unknown default: .unknown(code: code.rawValue)
        }
    }
#else
    func load() async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        throw .unsupportedPlatform
    }
    
    func setEnabled(_: Bool) async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        throw .unsupportedPlatform
    }
    
    func savePolicy() async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        throw .unsupportedPlatform
    }
    
    func remove() async throws(DNSProxyConfigurationError) {
        throw .unsupportedPlatform
    }
    
    func changes() -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }
#endif
}
