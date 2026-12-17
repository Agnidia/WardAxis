//
//  DNSProxyViewModelTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SwiftUI
import Testing
@testable import WardAxis

extension DNSProxyViewModel {
    /// Consent already recorded, so the cases that are not about consent reach the activation.
    convenience init(service: any SystemExtensionServiceProtocol, configurationService: any DNSProxyConfigurationServiceProtocol) {
        self.init(service: service, configurationService: configurationService, consent: MockConsentService(granted: [.dnsProxy]))
    }
}

/// Trust boundary: an enabled DNS proxy configuration sends every DNS query of the Mac
/// to a root extension. These tests pin the gates in front of it: the consent step, the
/// running extension, a configuration that was read, and a foreign configuration that is
/// never adopted.
@Suite("DNSProxyViewModel")
@MainActor
struct DNSProxyViewModelTests {
    private nonisolated static let own = DNSProxyConfiguration(providerBundleIdentifier: MockDNSProxyConfigurationService.providerIdentifier, isEnabled: true)
    private nonisolated static let ownOff = DNSProxyConfiguration(providerBundleIdentifier: MockDNSProxyConfigurationService.providerIdentifier, isEnabled: false)
    
    /// A view model whose extension reports `installState` and whose configuration has been read.
    private func makeModel(
        configuration: MockDNSProxyConfigurationService = MockDNSProxyConfigurationService(),
        installState: SystemExtensionInstallState? = .enabled,
        extensionService: MockSystemExtensionService = MockSystemExtensionService()
    ) async -> DNSProxyViewModel {
        extensionService.setInstallState(installState.map { .success($0) } ?? .failure(.unsupportedParentBundleLocation))
        let viewModel = DNSProxyViewModel(service: extensionService, configurationService: configuration)
        await viewModel.refreshInstallState()
        await viewModel.refreshConfiguration()
        return viewModel
    }
    
    // MARK: - Initial state
    
    @Test
    func `The view model gates its routing with its own component`() {
        let viewModel = DNSProxyViewModel(
            service: MockSystemExtensionService(),
            configurationService: MockDNSProxyConfigurationService(),
            consent: MockConsentService()
        )
        
        #expect(viewModel.consent.component == .dnsProxy)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A withdrawal elsewhere flips the review while the proxy stays on`() async throws {
        let configurationService = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        let store = MockConsentService(granted: [.dnsProxy])
        let viewModel = DNSProxyViewModel(
            service: MockSystemExtensionService(),
            configurationService: configurationService,
            consent: store
        )
        let monitor = Task { await viewModel.monitorConfiguration() }
        while store.subscriberCount == 0 || viewModel.configurationState == nil {
            await Task.yield()
        }
        #expect(!viewModel.needsConsentReview)
        
        try await store.withdraw(.dnsProxy)
        while !viewModel.needsConsentReview {
            await Task.yield()
        }
        
        #expect(viewModel.isProxyOn)
        monitor.cancel()
        await monitor.value
    }
    
    @Test
    func `Nothing is read, saved or requested at construction`() {
        let extensionService = MockSystemExtensionService()
        let configuration = MockDNSProxyConfigurationService()
        let viewModel = DNSProxyViewModel(service: extensionService, configurationService: configuration)
        
        #expect(viewModel.status == .idle)
        #expect(!viewModel.isBusy)
        #expect(viewModel.configurationState == nil)
        #expect(viewModel.routingStatus == .idle)
        #expect(viewModel.installState == nil)
        #expect(!viewModel.canEnableProxy)
        #expect(extensionService.activateCount == 0)
        #expect(configuration.savedValues.isEmpty)
        #expect(configuration.loadCount == 0)
    }
    
    // MARK: - Consent
    
    private func makeConsentModel(
        service: MockSystemExtensionService = MockSystemExtensionService(),
        configuration: MockDNSProxyConfigurationService = MockDNSProxyConfigurationService(),
        store: MockConsentService
    ) -> DNSProxyViewModel {
        DNSProxyViewModel(
            service: service,
            configurationService: configuration,
            consent: store
        )
    }
    
    @Test
    func `Without consent, asking to enable shows the consent screen and sends nothing`() async {
        let service = MockSystemExtensionService()
        let configuration = MockDNSProxyConfigurationService()
        let viewModel = makeConsentModel(service: service, configuration: configuration, store: MockConsentService())
        
        await viewModel.requestEnable()
        
        #expect(viewModel.consent.isPresented)
        #expect(service.activateCount == 0)
        #expect(viewModel.status == .idle)
        #expect(configuration.savedValues.isEmpty)
    }
    
    @Test
    func `Declining sends nothing and records nothing`() async {
        let service = MockSystemExtensionService()
        let store = MockConsentService()
        let viewModel = makeConsentModel(service: service, store: store)
        
        await viewModel.requestEnable()
        viewModel.consent.decline()
        
        #expect(!viewModel.consent.isPresented)
        #expect(service.activateCount == 0)
        #expect(store.events.isEmpty)
    }
    
    @Test
    func `Allowing records consent and sends one activation request`() async {
        let service = MockSystemExtensionService()
        let store = MockConsentService()
        let viewModel = makeConsentModel(service: service, store: store)
        
        await viewModel.requestEnable()
        await viewModel.consent.accept()
        
        #expect(store.events == [.grant(.dnsProxy)])
        #expect(service.activateCount == 1)
        #expect(viewModel.status == .activated)
    }
    
