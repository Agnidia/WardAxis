//
//  ProviderDiagnosticsViewModelTests.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SwiftUI
import Testing
import WardAxisFilter
@testable import WardAxis

private let startedAt = Date(timeIntervalSince1970: 1_800_000_000)
private let errorAt = Date(timeIntervalSince1970: 1_800_000_100)

private let allFailures: [ProviderDiagnosticsError] = [.notRunning, .timedOut, .invalidReply, .invalidConfiguration, .unsupportedPlatform]

private func running(
    policy: ProviderDiagnostics.ActivePolicy = .baseline,
    lastError: ProviderDiagnostics.ErrorKind? = nil
) -> ProviderDiagnostics {
    ProviderDiagnostics(
        state: .running,
        policy: policy,
        lastError: lastError.map { .init(kind: $0, occurredAt: errorAt) },
        startedAt: startedAt
    )
}

private func stopped(lastError: ProviderDiagnostics.ErrorKind? = nil) -> ProviderDiagnostics {
    ProviderDiagnostics(
        state: .stopped,
        policy: .none,
        lastError: lastError.map { .init(kind: $0, occurredAt: errorAt) },
        startedAt: nil
    )
}

/// Compares the key and its format arguments by their description. The app's retroactive `Hashable` and
/// SwiftUI's own `==` make the operator ambiguous, and SwiftUI's refuses two equal keys with a format argument.
private func isSame(_ left: LocalizedStringKey, _ right: LocalizedStringKey) -> Bool {
    String(describing: left) == String(describing: right)
}

/// Holds one read open until the test releases it, so the state during a load is observable.
private final class GatedDiagnosticsService: ProviderDiagnosticsServiceProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<ProviderDiagnostics, ProviderDiagnosticsError>
    private var isGated = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var _fetchCount = 0
    private let startedContinuation: AsyncStream<Void>.Continuation
    let reads: AsyncStream<Void>
    
    init(result: Result<ProviderDiagnostics, ProviderDiagnosticsError>) {
        self.result = result
        (reads, startedContinuation) = AsyncStream.makeStream()
    }
    
    var fetchCount: Int {
        lock.withLock { _fetchCount }
    }
    
    func gateNextReads() {
        lock.withLock { isGated = true }
    }
    
    func setResult(_ result: Result<ProviderDiagnostics, ProviderDiagnosticsError>) {
        lock.withLock { self.result = result }
    }
    
    func release() {
        let waiting = lock.withLock {
            isGated = false
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume()
    }
    
    func fetch() async throws(ProviderDiagnosticsError) -> ProviderDiagnostics {
        let gated = lock.withLock {
            _fetchCount += 1
            return isGated
        }
        if gated {
            await withCheckedContinuation { continuation in
                let proceeds = lock.withLock {
                    guard isGated else { return true }
                    waiter = continuation
                    return false
                }
                if proceeds {
                    continuation.resume()
                }
                startedContinuation.yield()
            }
        } else {
            startedContinuation.yield()
        }
        return try lock.withLock { result }.get()
    }
}

@Suite("ProviderDiagnosticsViewModel")
@MainActor
struct ProviderDiagnosticsViewModelTests {
    private func makeModel(
        install: Result<SystemExtensionInstallState, SystemExtensionError> = .success(.enabled),
        configuration: FilterConfigurationState = .saved(.make(providerBundleIdentifier: "com.example.host.networkfilter", isEnabled: true)),
        configurationError: FilterConfigurationError? = nil,
        provider: Result<ProviderDiagnostics, ProviderDiagnosticsError> = .success(running())
    ) -> (
        model: ProviderDiagnosticsViewModel,
        system: MockSystemExtensionService,
        filter: MockFilterConfigurationService,
        provider: MockProviderDiagnosticsService
    ) {
        let system = MockSystemExtensionService()
        system.setInstallState(install)
        let filter = MockFilterConfigurationService(stored: configuration)
        filter.loadError = configurationError
        let providerService = MockProviderDiagnosticsService(result: provider)
        let model = ProviderDiagnosticsViewModel(systemExtensionService: system, filterService: filter, providerService: providerService)
        return (model, system, filter, providerService)
    }
    
