//
//  FilterConfigurationService.swift
//
//  Created on 03.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisFilter
import WardAxisTelemetry
#if os(macOS)
import NetworkExtension
#endif

/// Saves the content filter configuration through `NEFilterManager`.
///
/// Off macOS every call fails with ``FilterConfigurationError/unsupportedPlatform``.
@MainActor
final class FilterConfigurationService: FilterConfigurationServiceProtocol {
    private let providerIdentifier: Result<String, FilterConfigurationError>
    private let displayName: String?
    private let policyDocument: Data?
    private var ownChanges = OwnChangeWindow()
    private let calls = SerialCalls()
    
    /// Upper bound for the name macOS shows in System Settings.
    static let maxDisplayNameLength = 64
    
    /// `policyDocument` is saved with every configuration; `nil` leaves the provider
    /// on its audit baseline (ADR 0027 D2).
    init(bundle: Bundle, policyDocument: Data? = nil) {
        self.policyDocument = policyDocument
        do throws(SystemExtensionError) {
            providerIdentifier = try .success(SystemExtensionIdentifier.resolve(in: bundle))
        } catch {
            providerIdentifier = .failure(.invalidIdentifier)
        }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
        displayName = name.map { String($0.prefix(Self.maxDisplayNameLength)) }
    }
    
    /// The provider reads only ``FilterVendorConfiguration/policyKey``; no other key is saved.
    nonisolated static func vendorConfiguration(policyDocument: Data?) -> [String: Any]? {
        policyDocument.map { [FilterVendorConfiguration.policyKey: $0] }
    }
    
    /// The configuration ``savePolicy()`` saves; `nil` when it must save nothing.
    nonisolated static func policyUpdate(of state: FilterConfigurationState, policyDocument: Data?) -> FilterConfiguration? {
        guard case .saved(let saved) = state, saved.isEnabled, saved.policyDocument != policyDocument else {
            return nil
        }
        return .make(providerBundleIdentifier: saved.providerBundleIdentifier, isEnabled: true, policyDocument: policyDocument)
    }
    
    /// Classifies a configuration read from macOS. Fails closed: a configuration is
    /// the app's own only when its provider is exactly the validated NetworkFilter ID.
    nonisolated static func state(
        of configuration: FilterConfiguration?,
        ownProviderIdentifier: String
    ) -> FilterConfigurationState {
        guard let configuration else { return .notConfigured }
        guard configuration.providerBundleIdentifier == ownProviderIdentifier else { return .foreign }
        return .saved(configuration)
    }

#if os(macOS)
    private static let logger = Log(category: .filter)
    
    func load() async throws(FilterConfigurationError) -> FilterConfigurationState {
        await calls.enter()
        defer { calls.leave() }
        let ownID = try providerIdentifier.get()
        let manager = try await loadedManager()
        return Self.state(of: manager, ownProviderIdentifier: ownID)
    }
    
    func setEnabled(_ isEnabled: Bool) async throws(FilterConfigurationError) -> FilterConfigurationState {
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
        let configuration = FilterConfiguration.make(
            providerBundleIdentifier: ownID,
            isEnabled: isEnabled,
            policyDocument: policyDocument
        )
        try await save(configuration, to: manager)
        Self.logger.info("Filter configuration saved, enabled: \(isEnabled)", privacy: .public)
        return Self.state(of: manager, ownProviderIdentifier: ownID)
    }
    
    func savePolicy() async throws(FilterConfigurationError) -> FilterConfigurationState {
        await calls.enter()
        defer { calls.leave() }
        let ownID = try providerIdentifier.get()
        let manager = try await loadedManager()
        let state = Self.state(of: manager, ownProviderIdentifier: ownID)
        guard let configuration = Self.policyUpdate(of: state, policyDocument: policyDocument) else {
            return state
        }
        try await save(configuration, to: manager)
        Self.logger.info("Filter policy saved", privacy: .public)
        return Self.state(of: manager, ownProviderIdentifier: ownID)
    }
    
    func remove() async throws(FilterConfigurationError) {
        await calls.enter()
        defer { calls.leave() }
        _ = try providerIdentifier.get()
        let manager = try await loadedManager()
        guard manager.providerConfiguration != nil else { return }
        do {
            try await ownCall { try await manager.removeFromPreferences() }
        } catch {
            throw logged(Self.map(error), "remove")
        }
        Self.logger.info("Filter configuration removed", privacy: .public)
    }
    