    @Test
    func `A consent that could not be saved activates nothing`() async {
        let service = MockSystemExtensionService()
        let viewModel = makeConsentModel(service: service, store: MockConsentService(error: .writeFailed))
        
        await viewModel.requestEnable()
        await viewModel.consent.accept()
        
        #expect(viewModel.consent.recordFailed)
        #expect(service.activateCount == 0)
    }
    
    @Test
    func `Existing consent activates without the consent screen`() async {
        let service = MockSystemExtensionService()
        let viewModel = makeConsentModel(service: service, store: MockConsentService(granted: [.dnsProxy]))
        
        await viewModel.requestEnable()
        
        #expect(!viewModel.consent.isPresented)
        #expect(service.activateCount == 1)
    }
    
    @Test
    func `Turning the proxy on without consent shows the consent screen and saves nothing`() async {
        let configuration = MockDNSProxyConfigurationService()
        let extensionService = MockSystemExtensionService()
        extensionService.setInstallState(.success(.enabled))
        let viewModel = makeConsentModel(service: extensionService, configuration: configuration, store: MockConsentService())
        await viewModel.refreshInstallState()
        await viewModel.refreshConfiguration()
        
        await viewModel.enableProxy()
        
        #expect(viewModel.consent.isPresented)
        #expect(configuration.savedValues.isEmpty)
        #expect(!viewModel.isProxyOn)
    }
    
    @Test
    func `Declining the consent screen saves no configuration`() async {
        let configuration = MockDNSProxyConfigurationService()
        let extensionService = MockSystemExtensionService()
        extensionService.setInstallState(.success(.enabled))
        let viewModel = makeConsentModel(service: extensionService, configuration: configuration, store: MockConsentService())
        await viewModel.refreshInstallState()
        await viewModel.refreshConfiguration()
        
        await viewModel.enableProxy()
        viewModel.consent.decline()
        
        #expect(configuration.savedValues.isEmpty)
    }
    
    @Test
    func `Allowing saves one enabled configuration`() async {
        let configuration = MockDNSProxyConfigurationService()
        let extensionService = MockSystemExtensionService()
        extensionService.setInstallState(.success(.enabled))
        let viewModel = makeConsentModel(service: extensionService, configuration: configuration, store: MockConsentService())
        await viewModel.refreshInstallState()
        await viewModel.refreshConfiguration()
        
        await viewModel.enableProxy()
        await viewModel.consent.accept()
        
        #expect(configuration.savedValues == [true])
        #expect(viewModel.isProxyOn)
    }
    
    @Test
    func `Turning the proxy off needs no consent`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        let extensionService = MockSystemExtensionService()
        extensionService.setInstallState(.success(.enabled))
        let viewModel = makeConsentModel(service: extensionService, configuration: configuration, store: MockConsentService())
        await viewModel.refreshInstallState()
        await viewModel.refreshConfiguration()
        
        await viewModel.disableProxy()
        