    // MARK: - Initial state
    
    @Test
    func `Before a load every source reads as loading, never as a default`() {
        let (model, system, filter, provider) = makeModel()
        
        #expect(model.installState == .loading)
        #expect(model.configuration == .loading)
        #expect(model.provider == .loading)
        #expect(!model.isLoading)
        #expect(model.policy == nil)
        #expect(model.startedAt == nil)
        #expect(model.lastErrorDate == nil)
        #expect(!model.deniesEveryFlow)
        #expect(model.providerFailureText == nil)
        #expect(model.configurationFailureText == nil)
        #expect(system.installStateCount == 0)
        #expect(filter.loadCount == 0)
        #expect(provider.fetchCount == 0)
    }
    
    @Test
    func `A healthy provider reads as running on the baseline with no error`() async {
        let (model, _, _, _) = makeModel()
        
        await model.load()
        
        #expect(model.installState == .loaded(.enabled))
        #expect(model.provider == .loaded(running()))
        #expect(isSame(model.providerStateText, L.NetworkFilter.Diagnostics.stateRunning))
        #expect(model.policy == .baseline)
        #expect(isSame(model.policyText, L.NetworkFilter.Diagnostics.policyBaseline))
        #expect(!model.deniesEveryFlow)
        #expect(model.startedAt == startedAt)
        #expect(isSame(model.lastErrorText, L.NetworkFilter.Diagnostics.noError))
        #expect(model.lastErrorDate == nil)
        #expect(model.providerFailureText == nil)
        #expect(!model.isLoading)
    }
    
    @Test
    func `A vendor policy shows its revision`() async {
        let (model, _, _, _) = makeModel(provider: .success(running(policy: .vendor(revision: 7))))
        
        await model.load()
        
        #expect(model.policy == .vendor(revision: 7))
        #expect(isSame(model.policyText, L.NetworkFilter.Diagnostics.policyVendor(revision: 7)))
        #expect(!model.deniesEveryFlow)
    }
    
    // MARK: - Acceptance: a failed provider shows its state and last error
    
    @Test
    func `A failed provider shows running with no policy, every flow denied, and its last error`() async {
        let failed = running(policy: .none, lastError: .policyInvalid)
        let (model, _, _, _) = makeModel(provider: .success(failed))
        
        await model.load()
        
        #expect(model.provider == .loaded(failed))
        #expect(isSame(model.providerStateText, L.NetworkFilter.Diagnostics.stateRunning))
        #expect(model.policy == .deniesEveryFlow)
        #expect(isSame(model.policyText, L.NetworkFilter.Diagnostics.policyDeniesEveryFlow))
        #expect(model.deniesEveryFlow)
        #expect(isSame(model.lastErrorText, L.NetworkFilter.Diagnostics.providerError(.policyInvalid)))
        #expect(!isSame(model.lastErrorText, L.NetworkFilter.Diagnostics.noError))
        #expect(model.lastErrorDate == errorAt)
        #expect(model.providerFailureText == nil)
    }
    
    @Test(arguments: [
        ProviderDiagnostics.ErrorKind.policyNotData,
        .policyInvalid,
        .policyReplayRefused,
        .startFailed
    ])
    func `Each provider error kind has its own text and date`(kind: ProviderDiagnostics.ErrorKind) async {
        let (model, _, _, _) = makeModel(provider: .success(running(policy: .none, lastError: kind)))
        
        await model.load()
        
        #expect(isSame(model.lastErrorText, L.NetworkFilter.Diagnostics.providerError(kind)))
        #expect(model.lastErrorDate == errorAt)
    }
    
