//
//  URLFilterViewModelTests.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SwiftUI
import Testing
@testable import WardAxis

extension URLFilterViewModel {
    /// Consent already recorded, so the cases that are not about consent reach the activation.
    convenience init(service: any URLFilterConfigurationServiceProtocol, settleInterval: Duration = .seconds(1)) {
        self.init(service: service, consent: MockConsentService(granted: [.urlFilter]), settleInterval: settleInterval)
    }
}

/// Trust boundary: an enabled URL filter sends the host part of every URL the user opens to the system
/// filter. These tests pin the gates in front of it: only the user's own action enables it, only with a
/// configuration that was read and PIR settings the build carries, and a foreign configuration is never
/// adopted. The screen shows counts only.
@Suite("URLFilterViewModel")
@MainActor
struct URLFilterViewModelTests {
    private nonisolated static let on = URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .running, lastDisconnectError: nil)
    private nonisolated static let off = URLFilterConfiguration(isEnabled: false, shouldFailClosed: true, status: .stopped, lastDisconnectError: nil)
    
    /// A view model whose configuration has been read.
    private func makeModel(_ service: MockURLFilterConfigurationService = MockURLFilterConfigurationService()) async -> URLFilterViewModel {
        let model = URLFilterViewModel(service: service, settleInterval: .zero)
        await model.refreshConfiguration()
        return model
    }
    
    // MARK: - Initial state
    
    @Test
    func `The view model gates its filter with its own component`() {
        let viewModel = URLFilterViewModel(
            service: MockURLFilterConfigurationService(),
            consent: MockConsentService()
        )
        
        #expect(viewModel.consent.component == .urlFilter)
    }
    
    @Test
    func `Nothing is read, saved or requested at construction`() {
        let service = MockURLFilterConfigurationService()
        let model = URLFilterViewModel(service: service)
        
        #expect(model.configurationState == nil)
        #expect(model.changeStatus == .idle)
        #expect(!model.isFilterOn)
        #expect(!model.canEnable)
        #expect(!model.canDisable)
        #expect(!model.canRemoveForeignConfiguration)
        #expect(service.loadCount == 0)
        #expect(service.savedValues.isEmpty)
        #expect(service.savePolicyCount == 0)
    }
    
    // MARK: - Consent
    
    @Test
    func `Reading the configuration never saves or enables anything`() async {
        let service = MockURLFilterConfigurationService(stored: .saved(Self.off))
        let model = await makeModel(service)
        
        #expect(model.configurationState == .saved(Self.off))
        #expect(service.savedValues.isEmpty)
        #expect(service.savePolicyCount == 0)
        #expect(!model.isFilterOn)
    }
    
    @Test
    func `Nothing but the user's enable turns the filter on`() async {
        let service = MockURLFilterConfigurationService(stored: .saved(Self.off))
        let model = await makeModel(service)
        
        await model.disable()
        await model.removeForeignConfiguration()
        #expect(service.savedValues.isEmpty)
        
        await model.enable()
        
        #expect(service.savedValues == [true])
        #expect(model.isFilterOn)
        #expect(model.changeStatus == .idle)
    }
    
    @Test
    func `Turning on creates the configuration when none exists`() async {
        let service = MockURLFilterConfigurationService()
        let model = await makeModel(service)
        
        #expect(model.canEnable)
        await model.enable()
        
        #expect(model.configurationState == .saved(MockURLFilterConfigurationService.ownEnabled))
        #expect(service.savedValues == [true])
    }
    
    @Test
    func `Turning off saves a disabled configuration`() async {
        let service = MockURLFilterConfigurationService(stored: .saved(Self.on))
        let model = await makeModel(service)
        
        #expect(model.canDisable)
        await model.disable()
        
        #expect(!model.isFilterOn)
        #expect(service.savedValues == [false])
    }
    
    // MARK: - Consent gate
    
    private func makeConsentModel(
        _ service: MockURLFilterConfigurationService = MockURLFilterConfigurationService(),
        store: MockConsentService
    ) async -> URLFilterViewModel {
        let model = URLFilterViewModel(
            service: service,
            consent: store,
            settleInterval: .zero
        )
        await model.refreshConfiguration()
        return model
    }
    
    @Test
    func `Without consent, enabling shows the consent screen and saves nothing`() async {
        let service = MockURLFilterConfigurationService()
        let model = await makeConsentModel(service, store: MockConsentService())
        
        await model.enable()
        
        #expect(model.consent.isPresented)
        #expect(service.savedValues.isEmpty)
        #expect(!model.isFilterOn)
    }
    
    @Test
    func `Declining saves nothing and records nothing`() async {
        let service = MockURLFilterConfigurationService()
        let store = MockConsentService()
        let model = await makeConsentModel(service, store: store)
        
        await model.enable()
        model.consent.decline()
        
        #expect(!model.consent.isPresented)
        #expect(service.savedValues.isEmpty)
        #expect(store.events.isEmpty)
    }
    
    @Test
    func `Allowing records consent and saves one enabled configuration`() async {
        let service = MockURLFilterConfigurationService()
        let store = MockConsentService()
        let model = await makeConsentModel(service, store: store)
        
        await model.enable()
        await model.consent.accept()
        
        #expect(store.events == [.grant(.urlFilter)])
        #expect(service.savedValues == [true])
        #expect(model.isFilterOn)
    }
    
    @Test
    func `A consent that could not be saved enables nothing`() async {
        let service = MockURLFilterConfigurationService()
        let model = await makeConsentModel(service, store: MockConsentService(error: .writeFailed))
        
        await model.enable()
        await model.consent.accept()
        
        #expect(model.consent.recordFailed)
        #expect(service.savedValues.isEmpty)
    }
    
    @Test
    func `Existing consent enables without the consent screen`() async {
        let service = MockURLFilterConfigurationService()
        let model = await makeConsentModel(service, store: MockConsentService(granted: [.urlFilter]))
        
        await model.enable()
        
        #expect(!model.consent.isPresented)
        #expect(service.savedValues == [true])
    }
    
    @Test
    func `Consent for another component does not enable the filter`() async {
        let service = MockURLFilterConfigurationService()
        let model = await makeConsentModel(service, store: MockConsentService(granted: [.dnsProxy, .networkFilter]))
        
        await model.enable()
        
        #expect(model.consent.isPresented)
        #expect(service.savedValues.isEmpty)
    }
    
    @Test
    func `Turning off and removing a foreign configuration need no consent`() async {
        let enabled = MockURLFilterConfigurationService(stored: .saved(Self.on))
        let enabledModel = await makeConsentModel(enabled, store: MockConsentService())
        let foreign = MockURLFilterConfigurationService(stored: .foreign)
        let foreignModel = await makeConsentModel(foreign, store: MockConsentService())
        
        await enabledModel.disable()
        await foreignModel.removeForeignConfiguration()
        
        #expect(!enabledModel.consent.isPresented)
        #expect(enabled.savedValues == [false])
        #expect(!foreignModel.consent.isPresented)
        #expect(foreign.removeCount == 1)
    }
    
    // MARK: - Consent review
    
    @Test(.timeLimit(.minutes(1)))
    func `A filter that is on without consent needs a review, and its policy is still saved`() async {
        let service = MockURLFilterConfigurationService(stored: .saved(Self.on))
        let model = URLFilterViewModel(
            service: service,
            consent: MockConsentService(),
            settleInterval: .zero
        )
        
        await monitorOnce(model, service)
        
        #expect(model.needsConsentReview)
        #expect(model.isFilterOn)
        #expect(service.savePolicyCount == 1)
        #expect(service.savedValues.isEmpty)
        #expect(!model.consent.isPresented)
    }
    
    @Test
    func `A filter that is on with consent needs no review`() async {
        let service = MockURLFilterConfigurationService(stored: .saved(Self.on))
        let model = await makeConsentModel(service, store: MockConsentService(granted: [.urlFilter]))
        
        await model.consent.refresh()
        
        #expect(model.isFilterOn)
        #expect(!model.needsConsentReview)
    }
    
    @Test
    func `A filter that is off needs no review`() async {
        let service = MockURLFilterConfigurationService(stored: .saved(Self.off))
        let model = await makeConsentModel(service, store: MockConsentService())
        
        await model.consent.refresh()
        
        #expect(!model.needsConsentReview)
    }
    
    @Test
    func `Reviewing and allowing records consent and changes nothing else`() async {
        let service = MockURLFilterConfigurationService(stored: .saved(Self.on))
        let store = MockConsentService()
        let model = await makeConsentModel(service, store: store)
        await model.consent.refresh()
        #expect(model.needsConsentReview)
        
        model.consent.review()
        await model.consent.accept()
        
        #expect(store.events == [.grant(.urlFilter)])
        #expect(!model.needsConsentReview)
        #expect(service.savedValues.isEmpty)
    }
    
    // MARK: - Gates
    
    @Test
    func `Enabling needs a read configuration`() async {
        let service = MockURLFilterConfigurationService()
        let model = URLFilterViewModel(service: service, settleInterval: .zero)
        
        await model.enable()
        
        #expect(service.savedValues.isEmpty)
        #expect(model.changeStatus == .idle)
    }
    
    @Test
    func `Enabling needs the PIR settings of the build`() async {
        let service = MockURLFilterConfigurationService(isPIRConfigured: false)
        let model = await makeModel(service)
        
        #expect(!model.isPIRConfigured)
        #expect(!model.canEnable)
        await model.enable()
        
        #expect(service.savedValues.isEmpty)
        #expect(model.changeStatus == .idle)
    }
    
    @Test
    func `A filter that is on cannot be enabled again, and an off one cannot be disabled`() async {
        let onModel = await makeModel(MockURLFilterConfigurationService(stored: .saved(Self.on)))
        let offModel = await makeModel(MockURLFilterConfigurationService(stored: .saved(Self.off)))
        
        #expect(!onModel.canEnable)
        #expect(onModel.canDisable)
        #expect(offModel.canEnable)
        #expect(!offModel.canDisable)
    }
    
    @Test
    func `A foreign configuration is never adopted, only removed`() async {
        let service = MockURLFilterConfigurationService(stored: .foreign)
        let model = await makeModel(service)
        
        #expect(!model.canEnable)
        #expect(!model.canDisable)
        #expect(model.canRemoveForeignConfiguration)
        await model.enable()
        await model.disable()
        #expect(service.savedValues.isEmpty)
        #expect(service.stored == .foreign)
        
        await model.removeForeignConfiguration()
        
        #expect(service.removeCount == 1)
        #expect(model.configurationState == .notConfigured)
        #expect(!model.canRemoveForeignConfiguration)
    }
    
    @Test
    func `Only a foreign configuration can be removed from the screen`() async {
        for stored in [URLFilterConfigurationState.notConfigured, .saved(Self.on), .saved(Self.off)] {
            let service = MockURLFilterConfigurationService(stored: stored)
            let model = await makeModel(service)
            
            await model.removeForeignConfiguration()
            
            #expect(service.removeCount == 0)
        }
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A change that waits for the system prompt blocks the next one`() async {
        let service = MockURLFilterConfigurationService()
        service.holdsSaves = true
        let model = await makeModel(service)
        
        let first = Task { await model.enable() }
        while !service.isSaveHeld {
            await Task.yield()
        }
        
        #expect(model.changeStatus == .inProgress)
        #expect(!model.canEnable)
        #expect(!model.canDisable)
        await model.enable()
        #expect(service.savedValues.isEmpty)
        
        service.releaseSave()
        await first.value
        
        #expect(service.savedValues == [true])
        #expect(model.changeStatus == .idle)
    }
    
    // MARK: - Failures
    
    @Test
    func `A refused change is reported, leaves the state read again and saves nothing`() async {
        let service = MockURLFilterConfigurationService()
        service.saveError = .permissionDenied
        let model = await makeModel(service)
        
        await model.enable()
        
        #expect(model.changeStatus == .failed(.permissionDenied))
        #expect(model.failureText != nil)
        #expect(model.configurationState == .notConfigured)
        #expect(!model.isFilterOn)
        #expect(service.savedValues.isEmpty)
        #expect(service.loadCount == 2)
    }
    
    @Test
    func `A later successful change clears the failure`() async {
        let service = MockURLFilterConfigurationService()
        service.saveError = .configurationStale
        let model = await makeModel(service)
        await model.enable()
        
        service.saveError = nil
        await model.enable()
        
        #expect(model.changeStatus == .idle)
        #expect(model.failureText == nil)
        #expect(model.isFilterOn)
    }
    
    @Test
    func `A failed read clears the state and blocks every change`() async {
        let service = MockURLFilterConfigurationService(stored: .saved(Self.on))
        service.loadError = .configurationInvalid
        let model = await makeModel(service)
        
        #expect(model.configurationState == nil)
        #expect(model.configurationReadError == .configurationInvalid)
        #expect(model.failureText != nil)
        #expect(!model.canEnable)
        #expect(!model.canDisable)
        #expect(!model.isFilterOn)
        
        service.loadError = nil
        await model.refreshConfiguration()
        
        #expect(model.configurationReadError == nil)
        #expect(model.failureText == nil)
        #expect(model.isFilterOn)
    }
    
    @Test(arguments: [
        (URLFilterConfigurationError.unsupportedPlatform, URLFilterViewModel.FailureReason.unsupportedPlatform),
        (.pirNotConfigured, .pirSetup),
        (.pirInvalid, .pirSetup),
        (.serverSetupIncomplete, .pirSetup),
        (.invalidIdentifier, .reinstall),
        (.configurationInvalid, .reinstall),
        (.extensionUnavailable, .reinstall),
        (.foreignConfiguration, .removeForeign),
        (.permissionDenied, .permissionDenied),
        (.configurationDisabled, .tryAgain),
        (.configurationStale, .tryAgain),
        (.internalError, .tryAgain),
        (.configurationCannotBeRemoved, .managedByProfile),
        (.policyNotWritten, .policyUnavailable),
        (.policyNotWithdrawn, .policyUnavailable),
        (.policyRefused, .policyRefused),
        (.unknown(code: 7), .unknown(code: 7))
    ])
    func `Each error maps to what the user can do about it`(error: URLFilterConfigurationError, reason: URLFilterViewModel.FailureReason) {
        #expect(URLFilterViewModel.FailureReason(error) == reason)
    }
    
    // MARK: - Status
    
    @Test
    func `The system status shows only for the app's own configuration`() async {
        let own = await makeModel(MockURLFilterConfigurationService(stored: .saved(Self.on)))
        let foreign = await makeModel(MockURLFilterConfigurationService(stored: .foreign))
        let none = await makeModel()
        
        #expect(own.statusText != nil)
        #expect(foreign.statusText == nil)
        #expect(none.statusText == nil)
    }
    
    @Test
    func `A stop after an error shows only while the filter is meant to run`() async {
        func model(_ configuration: URLFilterConfiguration) async -> URLFilterViewModel {
            await makeModel(MockURLFilterConfigurationService(stored: .saved(configuration)))
        }
        
        let stopped = await model(URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .stopped, lastDisconnectError: .serverSetupIncomplete))
        let running = await model(URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .running, lastDisconnectError: .serverSetupIncomplete))
        let off = await model(URLFilterConfiguration(isEnabled: false, shouldFailClosed: true, status: .stopped, lastDisconnectError: .serverSetupIncomplete))
        let clean = await model(Self.on)
        
        #expect(stopped.showsLastError)
        #expect(!running.showsLastError)
        #expect(!off.showsLastError)
        #expect(!clean.showsLastError)
    }
    
    @Test
    func `A status that is still changing is read again without a reload, at most five times`() async {
        let starting = URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .starting, lastDisconnectError: nil)
        let service = MockURLFilterConfigurationService(stored: .saved(starting))
        let model = await makeModel(service)
        #expect(service.loadCount == 1)
        
        await model.settleStatus()
        
        #expect(service.loadCount == 1)
        #expect(service.loadedStateCount == URLFilterViewModel.settleAttempts)
    }
    
    @Test
    func `A status that settles stops the reads`() async {
        let starting = URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .starting, lastDisconnectError: nil)
        let service = MockURLFilterConfigurationService(stored: .saved(starting))
        service.onLoadedState = { count in
            if count == 2 {
                service.loadedCopy = .saved(Self.on)
            }
        }
        let model = await makeModel(service)
        
        await model.settleStatus()
        
        #expect(service.loadedStateCount == 2)
        #expect(service.loadCount == 1)
        #expect(model.configurationState == .saved(Self.on))
    }
    
    @Test
    func `A settled status is not read again`() async {
        let service = MockURLFilterConfigurationService(stored: .saved(Self.on))
        let model = await makeModel(service)
        
        await model.settleStatus()
        
        #expect(service.loadCount == 1)
        #expect(service.loadedStateCount == 0)
    }
    
    @Test
    func `An invalid status on an enabled filter is the reload reset and settles to the later value`() async {
        let invalid = URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .invalid, lastDisconnectError: nil)
        let service = MockURLFilterConfigurationService(stored: .saved(invalid))
        service.onLoadedState = { count in
            if count == 2 {
                service.loadedCopy = .saved(Self.on)
            }
        }
        let model = await makeModel(service)
        
        await model.settleStatus()
        
        #expect(service.loadedStateCount == 2)
        #expect(service.loadCount == 1)
        #expect(model.configurationState == .saved(Self.on))
    }
    
    @Test
    func `An invalid status that never settles is read at most five times`() async {
        let invalid = URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .invalid, lastDisconnectError: nil)
        let service = MockURLFilterConfigurationService(stored: .saved(invalid))
        let model = await makeModel(service)
        
        await model.settleStatus()
        
        #expect(service.loadedStateCount == URLFilterViewModel.settleAttempts)
        #expect(service.loadCount == 1)
    }
    
    @Test
    func `An invalid status on a disabled filter is not polled`() async {
        let invalid = URLFilterConfiguration(isEnabled: false, shouldFailClosed: true, status: .invalid, lastDisconnectError: nil)
        let service = MockURLFilterConfigurationService(stored: .saved(invalid))
        let model = await makeModel(service)
        
        await model.settleStatus()
        
        #expect(service.loadedStateCount == 0)
        #expect(service.loadCount == 1)
    }
    
    @Test
    func `A status read that fails clears the state and reports the cause`() async {
        let service = MockURLFilterConfigurationService(stored: .saved(Self.on))
        let model = await makeModel(service)
        service.loadedStateError = .internalError
        
        await model.refreshStatus()
        
        #expect(model.configurationState == nil)
        #expect(model.configurationReadError == .internalError)
        #expect(!model.canEnable)
        #expect(service.loadCount == 1)
    }
    
    // MARK: - Policy coverage
    
    @Test
    func `The screen lists counts for a compiled policy`() async {
        let service = MockURLFilterConfigurationService(policyCoverage: .compiled(keywordCount: 3, skippedRuleCount: 2, defaultDenyNotExpressible: true))
        let model = await makeModel(service)
        
        #expect(model.coverageNotes == [.keywords(3), .skippedRules(2), .defaultDeny])
    }
    
    @Test
    func `A clean policy lists only its domain count`() async {
        let service = MockURLFilterConfigurationService(policyCoverage: .compiled(keywordCount: 0, skippedRuleCount: 0, defaultDenyNotExpressible: false))
        let model = await makeModel(service)
        
        #expect(model.coverageNotes == [.keywords(0)])
    }
    
    @Test
    func `No policy and a refused policy say the filter blocks nothing`() async {
        let none = await makeModel(MockURLFilterConfigurationService(policyCoverage: .noPolicy))
        let refused = await makeModel(MockURLFilterConfigurationService(policyCoverage: .refused))
        
        #expect(none.coverageNotes == [.noPolicy])
        #expect(refused.coverageNotes == [.refused])
    }
    
    // MARK: - Policy gate
    
    @Test(arguments: [
        URLFilterPolicyCoverage.noPolicy,
        .refused,
        .compiled(keywordCount: 0, skippedRuleCount: 2, defaultDenyNotExpressible: true)
    ])
    func `A policy that blocks no domain keeps the switch disabled and says why`(coverage: URLFilterPolicyCoverage) async {
        let model = await makeModel(MockURLFilterConfigurationService(policyCoverage: coverage))
        
        #expect(!model.canEnable)
        #expect(model.enableBlockedText != nil)
    }
    
    @Test
    func `A policy with a domain to block lets the switch turn on and shows no reason`() async {
        let model = await makeModel(MockURLFilterConfigurationService(
            policyCoverage: .compiled(keywordCount: 1, skippedRuleCount: 0, defaultDenyNotExpressible: false)
        ))
        
        #expect(model.canEnable)
        #expect(model.enableBlockedText == nil)
    }
    
    @Test
    func `Enabling does nothing without a domain to block`() async {
        let service = MockURLFilterConfigurationService(policyCoverage: .noPolicy)
        let model = await makeModel(service)
        
        await model.enable()
        
        #expect(service.savedValues.isEmpty)
        #expect(!model.isFilterOn)
    }
    
    @Test
    func `A filter that is already on can still be turned off without a domain to block`() async {
        let service = MockURLFilterConfigurationService(stored: .saved(Self.on), policyCoverage: .noPolicy)
        let model = await makeModel(service)
        
        #expect(model.canDisable)
        #expect(model.enableBlockedText == nil)
        await model.disable()
        #expect(service.savedValues == [false])
    }
    
    @Test
    func `The policy reason does not hide the real one: a foreign configuration or no PIR settings show none`() async {
        let foreign = await makeModel(MockURLFilterConfigurationService(stored: .foreign, policyCoverage: .noPolicy))
        let noPIR = await makeModel(MockURLFilterConfigurationService(isPIRConfigured: false, policyCoverage: .noPolicy))
        
        #expect(foreign.enableBlockedText == nil)
        #expect(noPIR.enableBlockedText == nil)
    }
    
    // MARK: - Monitor
    
    /// Runs the monitor until its first read is done and the policy save that follows has settled.
    private func monitorOnce(_ model: URLFilterViewModel, _ service: MockURLFilterConfigurationService) async {
        let monitor = Task { await model.monitorConfiguration() }
        while service.observerCount == 0 || (model.configurationState == nil && model.configurationReadError == nil) {
            await Task.yield()
        }
        for _ in 0..<20 {
            await Task.yield()
        }
        while model.changeStatus == .inProgress {
            await Task.yield()
        }
        monitor.cancel()
        await monitor.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `At load an enabled filter takes up the policy without a toggle`() async {
        let service = MockURLFilterConfigurationService(stored: .saved(Self.on))
        let model = URLFilterViewModel(service: service, settleInterval: .zero)
        
        await monitorOnce(model, service)
        
        #expect(service.savePolicyCount == 1)
        #expect(service.savedValues.isEmpty)
        #expect(model.changeStatus == .idle)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `At load a disabled, foreign or missing configuration saves no policy and is never enabled`() async {
        for stored in [URLFilterConfigurationState.saved(Self.off), .foreign, .notConfigured] {
            let service = MockURLFilterConfigurationService(stored: stored)
            let model = URLFilterViewModel(service: service, settleInterval: .zero)
            
            await monitorOnce(model, service)
            
            #expect(service.savePolicyCount == 0)
            #expect(service.savedValues.isEmpty)
            #expect(service.stored == stored)
        }
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A policy save that fails is reported and does not turn the filter off`() async {
        let service = MockURLFilterConfigurationService(stored: .saved(Self.on))
        service.saveError = .policyNotWritten
        let model = URLFilterViewModel(service: service, settleInterval: .zero)
        
        await monitorOnce(model, service)
        
        #expect(model.changeStatus == .failed(.policyNotWritten))
        #expect(model.isFilterOn)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A change made outside the app is read again and saves no policy`() async {
        let service = MockURLFilterConfigurationService()
        let model = URLFilterViewModel(service: service, settleInterval: .zero)
        
        let monitor = Task { await model.monitorConfiguration() }
        while model.configurationState == nil || service.observerCount == 0 {
            await Task.yield()
        }
        #expect(model.configurationState == .notConfigured)
        
        service.emitChange(.saved(Self.on))
        while model.configurationState != .saved(Self.on) {
            await Task.yield()
        }
        #expect(model.isFilterOn)
        
        service.emitChange(.foreign)
        while model.configurationState != .foreign {
            await Task.yield()
        }
        #expect(!model.isFilterOn)
        #expect(!model.canEnable)
        
        monitor.cancel()
        await monitor.value
        #expect(service.savedValues.isEmpty)
        #expect(service.savePolicyCount == 0)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A status change is read without a reload`() async {
        let service = MockURLFilterConfigurationService(stored: .saved(Self.on))
        let model = URLFilterViewModel(service: service, settleInterval: .zero)
        
        let monitor = Task { await model.monitorConfiguration() }
        while model.configurationState == nil || service.observerCount == 0 {
            await Task.yield()
        }
        while model.changeStatus == .inProgress || service.savePolicyCount == 0 {
            await Task.yield()
        }
        let loads = service.loadCount
        let stopped = URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .stopped, lastDisconnectError: nil)
        
        service.emitStatusChange(to: .stopped)
        while model.configurationState != .saved(stopped) {
            await Task.yield()
        }
        
        #expect(service.loadCount == loads)
        #expect(service.loadedStateCount == 1)
        monitor.cancel()
        await monitor.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A configuration change reloads once and, when the status is settled, reads nothing else`() async {
        let service = MockURLFilterConfigurationService()
        let model = URLFilterViewModel(service: service, settleInterval: .zero)
        
        let monitor = Task { await model.monitorConfiguration() }
        while model.configurationState == nil || service.observerCount == 0 {
            await Task.yield()
        }
        let loads = service.loadCount
        
        service.emitChange(.saved(Self.on))
        while model.configurationState != .saved(Self.on) {
            await Task.yield()
        }
        
        #expect(service.loadCount == loads + 1)
        #expect(service.loadedStateCount == 0)
        monitor.cancel()
        await monitor.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A reload that leaves the status invalid settles through status reads, not reloads`() async {
        let service = MockURLFilterConfigurationService()
        let model = URLFilterViewModel(service: service, settleInterval: .zero)
        let invalid = URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .invalid, lastDisconnectError: nil)
        service.onLoadedState = { _ in service.loadedCopy = .saved(Self.on) }
        
        let monitor = Task { await model.monitorConfiguration() }
        while model.configurationState == nil || service.observerCount == 0 {
            await Task.yield()
        }
        let loads = service.loadCount
        
        service.emitChange(.saved(invalid))
        while model.configurationState != .saved(Self.on) {
            await Task.yield()
        }
        
        #expect(service.loadCount == loads + 1)
        #expect(service.loadedStateCount == 1)
        monitor.cancel()
        await monitor.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A status change after a failed load keeps the failure and enables nothing`() async {
        let service = MockURLFilterConfigurationService(stored: .notConfigured)
        service.loadError = .extensionUnavailable
        let model = URLFilterViewModel(service: service, settleInterval: .zero)
        
        let monitor = Task { await model.monitorConfiguration() }
        while model.configurationReadError == nil || service.observerCount == 0 {
            await Task.yield()
        }
        service.emitStatusChange()
        for _ in 0..<20 {
            await Task.yield()
        }
        
        #expect(model.configurationReadError == .extensionUnavailable)
        #expect(model.configurationState == nil)
        #expect(!model.canEnable)
        #expect(service.loadedStateCount == 0)
        monitor.cancel()
        await monitor.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A status read is not held up by a status that is still settling`() async {
        let starting = URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .starting, lastDisconnectError: nil)
        let service = MockURLFilterConfigurationService(stored: .saved(starting))
        // A long interval: only the status stream, not the settle loop, can update the screen in time.
        let model = URLFilterViewModel(service: service, settleInterval: .seconds(60))
        
        let monitor = Task { await model.monitorConfiguration() }
        while model.configurationState == nil || service.observerCount == 0 {
            await Task.yield()
        }
        service.emitStatusChange(to: .running)
        while model.configurationState != .saved(Self.on) {
            await Task.yield()
        }
        
        monitor.cancel()
        await monitor.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A change that leaves the configuration unreadable clears the state`() async {
        let service = MockURLFilterConfigurationService(stored: .saved(Self.off))
        let model = URLFilterViewModel(service: service, settleInterval: .zero)
        
        let monitor = Task { await model.monitorConfiguration() }
        while model.configurationState == nil || service.observerCount == 0 {
            await Task.yield()
        }
        service.loadError = .internalError
        service.emitChange(.saved(Self.off))
        while model.configurationReadError == nil {
            await Task.yield()
        }
        
        #expect(model.configurationState == nil)
        #expect(!model.canEnable)
        
        monitor.cancel()
        await monitor.value
    }
    
    // MARK: - Mock
    
    @Test
    func `The mock refuses to enable without PIR settings, as the service does`() async {
        let service = MockURLFilterConfigurationService(isPIRConfigured: false)
        
        await #expect(throws: URLFilterConfigurationError.pirNotConfigured) {
            _ = try await service.setEnabled(true)
        }
        
        #expect(service.stored == .notConfigured)
    }
}