        #expect(!viewModel.consent.isPresented)
        #expect(configuration.savedValues == [false])
    }
    
    // MARK: - Consent review
    
    @Test(.timeLimit(.minutes(1)))
    func `A configuration that is on without consent needs a review, and its policy is still saved`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        configuration.policyDocument = Self.policyDocument
        let viewModel = makeConsentModel(configuration: configuration, store: MockConsentService())
        
        await monitorOnce(viewModel, configuration)
        
        #expect(viewModel.needsConsentReview)
        #expect(viewModel.isProxyOn)
        #expect(configuration.savedPolicies == [Self.policyDocument])
        #expect(!viewModel.consent.isPresented)
    }
    
    @Test
    func `A configuration that is on with consent needs no review`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        let viewModel = makeConsentModel(configuration: configuration, store: MockConsentService(granted: [.dnsProxy]))
        await viewModel.refreshConfiguration()
        
        await viewModel.consent.refresh()
        
        #expect(viewModel.isProxyOn)
        #expect(!viewModel.needsConsentReview)
    }
    
    @Test
    func `A configuration that is off needs no review`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.ownOff))
        let viewModel = makeConsentModel(configuration: configuration, store: MockConsentService())
        await viewModel.refreshConfiguration()
        
        await viewModel.consent.refresh()
        
        #expect(!viewModel.needsConsentReview)
    }
    
    @Test
    func `Reviewing and allowing records consent and changes nothing else`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        let store = MockConsentService()
        let viewModel = makeConsentModel(configuration: configuration, store: store)
        await viewModel.refreshConfiguration()
        await viewModel.consent.refresh()
        #expect(viewModel.needsConsentReview)
        
        viewModel.consent.review()
        await viewModel.consent.accept()
        
        #expect(store.events == [.grant(.dnsProxy)])
        #expect(!viewModel.needsConsentReview)
        #expect(configuration.savedValues.isEmpty)
    }
    
    @Test
    func `Activating the extension never saves a DNS configuration`() async {
        let configuration = MockDNSProxyConfigurationService()
        let viewModel = await makeModel(configuration: configuration, installState: .notInstalled)
        await viewModel.requestEnable()
        
        #expect(viewModel.status == .activated)
        #expect(configuration.savedValues.isEmpty)
        #expect(configuration.stored == .notConfigured)
    }
    
    @Test
    func `Reading the configuration never saves one`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.ownOff))
        let viewModel = await makeModel(configuration: configuration)
        
        await viewModel.refreshConfiguration()
        
        #expect(configuration.savedValues.isEmpty)
        #expect(!viewModel.isProxyOn)
    }
    
    @Test
    func `An enabled extension cannot be activated again`() async {
        let service = MockSystemExtensionService()
        let viewModel = await makeModel(installState: .enabled, extensionService: service)
        await viewModel.requestEnable()
        #expect(service.activateCount == 0)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `No second request is submitted before the OS answers the first`() async {
        let service = MockSystemExtensionService(activation: .init(events: [], finishes: false))
        let viewModel = DNSProxyViewModel(service: service, configurationService: MockDNSProxyConfigurationService())
        
        let first = Task { await viewModel.requestEnable() }
        while service.activateCount == 0 {
            await Task.yield()
        }
        #expect(viewModel.isBusy)
        await viewModel.requestEnable()
        await viewModel.disable()
        
        #expect(service.activateCount == 1)
        #expect(service.deactivateCount == 0)
        
        service.finishPending()
        await first.value
        #expect(viewModel.status == .failed(.endedWithoutResult))
    }
    
    // MARK: - Routing gates
    
    @Test(arguments: [
        (SystemExtensionInstallState?.none, false),
        (.notInstalled, false),
        (.awaitingApproval, false),
        (.disabled, false),
        (.uninstalling, false),
        (.enabled, true)
    ])
    func `Only a running extension can receive DNS queries`(state: SystemExtensionInstallState?, allowed: Bool) async {
        let configuration = MockDNSProxyConfigurationService()
        let viewModel = await makeModel(configuration: configuration, installState: state)
        
        #expect(viewModel.canEnableProxy == allowed)
        await viewModel.enableProxy()
        
        #expect(configuration.savedValues == (allowed ? [true] : []))
        #expect(viewModel.isProxyOn == allowed)
    }
    
    @Test
    func `The proxy cannot be enabled before the configuration is read`() async {
        let configuration = MockDNSProxyConfigurationService()
        let service = MockSystemExtensionService()
        service.setInstallState(.success(.enabled))
        let viewModel = DNSProxyViewModel(service: service, configurationService: configuration)
        await viewModel.refreshInstallState()
        
        #expect(viewModel.configurationState == nil)
        #expect(!viewModel.canEnableProxy)
        await viewModel.enableProxy()
        
        #expect(configuration.savedValues.isEmpty)
    }
    
    @Test
    func `The proxy cannot be enabled after a failed read`() async {
        let configuration = MockDNSProxyConfigurationService()
        configuration.loadError = .configurationStale
        let viewModel = await makeModel(configuration: configuration)
        
        #expect(viewModel.configurationState == nil)
        #expect(!viewModel.canEnableProxy)
        await viewModel.enableProxy()
        
        #expect(configuration.savedValues.isEmpty)
    }
    
    @Test
    func `A proxy that is on cannot be enabled again, and one that is off can`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        let viewModel = await makeModel(configuration: configuration)
        
        #expect(viewModel.isProxyOn)
        #expect(!viewModel.canEnableProxy)
        #expect(viewModel.canDisableProxy)
        
        await viewModel.disableProxy()
        
        #expect(!viewModel.isProxyOn)
        #expect(viewModel.canEnableProxy)
        #expect(!viewModel.canDisableProxy)
        #expect(configuration.savedValues == [false])
    }
    
    @Test(arguments: [SystemExtensionInstallState?.none, .notInstalled, .disabled, .uninstalling])
    func `The proxy can be turned off while the extension is not running`(state: SystemExtensionInstallState?) async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        let viewModel = await makeModel(configuration: configuration, installState: state)
        
        #expect(viewModel.canDisableProxy)
        await viewModel.disableProxy()
        
        #expect(configuration.savedValues == [false])
        #expect(!viewModel.isProxyOn)
    }
    
    @Test
    func `Turning off a proxy that is not on saves nothing`() async {
        let configuration = MockDNSProxyConfigurationService()
        let viewModel = await makeModel(configuration: configuration)
        
        await viewModel.disableProxy()
        
        #expect(configuration.savedValues.isEmpty)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `The proxy cannot be enabled while an extension removal waits for approval`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.ownOff))
        let service = MockSystemExtensionService(deactivation: .init(events: [.needsUserApproval], finishes: false))
        let viewModel = await makeModel(configuration: configuration, extensionService: service)
        
        let removal = Task { await viewModel.disable() }
        while viewModel.status != .needsApproval {
            await Task.yield()
        }
        
        // macOS still reports the extension enabled until the removal ends.
        #expect(viewModel.installState == .enabled)
        #expect(viewModel.configurationState == .notConfigured)
        #expect(!viewModel.canEnableProxy)
        await viewModel.enableProxy()
        #expect(configuration.savedValues.isEmpty)
        
        service.finishPending()
        await removal.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `One save at a time: the proxy and the removal wait for a pending save`() async {
        let configuration = MockDNSProxyConfigurationService()
        configuration.holdsSaves = true
        let service = MockSystemExtensionService()
        let viewModel = await makeModel(configuration: configuration, extensionService: service)
        
        let save = Task { await viewModel.enableProxy() }
        while !configuration.isSaveHeld {
            await Task.yield()
        }
        
        #expect(viewModel.routingStatus == .inProgress)
        #expect(!viewModel.canEnableProxy)
        #expect(!viewModel.canDisableProxy)
        #expect(!viewModel.canDisable)
        await viewModel.enableProxy()
        await viewModel.disableProxy()
        await viewModel.disable()
        #expect(service.deactivateCount == 0)
        
        configuration.releaseSave()
        await save.value
        
        #expect(configuration.savedValues == [true])
        #expect(viewModel.isProxyOn)
        #expect(viewModel.canDisable)
    }
    
    // MARK: - Removal
    
    @Test
    func `An unknown install state blocks the toggle and still allows removal`() async {
        let configuration = MockDNSProxyConfigurationService()
        let service = MockSystemExtensionService()
        let viewModel = await makeModel(configuration: configuration, installState: nil, extensionService: service)
        
        #expect(viewModel.installState == nil)
        #expect(!viewModel.canEnableProxy)
        #expect(viewModel.canDisable)
        
        await viewModel.disable()
        
        #expect(service.deactivateCount == 1)
        #expect(viewModel.status == .deactivated)
    }
    
    @Test
    func `Removing an extension that is not installed sends nothing`() async {
        let service = MockSystemExtensionService()
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        let viewModel = await makeModel(configuration: configuration, installState: .notInstalled, extensionService: service)
        
        await viewModel.disable()
        
        #expect(service.deactivateCount == 0)
        #expect(configuration.removeCount == 0)
        #expect(viewModel.status == .idle)
    }
    
    @Test
    func `Removing the extension removes the configuration first, and waits for it`() async {
        let log = CallLog()
        let inner = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        let configuration = LoggingConfigurationService(inner: inner, log: log)
        let service = LoggingExtensionService(inner: MockSystemExtensionService(), log: log)
        service.inner.setInstallState(.success(.enabled))
        let viewModel = DNSProxyViewModel(service: service, configurationService: configuration)
        await viewModel.refreshInstallState()
        await viewModel.refreshConfiguration()
        
        await viewModel.disable()
        
        #expect(log.events == ["config.remove.start", "config.remove.end", "extension.deactivate"])
        #expect(inner.stored == .notConfigured)
        #expect(viewModel.configurationState == .notConfigured)
        #expect(viewModel.status == .deactivated)
    }
    
    @Test
    func `A failed configuration removal still removes the extension`() async {
        let log = CallLog()
        let inner = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        inner.removeError = .configurationCannotBeRemoved
        let configuration = LoggingConfigurationService(inner: inner, log: log)
        let service = LoggingExtensionService(inner: MockSystemExtensionService(), log: log)
        service.inner.setInstallState(.success(.enabled))
        let viewModel = DNSProxyViewModel(service: service, configurationService: configuration)
        await viewModel.refreshInstallState()
        await viewModel.refreshConfiguration()
        
        await viewModel.disable()
        
        #expect(log.events == ["config.remove.start", "config.remove.failed", "extension.deactivate"])
        #expect(viewModel.status == .deactivated)
        #expect(viewModel.routingStatus == .failed(.configurationCannotBeRemoved))
        #expect(isSame(viewModel.routingFailureText, L.DNSProxy.routingFailure(.managedByProfile)))
        // The configuration is read again, so the tab shows what macOS still holds.
        #expect(viewModel.configurationState == .saved(Self.own))
    }
    
    @Test
    func `Removing the extension with no configuration removes nothing`() async {
        let configuration = MockDNSProxyConfigurationService()
        let service = MockSystemExtensionService()
        let viewModel = await makeModel(configuration: configuration, extensionService: service)
        
        await viewModel.disable()
        
        #expect(configuration.removeCount == 0)
        #expect(service.deactivateCount == 1)
    }
    
    @Test
    func `A configuration that was never read is still removed with the extension`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        let service = MockSystemExtensionService()
        service.setInstallState(.success(.enabled))
        let viewModel = DNSProxyViewModel(service: service, configurationService: configuration)
        await viewModel.refreshInstallState()
        #expect(viewModel.configurationState == nil)
        
        await viewModel.disable()
        
        // Fail closed: an unread state is not read as "no configuration".
        #expect(configuration.removeCount == 1)
        #expect(configuration.stored == .notConfigured)
        #expect(service.deactivateCount == 1)
    }
    
    /// `NEDNSProxyManager.shared()` holds only WardAxis's own configuration slot, so a foreign
    /// configuration is our slot naming a provider we did not review (ADR 0032 T2). Removing
    /// the extension must not leave lookups routed to that provider.
    @Test
    func `Removing the extension also removes a foreign configuration in our slot`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .foreign)
        let service = MockSystemExtensionService()
        let viewModel = await makeModel(configuration: configuration, extensionService: service)
        
        await viewModel.disable()
        
        #expect(configuration.removeCount == 1)
        #expect(configuration.stored == .notConfigured)
        #expect(service.deactivateCount == 1)
    }
    
    @Test
    func `A failed removal request is not hidden by the configuration step`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        let service = MockSystemExtensionService(deactivation: .init(events: [], error: .authorizationRequired))
        let viewModel = await makeModel(configuration: configuration, extensionService: service)
        
        await viewModel.disable()
        
        #expect(viewModel.status == .failed(.authorizationRequired))
        #expect(viewModel.routingStatus == .idle)
        #expect(viewModel.recoverySteps == L.DNSProxy.recoverySteps(.removalNeedsAdministrator))
    }
    
    // MARK: - Foreign configuration
    
    @Test
    func `A foreign configuration is never adopted`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .foreign)
        let viewModel = await makeModel(configuration: configuration)
        
        #expect(viewModel.configurationState == .foreign)
        #expect(!viewModel.isProxyOn)
        #expect(!viewModel.canEnableProxy)
        #expect(!viewModel.canDisableProxy)
        
        await viewModel.enableProxy()
        await viewModel.disableProxy()
        
        #expect(configuration.savedValues.isEmpty)
        #expect(configuration.stored == .foreign)
        #expect(viewModel.configurationState == .foreign)
        #expect(isSame(viewModel.configurationStateText, L.DNSProxy.routingStateForeign))
    }
    
    @Test
    func `A foreign configuration can only be removed`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .foreign)
        let viewModel = await makeModel(configuration: configuration)
        
        #expect(viewModel.canRemoveForeignConfiguration)
        await viewModel.removeForeignConfiguration()
        
        #expect(configuration.removeCount == 1)
        #expect(viewModel.configurationState == .notConfigured)
        #expect(viewModel.routingStatus == .idle)
        #expect(!viewModel.canRemoveForeignConfiguration)
    }
    
    @Test(arguments: [DNSProxyConfigurationState.notConfigured, .saved(own), .saved(ownOff)])
    func `The foreign removal never touches the app's own configuration`(stored: DNSProxyConfigurationState) async {
        let configuration = MockDNSProxyConfigurationService(stored: stored)
        let viewModel = await makeModel(configuration: configuration)
        
        #expect(!viewModel.canRemoveForeignConfiguration)
        await viewModel.removeForeignConfiguration()
        
        #expect(configuration.removeCount == 0)
        #expect(configuration.stored == stored)
    }
    
    @Test
    func `A foreign configuration that appears after the read is refused by the service`() async {
        let configuration = MockDNSProxyConfigurationService()
        let viewModel = await makeModel(configuration: configuration)
        #expect(viewModel.canEnableProxy)
        
        configuration.stored = .foreign
        await viewModel.enableProxy()
        
        #expect(configuration.savedValues.isEmpty)
        #expect(viewModel.routingStatus == .failed(.foreignConfiguration))
        #expect(isSame(viewModel.routingFailureText, L.DNSProxy.routingFailure(.removeForeign)))
        // The failure rereads the configuration, so the tab now offers only the removal.
        #expect(viewModel.configurationState == .foreign)
        #expect(viewModel.canRemoveForeignConfiguration)
        #expect(!viewModel.canEnableProxy)
    }
    
    @Test
    func `A failed foreign removal shows its remedy and keeps the foreign state`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .foreign)
        configuration.removeError = .configurationCannotBeRemoved
        let viewModel = await makeModel(configuration: configuration)
        
        await viewModel.removeForeignConfiguration()
        
        #expect(viewModel.routingStatus == .failed(.configurationCannotBeRemoved))
        #expect(isSame(viewModel.routingFailureText, L.DNSProxy.routingFailure(.managedByProfile)))
        #expect(viewModel.configurationState == .foreign)
    }
    
    // MARK: - Superseded requests
    
    @Test(.timeLimit(.minutes(1)), arguments: [nil, SystemExtensionError.requestSuperseded])
    func `A request awaiting approval can be replaced, and its late outcome is ignored`(lateOutcome: SystemExtensionError?) async {
        let service = MockSystemExtensionService(activation: .init(events: [.needsUserApproval], finishes: false))
        let viewModel = DNSProxyViewModel(service: service, configurationService: MockDNSProxyConfigurationService())
        
        let first = Task { await viewModel.requestEnable() }
        while viewModel.status != .needsApproval {
            await Task.yield()
        }
        #expect(!viewModel.isBusy)
        
        await viewModel.disable()
        #expect(viewModel.status == .deactivated)
        
        service.finishPending(throwing: lateOutcome)
        await first.value
        
        #expect(viewModel.status == .deactivated)
        #expect(service.activateCount == 1)
        #expect(service.deactivateCount == 1)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A late failure of a replaced request leaves no recovery steps behind`() async {
        let service = MockSystemExtensionService(activation: .init(events: [.needsUserApproval], finishes: false))
        let viewModel = DNSProxyViewModel(service: service, configurationService: MockDNSProxyConfigurationService())
        
        let first = Task { await viewModel.requestEnable() }
        while viewModel.status != .needsApproval {
            await Task.yield()
        }
        await viewModel.disable()
        service.finishPending(throwing: .codeSignatureInvalid)
        await first.value
        
        #expect(viewModel.status == .deactivated)
        #expect(!viewModel.showsRecovery)
    }
    
    // MARK: - Change notifications
    
    @Test(.timeLimit(.minutes(1)))
    func `A change made outside the app is read again`() async {
        let configuration = MockDNSProxyConfigurationService()
        let viewModel = DNSProxyViewModel(service: MockSystemExtensionService(), configurationService: configuration)
        
        let monitor = Task { await viewModel.monitorConfiguration() }
        while viewModel.configurationState == nil || configuration.observerCount == 0 {
            await Task.yield()
        }
        #expect(viewModel.configurationState == .notConfigured)
        
        configuration.emitChange(.saved(Self.own))
        while viewModel.configurationState != .saved(Self.own) {
            await Task.yield()
        }
        #expect(viewModel.isProxyOn)
        
        configuration.emitChange(.foreign)
        while viewModel.configurationState != .foreign {
            await Task.yield()
        }
        #expect(!viewModel.isProxyOn)
        #expect(!viewModel.canEnableProxy)
        
        monitor.cancel()
        await monitor.value
        #expect(configuration.savedValues.isEmpty)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A change that leaves the configuration unreadable clears the state`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        let viewModel = DNSProxyViewModel(service: MockSystemExtensionService(), configurationService: configuration)
        
        let monitor = Task { await viewModel.monitorConfiguration() }
        while viewModel.configurationState == nil || configuration.observerCount == 0 {
            await Task.yield()
        }
        configuration.loadError = .configurationInvalid
        configuration.emitChange(.saved(Self.own))
        while viewModel.configurationReadError == nil {
            await Task.yield()
        }
        
        #expect(viewModel.configurationState == nil)
        #expect(!viewModel.isProxyOn)
        
        monitor.cancel()
        await monitor.value
    }
    
    // MARK: - Policy at load
    
    private nonisolated static let policyDocument = Data("policy".utf8)
    
    /// Runs the monitor until its first read is done and the policy save that follows it has settled.
    private func monitorOnce(_ viewModel: DNSProxyViewModel, _ configuration: MockDNSProxyConfigurationService) async {
        let monitor = Task { await viewModel.monitorConfiguration() }
        while configuration.observerCount == 0 || (viewModel.configurationState == nil && viewModel.configurationReadError == nil) {
            await Task.yield()
        }
        for _ in 0..<20 {
            await Task.yield()
        }
        while viewModel.routingStatus == .inProgress {
            await Task.yield()
        }
        monitor.cancel()
        await monitor.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `At load an enabled proxy takes up a changed policy without a toggle`() async {
        let document = Self.policyDocument
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        configuration.policyDocument = document
        let viewModel = DNSProxyViewModel(service: MockSystemExtensionService(), configurationService: configuration)
        
        await monitorOnce(viewModel, configuration)
        
        #expect(configuration.savedPolicies == [document])
        #expect(configuration.savedValues.isEmpty)
        #expect(viewModel.routingStatus == .idle)
        #expect(viewModel.configurationState == .saved(DNSProxyConfiguration(
            providerBundleIdentifier: MockDNSProxyConfigurationService.providerIdentifier,
            isEnabled: true,
            policyDocument: document
        )))
    }
    
    @Test(.timeLimit(.minutes(1)), arguments: [
        DNSProxyConfigurationState.notConfigured,
        .foreign,
        .saved(DNSProxyConfiguration(providerBundleIdentifier: MockDNSProxyConfigurationService.providerIdentifier, isEnabled: false)),
        .saved(DNSProxyConfiguration(providerBundleIdentifier: MockDNSProxyConfigurationService.providerIdentifier, isEnabled: true, policyDocument: Self.policyDocument))
    ])
    func `At load a policy is never saved into a proxy that is off, foreign, absent or current`(stored: DNSProxyConfigurationState) async {
        let configuration = MockDNSProxyConfigurationService(stored: stored)
        configuration.policyDocument = Self.policyDocument
        let viewModel = DNSProxyViewModel(service: MockSystemExtensionService(), configurationService: configuration)
        
        await monitorOnce(viewModel, configuration)
        
        #expect(configuration.savedPolicies.isEmpty)
        #expect(configuration.savedValues.isEmpty)
        #expect(viewModel.configurationState == stored)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `At load a proxy that is on with no policy to save is left alone`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        let viewModel = DNSProxyViewModel(service: MockSystemExtensionService(), configurationService: configuration)
        
        await monitorOnce(viewModel, configuration)
        
        #expect(configuration.savedPolicies.isEmpty)
        #expect(viewModel.configurationState == .saved(Self.own))
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `At load a policy that was removed from the app is removed from the saved proxy`() async {
        let saved = DNSProxyConfiguration(
            providerBundleIdentifier: MockDNSProxyConfigurationService.providerIdentifier,
            isEnabled: true,
            policyDocument: Self.policyDocument
        )
        let configuration = MockDNSProxyConfigurationService(stored: .saved(saved))
        let viewModel = DNSProxyViewModel(service: MockSystemExtensionService(), configurationService: configuration)
        
        await monitorOnce(viewModel, configuration)
        
        #expect(configuration.savedPolicies == [nil])
        #expect(viewModel.configurationState == .saved(Self.own))
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A failed policy save shows a remedy and keeps the read state`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        configuration.policyDocument = Self.policyDocument
        configuration.saveError = .configurationInvalid
        let viewModel = DNSProxyViewModel(service: MockSystemExtensionService(), configurationService: configuration)
        
        await monitorOnce(viewModel, configuration)
        
        #expect(viewModel.routingStatus == .failed(.configurationInvalid))
        #expect(viewModel.configurationState == .saved(Self.own))
        #expect(viewModel.routingFailureText != nil)
        #expect(configuration.savedPolicies.isEmpty)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A configuration that cannot be read gets no policy save`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        configuration.policyDocument = Self.policyDocument
        configuration.loadError = .invalidIdentifier
        let viewModel = DNSProxyViewModel(service: MockSystemExtensionService(), configurationService: configuration)
        
        await monitorOnce(viewModel, configuration)
        
        #expect(viewModel.configurationState == nil)
        #expect(configuration.savedPolicies.isEmpty)
        #expect(configuration.stored == .saved(Self.own))
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A change made outside the app is read and saves no policy`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .notConfigured)
        configuration.policyDocument = Self.policyDocument
        let viewModel = DNSProxyViewModel(service: MockSystemExtensionService(), configurationService: configuration)
        let monitor = Task { await viewModel.monitorConfiguration() }
        while viewModel.configurationState == nil || configuration.observerCount == 0 {
            await Task.yield()
        }
        
        configuration.emitChange(.saved(Self.own))
        while viewModel.configurationState != .saved(Self.own) {
            await Task.yield()
        }
        for _ in 0..<20 {
            await Task.yield()
        }
        
        monitor.cancel()
        await monitor.value
        #expect(configuration.savedPolicies.isEmpty)
        #expect(configuration.stored == .saved(Self.own))
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `The policy save never enables a disabled proxy or touches a foreign one`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.ownOff))
        configuration.policyDocument = Self.policyDocument
        let viewModel = DNSProxyViewModel(service: MockSystemExtensionService(), configurationService: configuration)
        
        await monitorOnce(viewModel, configuration)
        configuration.stored = .foreign
        await monitorOnce(DNSProxyViewModel(service: MockSystemExtensionService(), configurationService: configuration), configuration)
        
        #expect(configuration.savedPolicies.isEmpty)
        #expect(configuration.savedValues.isEmpty)
        #expect(configuration.stored == .foreign)
    }
    
    @Test
    func `A failed read clears the state and shows a remedy, and a good read clears the remedy`() async {
        let configuration = MockDNSProxyConfigurationService(stored: .saved(Self.own))
        let viewModel = await makeModel(configuration: configuration)
        #expect(viewModel.isProxyOn)
        
        configuration.loadError = .invalidIdentifier
        await viewModel.refreshConfiguration()
        
        #expect(viewModel.configurationState == nil)
        #expect(!viewModel.isProxyOn)
        #expect(viewModel.configurationReadError == .invalidIdentifier)
        #expect(isSame(viewModel.routingFailureText, L.DNSProxy.routingFailure(.reinstall)))
        #expect(isSame(viewModel.configurationStateText, L.DNSProxy.routingStateUnknown))
        
        configuration.loadError = nil
        await viewModel.refreshConfiguration()
        
        #expect(viewModel.configurationReadError == nil)
        #expect(viewModel.routingFailureText == nil)
    }
    
    @Test
    func `A failed change wins over a failed read`() async {
        let configuration = MockDNSProxyConfigurationService()
        configuration.saveError = .configurationDisabled
        let viewModel = await makeModel(configuration: configuration)
        
        configuration.loadError = .configurationInvalid
        await viewModel.enableProxy()
        
        #expect(viewModel.routingStatus == .failed(.configurationDisabled))
        #expect(viewModel.configurationReadError == .configurationInvalid)
        #expect(isSame(viewModel.routingFailureText, L.DNSProxy.routingFailure(.tryAgain)))
    }
    
    // MARK: - Failure copy
    
    private nonisolated static let allConfigurationErrors: [DNSProxyConfigurationError] = [
        .unsupportedPlatform,
        .invalidIdentifier,
        .foreignConfiguration,
        .configurationInvalid,
        .configurationDisabled,
        .configurationStale,
        .configurationCannotBeRemoved,
        .unknown(code: 4242)
    ]
    
    @Test(arguments: [
        (DNSProxyConfigurationError.unsupportedPlatform, DNSProxyViewModel.RoutingFailureReason.unsupportedPlatform),
        (.invalidIdentifier, .reinstall),
        (.configurationInvalid, .reinstall),
        (.foreignConfiguration, .removeForeign),
        (.configurationDisabled, .tryAgain),
        (.configurationStale, .tryAgain),
        (.configurationCannotBeRemoved, .managedByProfile),
        (.unknown(code: 42), .unknown(code: 42))
    ])
    func `Every configuration error maps to a remedy the user can act on`(
        error: DNSProxyConfigurationError,
        expected: DNSProxyViewModel.RoutingFailureReason
    ) {
        #expect(DNSProxyViewModel.RoutingFailureReason(error) == expected)
    }
    
    @Test(arguments: allConfigurationErrors)
    func `A failed save reports a remedy, rereads the configuration and saves nothing`(error: DNSProxyConfigurationError) async {
        let configuration = MockDNSProxyConfigurationService()
        configuration.saveError = error
        let viewModel = await makeModel(configuration: configuration)
        let readsBefore = configuration.loadCount
        
        await viewModel.enableProxy()
        
        #expect(viewModel.routingStatus == .failed(error))
        #expect(isSame(viewModel.routingFailureText, L.DNSProxy.routingFailure(DNSProxyViewModel.RoutingFailureReason(error))))
        #expect(!viewModel.isProxyOn)
        #expect(configuration.loadCount == readsBefore + 1)
        #expect(configuration.savedValues.isEmpty)
    }
    
    @Test(arguments: allConfigurationErrors)
    func `The failure text is a catalog key, never an error name`(error: DNSProxyConfigurationError) async {
        let configuration = MockDNSProxyConfigurationService()
        configuration.saveError = error
        let viewModel = await makeModel(configuration: configuration)
        
        await viewModel.enableProxy()
        
        let text = String(describing: viewModel.routingFailureText)
        #expect(text.contains("dnsProxy.routing.failure."))
        #expect(!text.contains("DNSProxyConfigurationError"))
        #expect(!text.contains("NEDNSProxy"))
    }
    
    @Test(arguments: [
        (SystemExtensionError.forbiddenBySystemPolicy, [SystemExtensionLifecycleModel.RecoveryRemedy.blockedByPolicy]),
        (.authorizationRequired, [.needsAdministrator]),
        (.unsupportedParentBundleLocation, [.moveToApplications]),
        (.codeSignatureInvalid, [.reinstall]),
        (.extensionNotFound, [.reinstall]),
        (.invalidIdentifier, [.reinstall]),
        (.requestCanceled, []),
        (.unknown(code: 4242), [])
    ])
    func `A failed activation lists the DNS steps for its remedy and no OS error name`(
        error: SystemExtensionError,
        remedies: [SystemExtensionLifecycleModel.RecoveryRemedy]
    ) async {
        let service = MockSystemExtensionService(activation: .init(events: [], error: error))
        let viewModel = DNSProxyViewModel(service: service, configurationService: MockDNSProxyConfigurationService())
        
        await viewModel.requestEnable()
        
        #expect(viewModel.status == .failed(error))
        #expect(viewModel.recoverySteps == remedies.flatMap(L.DNSProxy.recoverySteps))
        #expect(viewModel.showsRecovery == !remedies.isEmpty)
        #expect(isSame(viewModel.statusText, L.NetworkFilter.failure(SystemExtensionLifecycleModel.FailureReason(error))))
        let text = String(describing: viewModel.statusText)
        #expect(!text.contains("SystemExtensionError"))
        #expect(!text.contains("OSSystemExtension"))
    }
    
    @Test
    func `The approval steps name the DNS switch, not the filter switch`() async {
        let service = MockSystemExtensionService(activation: .init(events: [.needsUserApproval], finishes: false))
        service.setInstallState(.success(.awaitingApproval))
        let viewModel = DNSProxyViewModel(service: service, configurationService: MockDNSProxyConfigurationService())
        
        let request = Task { await viewModel.requestEnable() }
        while viewModel.status != .needsApproval {
            await Task.yield()
        }
        await viewModel.refreshInstallState()
        
        #expect(viewModel.approvalState == .awaitingApproval)
        #expect(viewModel.recoverySteps == L.DNSProxy.recoverySteps(.awaitingApproval))
        #expect(viewModel.recoverySteps != L.NetworkFilter.recoverySteps(.awaitingApproval))
        #expect(viewModel.canOpenApprovalSettings)
        
        viewModel.openApprovalSettings()
        #expect(service.openApprovalSettingsCount == 1)
        #expect(service.activateCount == 1)
        
        service.finishPending()
        await request.value
    }
    
    @Test
    func `The settings link stays closed when the extension needs no approval`() async {
        let service = MockSystemExtensionService()
        let viewModel = await makeModel(installState: .enabled, extensionService: service)
        
        viewModel.openApprovalSettings()
        
        #expect(!viewModel.canOpenApprovalSettings)
        #expect(service.openApprovalSettingsCount == 0)
    }
    
    // MARK: - State text
    
    @Test
    func `Each configuration state has its own text`() async {
        let cases: [(DNSProxyConfigurationState?, LocalizedStringKey)] = [
            (nil, L.DNSProxy.routingStateUnknown),
            (.notConfigured, L.DNSProxy.routingStateNotConfigured),
            (.saved(Self.own), L.DNSProxy.routingStateOn),
            (.saved(Self.ownOff), L.DNSProxy.routingStateOff),
            (.foreign, L.DNSProxy.routingStateForeign)
        ]
        for (state, expected) in cases {
            let configuration = MockDNSProxyConfigurationService(stored: state ?? .notConfigured)
            configuration.loadError = state == nil ? .configurationStale : nil
            let viewModel = await makeModel(configuration: configuration)
            
            #expect(isSame(viewModel.configurationStateText, expected))
        }
    }
}

/// The app's retroactive `Hashable` and SwiftUI's own `==` make the operator ambiguous on two keys.
private func isSame(_ left: LocalizedStringKey?, _ right: LocalizedStringKey) -> Bool {
    left.map { String(describing: $0) } == String(describing: right)
}

// MARK: - Recording doubles

/// Records the order of calls across both services, which no single mock can show.
private final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    
    func record(_ event: String) {
        lock.withLock { recorded.append(event) }
    }
    
    var events: [String] {
        lock.withLock { recorded }
    }
}

private final class LoggingExtensionService: SystemExtensionServiceProtocol, @unchecked Sendable {
    let inner: MockSystemExtensionService
    private let log: CallLog
    
    init(inner: MockSystemExtensionService, log: CallLog) {
        self.inner = inner
        self.log = log
    }
    
    func activate() -> AsyncThrowingStream<SystemExtensionEvent, any Error> {
        log.record("extension.activate")
        return inner.activate()
    }
    
    func deactivate() -> AsyncThrowingStream<SystemExtensionEvent, any Error> {
        log.record("extension.deactivate")
        return inner.deactivate()
    }
    
    func installState() async throws(SystemExtensionError) -> SystemExtensionInstallState {
        try await inner.installState()
    }
    
    @MainActor
    func openApprovalSettings() {
        inner.openApprovalSettings()
    }
}

/// Yields inside `remove()`, so a caller that does not wait for it would log `deactivate` first.
@MainActor
private final class LoggingConfigurationService: DNSProxyConfigurationServiceProtocol {
    private let inner: MockDNSProxyConfigurationService
    private let log: CallLog
    
    init(inner: MockDNSProxyConfigurationService, log: CallLog) {
        self.inner = inner
        self.log = log
    }
    
    func load() async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        try await inner.load()
    }
    
    func setEnabled(_ isEnabled: Bool) async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        try await inner.setEnabled(isEnabled)
    }
    
    func savePolicy() async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState {
        try await inner.savePolicy()
    }
    
    func remove() async throws(DNSProxyConfigurationError) {
        log.record("config.remove.start")
        await Task.yield()
        do {
            try await inner.remove()
            log.record("config.remove.end")
        } catch {
            log.record("config.remove.failed")
            throw error
        }
    }
    
    func changes() -> AsyncStream<Void> {
        inner.changes()
    }
}