    @Test
    func `The provider error texts differ from each other and from no error`() {
        let kinds: [ProviderDiagnostics.ErrorKind] = [.policyNotData, .policyInvalid, .policyReplayRefused, .startFailed]
        var texts = kinds.map { L.NetworkFilter.Diagnostics.providerError($0) }
        texts.append(L.NetworkFilter.Diagnostics.noError)
        
        for (index, text) in texts.enumerated() {
            #expect(texts.firstIndex(of: text) == index)
        }
    }
    
    @Test
    func `A refused replay keeps the old revision on screen next to its error`() async {
        let record = running(policy: .vendor(revision: 5), lastError: .policyReplayRefused)
        let (model, _, _, _) = makeModel(provider: .success(record))
        
        await model.load()
        
        #expect(model.policy == .vendor(revision: 5))
        #expect(isSame(model.lastErrorText, L.NetworkFilter.Diagnostics.providerError(.policyReplayRefused)))
        #expect(!model.deniesEveryFlow)
    }
    
    @Test
    func `A stopped provider shows stopped, claims no policy, and keeps its last error`() async {
        let (model, _, _, _) = makeModel(provider: .success(stopped(lastError: .startFailed)))
        
        await model.load()
        
        #expect(isSame(model.providerStateText, L.NetworkFilter.Diagnostics.stateStopped))
        #expect(!isSame(model.providerStateText, L.NetworkFilter.Diagnostics.stateRunning))
        #expect(model.policy == .notInEffect)
        #expect(isSame(model.policyText, L.NetworkFilter.Diagnostics.policyNotInEffect))
        #expect(!model.deniesEveryFlow)
        #expect(model.startedAt == nil)
        #expect(isSame(model.lastErrorText, L.NetworkFilter.Diagnostics.providerError(.startFailed)))
        #expect(model.lastErrorDate == errorAt)
    }
    
    @Test
    func `A stopped provider without an error shows no error`() async {
        let (model, _, _, _) = makeModel(provider: .success(stopped()))
        
        await model.load()
        
        #expect(model.policy == .notInEffect)
        #expect(isSame(model.lastErrorText, L.NetworkFilter.Diagnostics.noError))
    }
    
    // MARK: - Unavailable provider
    
    @Test(arguments: allFailures)
    func `An unreadable provider shows unavailable and never running`(error: ProviderDiagnosticsError) async {
        let (model, _, _, _) = makeModel(provider: .failure(error))
        
        await model.load()
        
        #expect(model.provider == .unavailable(error))
        #expect(isSame(model.providerStateText, L.NetworkFilter.Diagnostics.unavailable))
        #expect(!isSame(model.providerStateText, L.NetworkFilter.Diagnostics.stateRunning))
        #expect(!isSame(model.providerStateText, L.NetworkFilter.Diagnostics.stateStopped))
        #expect(model.policy == nil)
        #expect(isSame(model.policyText, L.NetworkFilter.Diagnostics.unavailable))
        #expect(!model.deniesEveryFlow)
        #expect(model.startedAt == nil)
        #expect(isSame(model.lastErrorText, L.NetworkFilter.Diagnostics.unavailable))
        #expect(!isSame(model.lastErrorText, L.NetworkFilter.Diagnostics.noError))
        #expect(model.lastErrorDate == nil)
        #expect(model.providerFailureText.map { isSame($0, L.NetworkFilter.Diagnostics.providerFailure(error)) } == true)
    }
    
    @Test
    func `Each provider failure explains itself with its own text`() {
        var texts = allFailures.map { L.NetworkFilter.Diagnostics.providerFailure($0) }
        texts.append(L.NetworkFilter.Diagnostics.unavailable)
        
        for (index, text) in texts.enumerated() {
            #expect(texts.firstIndex(of: text) == index)
        }
    }
    
    // MARK: - Sources fail on their own
    
    @Test(arguments: allFailures)
    func `A failed provider read does not hide the install state or the configuration`(error: ProviderDiagnosticsError) async {
        let (model, _, _, _) = makeModel(install: .success(.awaitingApproval), provider: .failure(error))
        
        await model.load()
        
        #expect(model.installState == .loaded(.awaitingApproval))
        #expect(isSame(model.installStateText, L.NetworkFilter.stateAwaitingApproval))
        #expect(model.configuration == .loaded(.saved(.make(providerBundleIdentifier: MockFilterConfigurationService.providerIdentifier, isEnabled: true))))
        #expect(isSame(model.configurationText, L.NetworkFilter.filteringStateOn))
        #expect(model.provider == .unavailable(error))
    }
    
