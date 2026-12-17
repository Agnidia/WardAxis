//
//  URLFilterConfigurationService.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisTelemetry
#if os(macOS) || os(iOS)
import NetworkExtension
#endif

/// Saves the URL filter configuration through the system's URL filter preferences (`NEURLFilterManager`).
///
/// On tvOS every call fails with ``URLFilterConfigurationError/unsupportedPlatform``.
///
/// Trust boundary: the app to the system, and the app to the extension through the App Group (ADR 0038).
/// The PIR settings are validated before any system call, a configuration is the app's own only when its
/// control provider is exactly the validated URLFilter ID, and a foreign one is only removable.
@MainActor
final class URLFilterConfigurationService: URLFilterConfigurationServiceProtocol {
    /// The lowest interval Apple's sample offers (ADR 0038 D4): the extension serves a changed prefilter
    /// at its next fetch, so a lower value only costs the system battery.
    nonisolated static let prefilterFetchInterval: TimeInterval = 2700
    
    /// Info.plist key that the build fills from `URL_FILTER_BUNDLE_ID`.
    nonisolated static let providerInfoKey = "WAURLFilterBundleIdentifier"
    
    let policyCoverage: URLFilterPolicyCoverage
    
    private let providerIdentifier: Result<String, URLFilterConfigurationError>
    private let pirSettings: Result<URLFilterPIRSettings, URLFilterConfigurationError>
    private let displayName: String?
    private let policyDocument: Data?
    private let policyStore: any URLFilterPolicyStoreProtocol
    private let manager: any URLFilterManagerProtocol
    private let notificationCenter: NotificationCenter
    private var ownChanges = OwnChangeWindow()
    /// `true` only while the manager's copy is what the system stored: after a load succeeded and until a
    /// stage, a save, a removal or the next load fails or leaves it behind. ``loadedState()`` reads the
    /// copy without reloading, so it must not read one that was never loaded or that holds unsaved changes.
    private var copyIsLoaded = false
    private let calls = SerialCalls()
    
    /// `policyDocument` is what the extension builds its prefilter from; `nil` stores nothing, and an
    /// extension that accepted no policy then runs on an empty prefilter, so nothing is blocked (ADR 0038
    /// D3). `policyStore` hands it to the extension and
    /// `manager` is the system's stored configuration, both handed in so no unit test reaches them.
    /// `allowsInsecureHTTP` is the Debug-only `http` rule for the PIR server address (ADR 0038 D4).
    /// `notificationCenter` is where the system posts its change notifications.
    init(
        bundle: Bundle,
        policyDocument: Data? = nil,
        policyStore: any URLFilterPolicyStoreProtocol,
        manager: any URLFilterManagerProtocol,
        allowsInsecureHTTP: Bool = URLFilterPIRSettings.defaultAllowsInsecureHTTP,
        notificationCenter: NotificationCenter = .default
    ) {
        self.notificationCenter = notificationCenter
        self.policyDocument = policyDocument
        self.policyStore = policyStore
        self.manager = manager
        policyCoverage = URLFilterPolicyCoverage(document: policyDocument)
        do throws(SystemExtensionError) {
            providerIdentifier = try .success(SystemExtensionIdentifier.resolve(
                rawValue: bundle.object(forInfoDictionaryKey: Self.providerInfoKey) as? String,
                hostBundleID: bundle.bundleIdentifier
            ))
        } catch {
            providerIdentifier = .failure(.invalidIdentifier)
        }
        do throws(URLFilterConfigurationError) {
            pirSettings = try .success(URLFilterPIRSettings.resolve(in: bundle, allowsInsecureHTTP: allowsInsecureHTTP))
        } catch {
            pirSettings = .failure(error)
        }
        displayName = ConfigurationDisplayName.resolve(in: bundle)
    }
    
    var isPIRConfigured: Bool {
        if case .success = pirSettings {
            true
        } else {
            false
        }
    }
    
    /// Who owns a configuration read from the system. Fails closed: a configuration is the app's own
    /// only when its control provider is exactly the validated URLFilter ID, and an empty identifier is
    /// no configuration, as the system hands out an empty one when nothing is saved.
    enum Ownership: Equatable, Sendable {
        case none
        case own
        case foreign
        
        init(controlProvider: String?, ownProviderIdentifier: String) {
            guard let controlProvider, !controlProvider.isEmpty else {
                self = .none
                return
            }
            self = controlProvider == ownProviderIdentifier ? .own : .foreign
        }
    }

#if os(macOS) || os(iOS)
    private static let logger = Log(category: .filter)
    
