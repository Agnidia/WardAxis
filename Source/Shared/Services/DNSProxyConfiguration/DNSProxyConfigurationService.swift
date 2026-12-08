//
//  DNSProxyConfigurationService.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
import WardAxisPolicy
import WardAxisTelemetry
#if os(macOS)
import NetworkExtension
#endif

/// Saves the DNS proxy configuration through the system's DNS proxy preferences (`NEDNSProxyManager`).
///
/// Off macOS every call fails with ``DNSProxyConfigurationError/unsupportedPlatform``.
@MainActor
final class DNSProxyConfigurationService: DNSProxyConfigurationServiceProtocol {
    private let providerIdentifier: Result<String, DNSProxyConfigurationError>
    private let displayName: String?
    private let policyDocument: Data?
    private let policyClient: any DNSProxyPolicyClientProtocol
    private let retrySchedule: [Duration]
    private let preferences: any DNSProxyPreferencesProtocol
    /// The one delivery loop, or `nil` when none runs. Never two at once: a request that comes while it
    /// runs sets ``deliveryAgain`` instead, so sends of one document cannot overtake each other.
    private var deliveryTask: Task<Void, Never>?
    private var deliveryAgain = false
    /// Raised when a removal drops the running loop, so a loop that was dropped ends and cannot clear its successor.
    private var deliveryGeneration = 0
    private var ownChanges = OwnChangeWindow()
    private let calls = SerialCalls()
    
    /// Upper bound for the name macOS shows in System Settings.
    static let maxDisplayNameLength = 64
    
    /// The waits between the sends of one delivery, so one more send follows each: six in all, over
    /// about 30 s. Only "not running" and a timeout earn another: the provider may still be starting,
    /// or busy, when the call arrives.
    static let defaultRetrySchedule: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)]
    
    /// `policyDocument` is saved with every configuration; `nil` leaves the provider on
    /// its audit baseline (ADR 0033). `policyClient` sends that document to a running provider,
    /// since the provider cannot read the saved configuration (ADR 0033 D6b).
    /// `preferences` is the system's stored configuration, handed in so no unit test reaches it.
    init(
        bundle: Bundle,
        policyDocument: Data? = nil,
        policyClient: any DNSProxyPolicyClientProtocol,
        preferences: any DNSProxyPreferencesProtocol,
        retrySchedule: [Duration] = DNSProxyConfigurationService.defaultRetrySchedule
    ) {
        self.retrySchedule = retrySchedule
        self.policyDocument = policyDocument
        self.policyClient = policyClient
        self.preferences = preferences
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
        try await loadPreferences()
        return currentState(ownProviderIdentifier: ownID)
    }
    
    func setEnabled(_ isEnabled: Bool) async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        let state = try await writeEnabled(isEnabled)
        // Whenever the document was written, a new configuration included: the provider then starts
        // from whatever it stored, possibly nothing, and takes the document only from this send. It
        // may not run yet, so the send retries on "not running". After the serial section, so the
        // send never holds up another configuration call.
        if isEnabled {
            deliverPolicy()
        }
        return state
    }
    
    private func writeEnabled(_ isEnabled: Bool) async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        await calls.enter()
        defer { calls.leave() }
        let ownID = try providerIdentifier.get()
        try await loadPreferences()
        let before = currentState(ownProviderIdentifier: ownID)
        switch before {
        case .foreign:
            throw .foreignConfiguration
        case .notConfigured where !isEnabled:
            return .notConfigured
        case .notConfigured, .saved:
            break
        }
        try await save(DNSProxyConfiguration(providerBundleIdentifier: ownID, isEnabled: isEnabled, policyDocument: policyDocument))
        Self.logger.info("DNS proxy configuration saved, enabled: \(isEnabled)", privacy: .public)
        return currentState(ownProviderIdentifier: ownID)
    }
    
    func savePolicy() async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        let state = try await writePolicy()
        // The own enabled configuration, whether this call changed it or not. A repeat of the
        // same revision is `unchanged` in the provider, so each load of the tab brings a provider
        // that missed an earlier send back in line. After the serial section.
        if case .saved(let saved) = state, saved.isEnabled {
            deliverPolicy()
        }
        return state
    }
    
    private func writePolicy() async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        await calls.enter()
        defer { calls.leave() }
        let ownID = try providerIdentifier.get()
        try await loadPreferences()
        let state = currentState(ownProviderIdentifier: ownID)
        guard let configuration = Self.policyUpdate(of: state, policyDocument: policyDocument) else {
            return state
        }
        try await save(configuration)
        Self.logger.info("DNS proxy policy saved", privacy: .public)
        return currentState(ownProviderIdentifier: ownID)
    }
    
    /// Returns at once: the send runs in its own task, which the caller's cancellation does not
    /// reach and the caller does not wait for (each call is bound to 2 s). A failed send never
    /// fails the save: the document is already stored in the configuration, and the next send brings
    /// the provider in line. The log holds fixed names only, never the document.
    ///
    /// While a delivery runs, a new request only marks it "again": the running task sends once more
    /// after it ends, so a burst of saves costs at most one send behind the running one.
    private func deliverPolicy() {
        guard (policyDocument?.count ?? 0) <= SchemaLimits.maximumDocumentSize else {
            Self.logger.error("DNS proxy policy not delivered: documentTooLarge", privacy: .public)
            return
        }
        guard deliveryTask == nil else {
            deliveryAgain = true
            return
        }
        let generation = deliveryGeneration
        deliveryTask = Task {
            await runDeliveries(generation: generation)
        }
    }
    
    private func runDeliveries(generation: Int) async {
        let document = policyDocument ?? Data()
        repeat {
            deliveryAgain = false
            await Self.deliver(document, through: policyClient, schedule: retrySchedule)
        } while deliveryAgain && !Task.isCancelled && generation == deliveryGeneration
        if generation == deliveryGeneration {
            deliveryTask = nil
        }
    }
    
    /// Sends once, then once more after each wait of `schedule`, and only while the provider is not
    /// running (as an outcome or as an error) or timed out. Any other result ends it. Only the final
    /// result is logged.
    private static func deliver(
        _ document: Data,
        through client: any DNSProxyPolicyClientProtocol,
        schedule: [Duration]
    ) async {
        var waits = schedule[...]
        while true {
            if Task.isCancelled {
                return
            }
            do throws(DNSProxyPolicyError) {
                let outcome = try await client.apply(document)
                if outcome == .notRunning, await waitForRetry(&waits) {
                    continue
                }
                switch outcome {
                case .applied, .unchanged:
                    logger.info("DNS proxy policy delivery: \(outcome.logName)", privacy: .public)
                case .refused, .replayRefused, .notRunning, .tooLarge, .busy, .notPersisted:
                    logger.warning("DNS proxy policy delivery: \(outcome.logName)", privacy: .public)
                }
            } catch {
                if error == .notRunning || error == .timedOut, await waitForRetry(&waits) {
                    continue
                }
                logger.warning("DNS proxy policy delivery failed: \(error.logName)", privacy: .public)
            }
            return
        }
    }
    
    /// `true` after the next wait of the schedule, when another attempt may follow; `false` when the
    /// schedule is spent or the task was cancelled during the wait.
    private static func waitForRetry(_ waits: inout ArraySlice<Duration>) async -> Bool {
        guard let delay = waits.popFirst() else { return false }
        try? await Task.sleep(for: delay)
        return !Task.isCancelled
    }