    @Test
    func `A failed install state read does not hide the provider or the configuration`() async {
        let (model, _, _, _) = makeModel(install: .failure(.missingEntitlement), provider: .success(running(policy: .vendor(revision: 3))))
        
        await model.load()
        
        #expect(model.installState == .unavailable(.missingEntitlement))
        #expect(isSame(model.installStateText, L.NetworkFilter.Diagnostics.unavailable))
        #expect(isSame(model.configurationText, L.NetworkFilter.filteringStateOn))
        #expect(model.provider == .loaded(running(policy: .vendor(revision: 3))))
        #expect(model.policy == .vendor(revision: 3))
    }
    
    @Test
    func `A failed configuration read does not hide the install state or the provider`() async {
        let (model, _, _, _) = makeModel(configurationError: .permissionDenied)
        
        await model.load()
        
        #expect(model.configuration == .unavailable(.permissionDenied))
        #expect(isSame(model.configurationText, L.NetworkFilter.Diagnostics.unavailable))
        #expect(model.configurationFailureText != nil)
        #expect(model.installState == .loaded(.enabled))
        #expect(model.provider == .loaded(running()))
    }
    
    @Test
    func `Every source can fail at once and every row reads unavailable`() async {
        let (model, _, _, _) = makeModel(
            install: .failure(.unsupportedPlatform),
            configurationError: .unsupportedPlatform,
            provider: .failure(.unsupportedPlatform)
        )
        
        await model.load()
        
        #expect(isSame(model.installStateText, L.NetworkFilter.Diagnostics.unavailable))
        #expect(isSame(model.configurationText, L.NetworkFilter.Diagnostics.unavailable))
        #expect(isSame(model.providerStateText, L.NetworkFilter.Diagnostics.unavailable))
        #expect(isSame(model.policyText, L.NetworkFilter.Diagnostics.unavailable))
        #expect(isSame(model.lastErrorText, L.NetworkFilter.Diagnostics.unavailable))
        #expect(!model.isLoading)
    }
    
    @Test
    func `A readable configuration has no failure text`() async {
        let (model, _, _, _) = makeModel(configuration: .foreign)
        
        await model.load()
        
        #expect(isSame(model.configurationText, L.NetworkFilter.filteringStateForeign))
        #expect(model.configurationFailureText == nil)
    }
    
    @Test
    func `Every install state has its text`() async {
        let expectations: [(SystemExtensionInstallState, LocalizedStringKey)] = [
            (.notInstalled, L.NetworkFilter.stateNotInstalled),
            (.awaitingApproval, L.NetworkFilter.stateAwaitingApproval),
            (.enabled, L.NetworkFilter.stateEnabled),
            (.disabled, L.NetworkFilter.stateDisabled),
            (.uninstalling, L.NetworkFilter.stateUninstalling)
        ]
        for (state, text) in expectations {
            let (model, _, _, _) = makeModel(install: .success(state))
            
            await model.load()
            
            #expect(isSame(model.installStateText, text))
        }
    }
    
    // MARK: - Refresh
    
    @Test
    func `A load reads each source once`() async {
        let (model, system, filter, provider) = makeModel()
        
        await model.load()
        
        #expect(system.installStateCount == 1)
        #expect(filter.loadCount == 1)
        #expect(provider.fetchCount == 1)
    }
    
    @Test
    func `A refresh reads every source again`() async {
        let (model, system, filter, provider) = makeModel()
        
        await model.load()
        await model.load()
        await model.load()
        
        #expect(system.installStateCount == 3)
        #expect(filter.loadCount == 3)
        #expect(provider.fetchCount == 3)
    }
    