    func load() async throws(URLFilterConfigurationError) -> URLFilterConfigurationState {
        await calls.enter()
        defer { calls.leave() }
        let ownID = try providerIdentifier.get()
        try await loadPreferences()
        return await currentState(ownProviderIdentifier: ownID)
    }
    
    func loadedState() async throws(URLFilterConfigurationError) -> URLFilterConfigurationState {
        await calls.enter()
        defer { calls.leave() }
        let ownID = try providerIdentifier.get()
        guard copyIsLoaded else {
            throw .internalError
        }
        return await currentState(ownProviderIdentifier: ownID)
    }
    
    func setEnabled(_ isEnabled: Bool) async throws(URLFilterConfigurationError) -> URLFilterConfigurationState {
        // Both checked before any system call: a build with a bad identifier or PIR setting never reaches it.
        let ownID = try providerIdentifier.get()
        var settings: URLFilterPIRSettings?
        if isEnabled {
            settings = try pirSettings.get()
        }
        await calls.enter()
        defer { calls.leave() }
        try await loadPreferences()
        let before = await currentState(ownProviderIdentifier: ownID)
        switch before {
        case .foreign:
            throw .foreignConfiguration
        case .notConfigured where !isEnabled:
            return .notConfigured
        case .notConfigured, .saved:
            break
        }
        // Stored before the configuration is, so the extension finds the document when the system starts it.
        var policyChanged = false
        if isEnabled {
            policyChanged = try storePolicy()
        }
        try stage(settings: settings, ownProviderIdentifier: ownID, isEnabled: isEnabled)
        try await save()
        Self.logger.info("URL filter configuration saved, enabled: \(isEnabled)", privacy: .public)
        // An earlier configuration may hold answers for a rule that is gone since. After the save, so the
        // reset never touches a configuration that is not stored; its failure does not undo the save.
        if policyChanged, case .saved = before {
            await resetPIRCacheBestEffort()
        }
        return await currentState(ownProviderIdentifier: ownID)
    }
    
    func savePolicy() async throws(URLFilterConfigurationError) -> URLFilterConfigurationState {
        await calls.enter()
        defer { calls.leave() }
        let ownID = try providerIdentifier.get()
        try await loadPreferences()
        let state = await currentState(ownProviderIdentifier: ownID)
        guard case .saved(let saved) = state, saved.isEnabled else {
            return state
        }
        // Only a changed document costs the system its cached answers.
        if try storePolicy() {
            do {
                try await ownCall { try await manager.resetPIRCache() }
            } catch {
                throw logged(URLFilterConfigurationError.map(error), "resetPIRCache")
            }
            Self.logger.info("URL filter policy stored, PIR cache reset", privacy: .public)
        }
        return state
    }
    
    func remove() async throws(URLFilterConfigurationError) {
        await calls.enter()
        defer { calls.leave() }
        _ = try providerIdentifier.get()
        try await loadPreferences()
        guard let provider = manager.controlProviderBundleIdentifier, !provider.isEmpty else { return }
        do {
            try await ownCall { try await manager.remove() }
        } catch {
            throw logged(URLFilterConfigurationError.map(error), "remove")
        }
        // The only place the document is deleted, and after the removal, so a configuration that stays
        // (an MDM profile owns it) keeps its document. A deletion never lifts a block: the extension keeps
        // the policy it accepted when the file is gone.
        do throws(URLFilterPolicyStoreError) {
            try policyStore.remove()
        } catch {
            Self.logger.warning("URL filter policy not removed: \(error.logName)", privacy: .public)
        }
        // The copy after a removal is the system's to say, so read it back. A failed read leaves the copy
        // unloaded and the removal done.
        try? await loadPreferences()
        OwnChangeWindow.announceWrite(by: self, center: notificationCenter)
        Self.logger.info("URL filter configuration removed", privacy: .public)
    }
    
    func configurationChanges() -> AsyncStream<Void> {
        OwnChangeWindow.changes(named: .NEURLFilterConfigurationDidChange, center: notificationCenter, writesBy: self) { [weak self] in
            self?.ownChanges.shouldDeliver(at: .now)
        }
    }
    
    func statusChanges() -> AsyncStream<Void> {
        OwnChangeWindow.changes(named: .NEURLFilterStatusDidChange, center: notificationCenter) { [weak self] in
            self == nil ? nil : true
        }
    }
    