#if DEBUG
    /// Returns when the delivery chain, the repeats included, has ended. For tests: nothing else waits for it.
    func pendingDelivery() async {
        while let task = deliveryTask {
            await task.value
            await Task.yield()
        }
    }
#endif

    func remove() async throws(DNSProxyConfigurationError) {
        await calls.enter()
        defer { calls.leave() }
        let ownID = try providerIdentifier.get()
        try await loadPreferences()
        guard readConfiguration() != nil else { return }
        // A delivery still running would put the document back after the empty one below.
        deliveryGeneration += 1
        deliveryTask?.cancel()
        deliveryTask = nil
        deliveryAgain = false
        await clearProvider(ownProviderIdentifier: ownID)
        do {
            try await ownCall { try await preferences.remove() }
        } catch {
            throw logged(Self.map(error), "remove")
        }
        Self.logger.info("DNS proxy configuration removed", privacy: .public)
    }
    
    /// Sends "no policy" to a provider that runs on the app's own enabled configuration, so removing the
    /// configuration does not leave the last policy enforced on its own. One attempt, bound to 2 s; a
    /// failure never blocks the removal, which stops the provider anyway.
    private func clearProvider(ownProviderIdentifier: String) async {
        guard case .saved(let saved) = currentState(ownProviderIdentifier: ownProviderIdentifier), saved.isEnabled else { return }
        do throws(DNSProxyPolicyError) {
            let outcome = try await policyClient.apply(nil)
            Self.logger.info("DNS proxy policy cleared before removal: \(outcome.logName)", privacy: .public)
        } catch {
            Self.logger.warning("DNS proxy policy not cleared before removal: \(error.logName)", privacy: .public)
        }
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
    
    private func loadPreferences() async throws(DNSProxyConfigurationError) {
        do {
            try await ownCall { try await preferences.load() }
        } catch {
            throw logged(Self.map(error), "load")
        }
    }
    
    /// Marks `call` as the app's own, so the notification it causes does not start
    /// another read.
    private func ownCall(_ call: () async throws -> Void) async throws {
        ownChanges.begin()
        defer { ownChanges.end(at: .now) }
        try await call()
    }
    
    private func save(_ configuration: DNSProxyConfiguration) async throws(DNSProxyConfigurationError) {
        preferences.stage(
            providerBundleIdentifier: configuration.providerBundleIdentifier,
            providerConfiguration: ProviderPolicyConfiguration.dictionary(for: configuration.policyDocument),
            displayName: displayName,
            isEnabled: configuration.isEnabled
        )
        do {
            try await ownCall { try await preferences.save() }
        } catch {
            throw logged(Self.map(error), "save")
        }
    }
    
    private func currentState(ownProviderIdentifier: String) -> DNSProxyConfigurationState {
        Self.state(of: readConfiguration(), ownProviderIdentifier: ownProviderIdentifier)
    }
    
    /// With nothing saved, the manager still hands out an empty provider protocol with no
    /// bundle identifier. Such a protocol routes lookups nowhere, so it reads as no
    /// configuration, never as a foreign one that only removal can clear.
    private func readConfiguration() -> DNSProxyConfiguration? {
        guard let identifier = preferences.providerBundleIdentifier, !identifier.isEmpty else { return nil }
        return DNSProxyConfiguration(
            providerBundleIdentifier: identifier,
            isEnabled: preferences.isEnabled,
            policyDocument: ProviderPolicyDocument(providerConfiguration: preferences.providerConfiguration).data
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
