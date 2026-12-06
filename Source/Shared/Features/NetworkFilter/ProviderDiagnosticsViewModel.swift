//
//  ProviderDiagnosticsViewModel.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SwiftUI
import WardAxisFilter

/// Shows what the app can learn about the NetworkFilter provider: the install state, the saved
/// configuration and the provider's own report (NET-006).
///
/// Trust boundary: TB2. Each source is read on its own and fails on its own: an unreadable
/// source shows as unavailable and never as a default, and a refresh clears every row first,
/// so no earlier answer reads as the current one. Nothing here sends a command to the extension.
@Observable @MainActor
final class ProviderDiagnosticsViewModel {
    /// One source's answer. `unavailable` carries the reason, which maps to fixed text.
    enum Reading<Value: Equatable & Sendable, Failure: Error & Equatable & Sendable>: Equatable, Sendable {
        case loading
        case loaded(Value)
        case unavailable(Failure)
    }
    
    /// What the policy row says. `deniesEveryFlow` is only for a running provider that holds no policy.
    enum PolicyText: Equatable {
        case baseline
        case vendor(revision: Int64)
        case deniesEveryFlow
        case notInEffect
    }
    
    private(set) var installState: Reading<SystemExtensionInstallState, SystemExtensionError> = .loading
    private(set) var configuration: Reading<FilterConfigurationState, FilterConfigurationError> = .loading
    private(set) var provider: Reading<ProviderDiagnostics, ProviderDiagnosticsError> = .loading
    private(set) var isLoading = false
    /// `false` until a load completes without being cancelled, so the screen reads again when it reappears.
    private(set) var hasLoaded = false
    
    private let systemExtensionService: any SystemExtensionServiceProtocol
    private let filterService: any FilterConfigurationServiceProtocol
    private let providerService: any ProviderDiagnosticsServiceProtocol
    
    init(
        systemExtensionService: any SystemExtensionServiceProtocol,
        filterService: any FilterConfigurationServiceProtocol,
        providerService: any ProviderDiagnosticsServiceProtocol
    ) {
        self.systemExtensionService = systemExtensionService
        self.filterService = filterService
        self.providerService = providerService
    }
    
    // MARK: - Loading
    
    /// Reads the three sources concurrently. Each source keeps its own answer. A call while a read runs does nothing.
    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        installState = .loading
        configuration = .loading
        provider = .loading
        
        async let install: Void = readInstallState()
        async let filter: Void = readConfiguration()
        async let providerRead: Void = readProvider()
        await install
        await filter
        await providerRead
        hasLoaded = !Task.isCancelled
    }
    
    /// Each read stores its own answer when it completes, so a fast source never waits for a slow one.
    /// A cancelled read stores nothing: its failure says the screen left, not that the source is unavailable.
    private func readInstallState() async {
        let reading = await Self.reading { () async throws(SystemExtensionError) -> SystemExtensionInstallState in
            try await self.systemExtensionService.installState()
        }
        if !Task.isCancelled {
            installState = reading
        }
    }
    
    private func readConfiguration() async {
        let reading = await Self.reading { () async throws(FilterConfigurationError) -> FilterConfigurationState in
            try await self.filterService.load()
        }
        if !Task.isCancelled {
            configuration = reading
        }
    }
    
    private func readProvider() async {
        let reading = await Self.reading { () async throws(ProviderDiagnosticsError) -> ProviderDiagnostics in
            try await self.providerService.fetch()
        }
        if !Task.isCancelled {
            provider = reading
        }
    }
    
    /// One source's answer. A failure is kept as its typed reason and never leaves the source empty.
    private static func reading<Value: Equatable & Sendable, Failure: Error & Equatable & Sendable>(
        _ operation: () async throws(Failure) -> Value
    ) async -> Reading<Value, Failure> {
        do throws(Failure) {
            return try await .loaded(operation())
        } catch {
            return .unavailable(error)
        }
    }
    
    // MARK: - Install state
    
    var installStateText: LocalizedStringKey {
        switch installState {
        case .loading: L.NetworkFilter.Diagnostics.loading
        case .unavailable: L.NetworkFilter.Diagnostics.unavailable
        case .loaded(let state): NetworkFilterStateText.install(state)
        }
    }
    
    // MARK: - Filter configuration
    
    var configurationText: LocalizedStringKey {
        switch configuration {
        case .loading: L.NetworkFilter.Diagnostics.loading
        case .unavailable: L.NetworkFilter.Diagnostics.unavailable
        case .loaded(let state): NetworkFilterStateText.filtering(state)
        }
    }
    
    /// Why the configuration could not be read; `nil` when it was read or is being read.
    var configurationFailureText: LocalizedStringKey? {
        guard case .unavailable(let error) = configuration else { return nil }
        return L.NetworkFilter.filteringFailure(NetworkFilterViewModel.FilteringFailureReason(error))
    }
    
    // MARK: - Provider
    
    /// Only a record that passed the decode reads as running or stopped.
    var providerStateText: LocalizedStringKey {
        switch provider {
        case .loading: L.NetworkFilter.Diagnostics.loading
        case .unavailable: L.NetworkFilter.Diagnostics.unavailable
        case .loaded(let record):
            switch record.state {
            case .running: L.NetworkFilter.Diagnostics.stateRunning
            case .stopped: L.NetworkFilter.Diagnostics.stateStopped
            }
        }
    }
    
    /// The policy a running provider enforces. A stopped one enforces nothing, so no policy is claimed.
    var policy: PolicyText? {
        guard case .loaded(let record) = provider else { return nil }
        guard record.state == .running else { return .notInEffect }
        return switch record.activePolicy {
        case .baseline: .baseline
        case .vendor(let revision): .vendor(revision: revision)
        case .none: .deniesEveryFlow
        }
    }
    
    var policyText: LocalizedStringKey {
        switch policy {
        case nil:
            switch provider {
            case .loading: L.NetworkFilter.Diagnostics.loading
            case .loaded, .unavailable: L.NetworkFilter.Diagnostics.unavailable
            }
        case .baseline: L.NetworkFilter.Diagnostics.policyBaseline
        case .vendor(let revision): L.NetworkFilter.Diagnostics.policyVendor(revision: revision)
        case .deniesEveryFlow: L.NetworkFilter.Diagnostics.policyDeniesEveryFlow
        case .notInEffect: L.NetworkFilter.Diagnostics.policyNotInEffect
        }
    }
    
    /// A running provider with no policy denies every flow; the screen marks it as a problem.
    var deniesEveryFlow: Bool {
        policy == .deniesEveryFlow
    }
    
    var startedAt: Date? {
        guard case .loaded(let record) = provider else { return nil }
        return record.startedAt
    }
    
    var lastErrorText: LocalizedStringKey {
        switch provider {
        case .loading: L.NetworkFilter.Diagnostics.loading
        case .unavailable: L.NetworkFilter.Diagnostics.unavailable
        case .loaded(let record):
            record.lastError.map { L.NetworkFilter.Diagnostics.providerError($0.kind) } ?? L.NetworkFilter.Diagnostics.noError
        }
    }
    
    var lastErrorDate: Date? {
        guard case .loaded(let record) = provider else { return nil }
        return record.lastError?.occurredAt
    }
    
    /// Why the provider's report could not be read; `nil` when it was read or is being read.
    var providerFailureText: LocalizedStringKey? {
        guard case .unavailable(let error) = provider else { return nil }
        return L.NetworkFilter.Diagnostics.providerFailure(error)
    }
}