    // MARK: - Private
    
    /// Writes the document the extension reads. `true` when the stored bytes changed. Without a document
    /// nothing is written or deleted. A document the app itself refuses is never written, so the extension
    /// keeps the last policy it accepted instead of receiving bytes it would refuse.
    private func storePolicy() throws(URLFilterConfigurationError) -> Bool {
        guard let policyDocument else {
            return false
        }
        guard policyCoverage != .refused else {
            Self.logger.error("URL filter policy not stored: policyRefused", privacy: .public)
            throw .policyRefused
        }
        do throws(URLFilterPolicyStoreError) {
            return try policyStore.write(policyDocument)
        } catch {
            Self.logger.error("URL filter policy not stored: \(error.logName)", privacy: .public)
            throw .policyNotWritten
        }
    }
    
    private func resetPIRCacheBestEffort() async {
        do {
            try await ownCall { try await manager.resetPIRCache() }
        } catch {
            Self.logger.warning("URL filter PIR cache not reset: \(URLFilterConfigurationError.map(error).logName)", privacy: .public)
        }
    }
    
    private func loadPreferences() async throws(URLFilterConfigurationError) {
        copyIsLoaded = false
        do {
            try await ownCall { try await manager.load() }
        } catch {
            throw logged(URLFilterConfigurationError.map(error), "load")
        }
        copyIsLoaded = true
    }
    
    /// Marks `call` as the app's own, so the notification it causes does not start another read.
    private func ownCall(_ call: () async throws -> Void) async throws {
        ownChanges.begin()
        defer { ownChanges.end(at: .now) }
        try await call()
    }
    
    private func stage(
        settings: URLFilterPIRSettings?,
        ownProviderIdentifier: String,
        isEnabled: Bool
    ) throws(URLFilterConfigurationError) {
        do {
            // Fail closed and the 45 minute fetch interval on every save (ADR 0038 D4, U3).
            try manager.stage(
                settings: settings,
                controlProviderBundleIdentifier: ownProviderIdentifier,
                displayName: displayName,
                isEnabled: isEnabled,
                shouldFailClosed: true,
                prefilterFetchInterval: Self.prefilterFetchInterval
            )
        } catch {
            copyIsLoaded = false
            throw logged(URLFilterConfigurationError.map(error), "stage")
        }
    }
    
    /// `configurationUnchanged` means the stored configuration already equals the copy: no failure.
    private func save() async throws(URLFilterConfigurationError) {
        do {
            try await ownCall { try await manager.save() }
        } catch {
            guard URLFilterConfigurationError.isUnchanged(error) else {
                copyIsLoaded = false
                throw logged(URLFilterConfigurationError.map(error), "save")
            }
        }
        OwnChangeWindow.announceWrite(by: self, center: notificationCenter)
    }
    
    private func currentState(ownProviderIdentifier: String) async -> URLFilterConfigurationState {
        switch Ownership(controlProvider: manager.controlProviderBundleIdentifier, ownProviderIdentifier: ownProviderIdentifier) {
        case .none:
            .notConfigured
        case .foreign:
            .foreign
        case .own:
            await .saved(URLFilterConfiguration(
                isEnabled: manager.isEnabled,
                shouldFailClosed: manager.shouldFailClosed,
                status: manager.status,
                lastDisconnectError: manager.lastDisconnectError
            ))
        }
    }
    
    private func logged(_ error: URLFilterConfigurationError, _ operation: StaticString) -> URLFilterConfigurationError {
        Self.logger.error("URL filter configuration \(operation) failed: \(error.logName)", privacy: .public)
        return error
    }
#else
    func load() async throws(URLFilterConfigurationError) -> URLFilterConfigurationState {
        throw .unsupportedPlatform
    }
    
    func loadedState() async throws(URLFilterConfigurationError) -> URLFilterConfigurationState {
        throw .unsupportedPlatform
    }
    
    func setEnabled(_: Bool) async throws(URLFilterConfigurationError) -> URLFilterConfigurationState {
        throw .unsupportedPlatform
    }
    
    func savePolicy() async throws(URLFilterConfigurationError) -> URLFilterConfigurationState {
        throw .unsupportedPlatform
    }
    
    func remove() async throws(URLFilterConfigurationError) {
        throw .unsupportedPlatform
    }
    
    func configurationChanges() -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }
    
    func statusChanges() -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }
#endif
}