    @Test
    func `A refresh shows the new answers, not the earlier ones`() async {
        let (model, system, _, provider) = makeModel()
        await model.load()
        #expect(model.provider == .loaded(running()))
        
        provider.setResult(.success(stopped(lastError: .startFailed)))
        system.setInstallState(.success(.disabled))
        await model.load()
        
        #expect(model.provider == .loaded(stopped(lastError: .startFailed)))
        #expect(model.installState == .loaded(.disabled))
    }
    
    @Test
    func `A refresh that fails does not keep the earlier record, so a dead provider never reads as running`() async {
        let (model, _, _, provider) = makeModel()
        await model.load()
        #expect(model.policy == .baseline)
        
        provider.setResult(.failure(.notRunning))
        await model.load()
        
        #expect(model.provider == .unavailable(.notRunning))
        #expect(isSame(model.providerStateText, L.NetworkFilter.Diagnostics.unavailable))
        #expect(model.policy == nil)
        #expect(model.startedAt == nil)
    }
    
    @Test
    func `A refresh that recovers replaces the failure`() async {
        let (model, _, _, provider) = makeModel(provider: .failure(.timedOut))
        await model.load()
        #expect(model.providerFailureText != nil)
        
        provider.setResult(.success(running()))
        await model.load()
        
        #expect(model.provider == .loaded(running()))
        #expect(model.providerFailureText == nil)
    }
    
    @Test
    func `While a read runs the provider row is loading, not the earlier record`() async {
        let gated = GatedDiagnosticsService(result: .success(running(policy: .vendor(revision: 4))))
        let model = ProviderDiagnosticsViewModel(
            systemExtensionService: MockSystemExtensionService(),
            filterService: MockFilterConfigurationService(),
            providerService: gated
        )
        await model.load()
        #expect(model.policy == .vendor(revision: 4))
        
        gated.gateNextReads()
        gated.setResult(.failure(.timedOut))
        let refresh = Task { await model.load() }
        var reads = gated.reads.makeAsyncIterator()
        _ = await reads.next()
        // The system extension and filter reads run beside the gated one; each stores its own answer.
        while model.installState == .loading {
            await Task.yield()
        }
        
        #expect(model.isLoading)
        #expect(model.provider == .loading)
        #expect(model.policy == nil)
        #expect(isSame(model.providerStateText, L.NetworkFilter.Diagnostics.loading))
        #expect(isSame(model.lastErrorText, L.NetworkFilter.Diagnostics.loading))
        #expect(model.providerFailureText == nil)
        #expect(model.installState == .loaded(.notInstalled))
        
        gated.release()
        await refresh.value
        
        #expect(!model.isLoading)
        #expect(model.provider == .unavailable(.timedOut))
    }
    
    @Test
    func `A load while one runs does nothing`() async {
        let gated = GatedDiagnosticsService(result: .success(running()))
        let system = MockSystemExtensionService()
        let model = ProviderDiagnosticsViewModel(
            systemExtensionService: system,
            filterService: MockFilterConfigurationService(),
            providerService: gated
        )
        gated.gateNextReads()
        let first = Task { await model.load() }
        var reads = gated.reads.makeAsyncIterator()
        _ = await reads.next()
        
        await model.load()
        await model.load()
        
        #expect(gated.fetchCount == 1)
        #expect(system.installStateCount == 1)
        #expect(model.isLoading)
        
        gated.release()
        await first.value
        
        #expect(gated.fetchCount == 1)
        #expect(!model.isLoading)
        #expect(model.provider == .loaded(running()))
    }
    
    // MARK: - Container
    
    @Test
    func `A model over the testing container reads a healthy provider`() async {
        let container = AppContainer.testing()
        let model = ProviderDiagnosticsViewModel(
            systemExtensionService: container.systemExtensionService,
            filterService: container.filterConfigurationService,
            providerService: container.providerDiagnostics
        )
        
        await model.load()
        
        #expect(model.provider == .loaded(MockProviderDiagnosticsService.healthy))
        #expect(model.policy == .baseline)
    }
}