    func changes() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let task = Task { @MainActor [weak self] in
                for await _ in NotificationCenter.default.notifications(named: .NEFilterConfigurationDidChange) {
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
    
    private func loadedManager() async throws(FilterConfigurationError) -> NEFilterManager {
        let manager = NEFilterManager.shared()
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
    
    private func save(_ configuration: FilterConfiguration, to manager: NEFilterManager) async throws(FilterConfigurationError) {
        apply(configuration, to: manager)
        do {
            try await ownCall { try await manager.saveToPreferences() }
        } catch {
            throw logged(Self.map(error), "save")
        }
    }
    
    private func apply(_ configuration: FilterConfiguration, to manager: NEFilterManager) {
        let provider = NEFilterProviderConfiguration()
        provider.filterDataProviderBundleIdentifier = configuration.providerBundleIdentifier
        provider.filterSockets = configuration.filterSockets
        provider.filterPackets = configuration.filterPackets
        provider.vendorConfiguration = Self.vendorConfiguration(policyDocument: configuration.policyDocument)
        manager.providerConfiguration = provider
        manager.localizedDescription = displayName
        manager.isEnabled = configuration.isEnabled
    }
    
    private static func state(of manager: NEFilterManager, ownProviderIdentifier: String) -> FilterConfigurationState {
        state(of: read(manager), ownProviderIdentifier: ownProviderIdentifier)
    }
    
    private static func read(_ manager: NEFilterManager) -> FilterConfiguration? {
        guard let provider = manager.providerConfiguration else { return nil }
        return FilterConfiguration(
            providerBundleIdentifier: provider.filterDataProviderBundleIdentifier ?? "",
            isEnabled: manager.isEnabled,
            filterSockets: provider.filterSockets,
            filterPackets: provider.filterPackets,
            policyDocument: provider.vendorConfiguration?[FilterVendorConfiguration.policyKey] as? Data
        )
    }
    
    private func logged(_ error: FilterConfigurationError, _ operation: StaticString) -> FilterConfigurationError {
        Self.logger.error("Filter configuration \(operation) failed: \(error.logName)", privacy: .public)
        return error
    }
    
    /// Maps an `NEFilterManagerError` to ``FilterConfigurationError``; any other error is `.unknown`.
    nonisolated static func map(_ error: any Error) -> FilterConfigurationError {
        let nsError = error as NSError
        guard nsError.domain == NEFilterErrorDomain,
              let code = NEFilterManagerError(rawValue: nsError.code)
        else {
            return .unknown(code: nsError.code)
        }
        return switch code {
        case .configurationInvalid: .configurationInvalid
        case .configurationDisabled: .configurationDisabled
        case .configurationStale: .configurationStale
        case .configurationCannotBeRemoved: .configurationCannotBeRemoved
        case .configurationPermissionDenied: .permissionDenied
        case .configurationInternalError: .internalError
        @unknown default: .unknown(code: code.rawValue)
        }
    }
#else
    func load() async throws(FilterConfigurationError) -> FilterConfigurationState {
        throw .unsupportedPlatform
    }
    
    func setEnabled(_: Bool) async throws(FilterConfigurationError) -> FilterConfigurationState {
        throw .unsupportedPlatform
    }
    
    func savePolicy() async throws(FilterConfigurationError) -> FilterConfigurationState {
        throw .unsupportedPlatform
    }
    
    func remove() async throws(FilterConfigurationError) {
        throw .unsupportedPlatform
    }
    
    func changes() -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }
#endif
}

/// Tells a change notification the app caused from one made elsewhere.
///
/// Runs the service's calls one at a time, in the order they arrive.
///
/// Every call works on the one shared `NEFilterManager`, and a call yields at each await. A load
/// that completes during another call's save would overwrite the manager's fields with the old
/// configuration, and that call would then report or save it. On the main actor, so no lock.
@MainActor
final class SerialCalls {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    
    /// Returns when no other call runs. Every `enter()` must be followed by one `leave()`.
    func enter() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }
    
    /// Hands the turn to the next waiting call, so no new call can overtake it.
    func leave() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}

/// `NEFilterConfigurationDidChange` carries no sender, and the app's own load and
/// save post it too. A read on every notification would then cause the next one, and
/// the tab would read the preferences without end. A notification that arrives while
/// an own call runs, or within ``quietPeriod`` after it, is dropped. A change made
/// elsewhere in that window is missed only until the next notification; every own
/// write already reads the configuration back.
struct OwnChangeWindow {
    static let quietPeriod: Duration = .seconds(1)
    
    private var running = 0
    private var quietUntil: ContinuousClock.Instant?
    
    mutating func begin() {
        running += 1
    }
    
    mutating func end(at now: ContinuousClock.Instant) {
        running = max(0, running - 1)
        quietUntil = now + Self.quietPeriod
    }
    
    func shouldDeliver(at now: ContinuousClock.Instant) -> Bool {
        guard running == 0 else { return false }
        guard let quietUntil else { return true }
        return now >= quietUntil
    }
}
