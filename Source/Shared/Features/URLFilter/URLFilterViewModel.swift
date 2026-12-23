//
//  URLFilterViewModel.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SwiftUI
import WardAxisTelemetry

/// Drives the URL Filter tab: the saved URL filter configuration and what the policy gives it (ADR 0038).
///
/// Trust boundary: the app to the system. An enabled configuration sends the host part of every URL the user
/// opens to the system filter, so only the user's own action (``enable()``) turns it on, and only with
/// consent (ADR 0041), a configuration that was read and PIR settings the build carries. Turning it off and
/// removing a foreign configuration need no consent. A foreign configuration is never adopted, only
/// removed. The screen shows counts, never a host, URL or token.
@Observable @MainActor
final class URLFilterViewModel {
    /// What the user can do about a failed configuration change.
    enum FailureReason: Equatable {
        case unsupportedPlatform
        case pirSetup
        case reinstall
        case removeForeign
        case permissionDenied
        case tryAgain
        case managedByProfile
        case policyUnavailable
        case policyRefused
        case unknown(code: Int)
        
        init(_ error: URLFilterConfigurationError) {
            self = switch error {
            case .unsupportedPlatform: .unsupportedPlatform
            case .pirNotConfigured, .pirInvalid, .serverSetupIncomplete: .pirSetup
            case .invalidIdentifier, .configurationInvalid, .extensionUnavailable: .reinstall
            case .foreignConfiguration: .removeForeign
            case .permissionDenied: .permissionDenied
            case .configurationDisabled, .configurationStale, .internalError: .tryAgain
            case .configurationCannotBeRemoved: .managedByProfile
            case .policyNotWritten, .policyNotWithdrawn: .policyUnavailable
            case .policyRefused: .policyRefused
            case .unknown(let code): .unknown(code: code)
            }
        }
    }
    
    enum ChangeStatus: Equatable {
        case idle
        case inProgress
        case failed(URLFilterConfigurationError)
    }
    
    /// One line about what the policy gives the filter. Counts only.
    enum CoverageNote: Hashable {
        case noPolicy
        case refused
        case keywords(Int)
        case skippedRules(Int)
        case defaultDeny
    }
    
    /// How many times the status is read again, one ``settleInterval`` apart, while it is still transient:
    /// starting, stopping, or the `invalid` that a preferences reload leaves on an enabled filter. A status
    /// change can come late or never, so the wait is bounded (ADR 0038 D4).
    static let settleAttempts = ConfigurationStatusSettle.attempts
    
    /// The saved configuration; `nil` before the first answer or after a failed read.
    private(set) var configurationState: URLFilterConfigurationState?
    
    private(set) var changeStatus: ChangeStatus = .idle
    
    /// Why the last read failed; `nil` once a read succeeds.
    private(set) var configurationReadError: URLFilterConfigurationError?
    
    /// The consent that precedes turning the filter on; the tab presents its sheet.
    let consent: ConsentGateModel
    
    private let service: any URLFilterConfigurationServiceProtocol
    private let settleInterval: Duration
    private let logger = Log(category: .filter)
    
    init(
        service: any URLFilterConfigurationServiceProtocol,
        consent: any ConsentServiceProtocol,
        settleInterval: Duration = ConfigurationStatusSettle.interval
    ) {
        self.service = service
        self.consent = ConsentGateModel(component: .urlFilter, consent: consent)
        self.settleInterval = settleInterval
    }
    
    // MARK: - State
    
    var isPIRConfigured: Bool {
        service.isPIRConfigured
    }
    
    var isFilterOn: Bool {
        if case .saved(let configuration) = configurationState {
            configuration.isEnabled
        } else {
            false
        }
    }
    
    /// `true` when the policy compiled to at least one domain the filter can block. A filter with nothing
    /// to block would still send the host of every URL the user opens to the system check for no gain.
    var policyHasKeywords: Bool {
        if case .compiled(let keywordCount, _, _) = service.policyCoverage {
            keywordCount > 0
        } else {
            false
        }
    }
    
    /// Only after the configuration was read, while the build carries PIR settings and the policy blocks
    /// at least one domain; a foreign configuration is never adopted. A change that waits for the system
    /// prompt blocks the next one.
    var canEnable: Bool {
        guard changeStatus != .inProgress, isPIRConfigured, policyHasKeywords else {
            return false
        }
        return switch configurationState {
        case .notConfigured: true
        case .saved(let configuration): !configuration.isEnabled
        case .foreign, nil: false
        }
    }
    
    /// Why the switch stays off although nothing else stops it: the policy blocks no domain. `nil`
    /// otherwise, so the line shows only when it is the one reason.
    var enableBlockedText: LocalizedStringKey? {
        guard changeStatus != .inProgress, isPIRConfigured, !policyHasKeywords, !isFilterOn else {
            return nil
        }
        return switch configurationState {
        case .notConfigured, .saved: L.URLFilter.enableNeedsPolicy
        case .foreign, nil: nil
        }
    }
    
    var canDisable: Bool {
        changeStatus != .inProgress && isFilterOn
    }
    
    var canRemoveForeignConfiguration: Bool {
        changeStatus != .inProgress && configurationState == .foreign
    }
    
    /// The filter is on, but the store holds no consent for it (a record that was removed or predates the
    /// current text). The tab offers the consent screen next to its own switch (ADR 0041 D4).
    var needsConsentReview: Bool {
        consent.needsReview(whileOn: isFilterOn)
    }
    
    var stateText: LocalizedStringKey {
        switch configurationState {
        case nil: L.URLFilter.stateUnknown
        case .notConfigured: isPIRConfigured ? L.URLFilter.stateNotConfigured : L.URLFilter.statePIRNotConfigured
        case .saved(let configuration): configuration.isEnabled ? L.URLFilter.stateOn : L.URLFilter.stateOff
        case .foreign: L.URLFilter.stateForeign
        }
    }
    
    /// The system's report on the filter process; `nil` unless the app's own configuration is saved.
    var statusText: LocalizedStringKey? {
        guard case .saved(let configuration) = configurationState else { return nil }
        return L.URLFilter.status(configuration.status)
    }
    
    /// Set when the system stopped the filter after an error while it is meant to run.
    var showsLastError: Bool {
        guard case .saved(let configuration) = configurationState else { return false }
        return configuration.isEnabled && configuration.status != .running && configuration.lastDisconnectError != nil
    }
    
    /// A failed change wins over a failed read: it names what the user just tried.
    var failureText: LocalizedStringKey? {
        failure.map { L.URLFilter.failure(FailureReason($0)) }
    }
    
    private var failure: URLFilterConfigurationError? {
        if case .failed(let changeError) = changeStatus {
            changeError
        } else {
            configurationReadError
        }
    }
    
    /// What the policy gives the filter, in lines the screen shows. Counts only.
    var coverageNotes: [CoverageNote] {
        switch service.policyCoverage {
        case .noPolicy:
            return [.noPolicy]
        case .refused:
            return [.refused]
        case .compiled(let keywordCount, let skippedRuleCount, let defaultDenyNotExpressible):
            var notes: [CoverageNote] = [.keywords(keywordCount)]
            if skippedRuleCount > 0 {
                notes.append(.skippedRules(skippedRuleCount))
            }
            if defaultDenyNotExpressible {
                notes.append(.defaultDeny)
            }
            return notes
        }
    }
    
    // MARK: - Actions
    
    /// The only path that turns the filter on: the user switched it. Saves nothing without consent.
    func enable() async {
        guard canEnable else { return }
        // Weak: the gate keeps the action while the sheet is up, and must not keep the model alive with it.
        await consent.perform { [weak self] in
            guard let self, canEnable else { return }
            await changeConfiguration { service throws(URLFilterConfigurationError) in try await service.setEnabled(true) }
            await settleStatus()
        }
    }
    
    func disable() async {
        guard canDisable else { return }
        await changeConfiguration { service throws(URLFilterConfigurationError) in try await service.setEnabled(false) }
        await settleStatus()
    }
    
    func removeForeignConfiguration() async {
        guard canRemoveForeignConfiguration else { return }
        await changeConfiguration { service throws(URLFilterConfigurationError) in
            try await service.remove()
            return .notConfigured
        }
    }
    
    /// Reads the configuration and brings the stored policy up to date, then follows every change the
    /// system reports, until the calling task is cancelled. A configuration change reloads the preferences
    /// and settles the status; a status change only reads the status, because a reload would reset it and
    /// post the next one. The two are followed apart, so a status read never waits for a settle.
    func monitorConfiguration() async {
        let configurationChanges = service.configurationChanges()
        let statusChanges = service.statusChanges()
        await consent.refresh()
        await refreshConfiguration()
        await savePolicyIfFilterOn()
        async let configuration: Void = followConfiguration(configurationChanges)
        async let status: Void = followStatus(statusChanges)
        async let consentChanges: Void = consent.monitorChanges()
        _ = await (configuration, status, consentChanges)
    }
    
    private func followConfiguration(_ changes: AsyncStream<Void>) async {
        await settleStatus()
        for await _ in changes {
            await refreshConfiguration()
            await settleStatus()
        }
    }
    
    private func followStatus(_ changes: AsyncStream<Void>) async {
        for await _ in changes {
            await refreshStatus()
        }
    }
    
    /// Reloads the preferences, which resets the system's status to `invalid`; follow it with
    /// ``settleStatus()``.
    func refreshConfiguration() async {
        await read { service throws(URLFilterConfigurationError) in try await service.load() }
    }
    
    /// Reads the configuration and status the service already holds, never reloading the preferences. Does
    /// nothing until a read has succeeded: a status without a configuration read says nothing, and the
    /// failure of that read stays on the screen.
    func refreshStatus() async {
        guard configurationState != nil else { return }
        await read { service throws(URLFilterConfigurationError) in try await service.loadedState() }
    }
    
    private func read(
        _ operation: (any URLFilterConfigurationServiceProtocol) async throws(URLFilterConfigurationError) -> URLFilterConfigurationState
    ) async {
        do throws(URLFilterConfigurationError) {
            configurationState = try await operation(service)
            configurationReadError = nil
        } catch {
            // Logged once per outage and cause, not once per change.
            if configurationReadError != error, !Task.isCancelled {
                logger.warning("URL filter configuration read failed: \(error.logName)", privacy: .public)
            }
            configurationReadError = error
            configurationState = nil
        }
    }
    
    /// Reads the status again, without a reload, while it is transient, so the screen shows where it
    /// ended. Bounded by ``settleAttempts``; ends at once when the task is cancelled.
    func settleStatus() async {
        for _ in 0..<Self.settleAttempts {
            guard isStatusTransient, changeStatus != .inProgress else { return }
            try? await Task.sleep(for: settleInterval)
            if Task.isCancelled {
                return
            }
            await refreshStatus()
        }
    }
    
    /// `invalid` counts only while the filter is enabled: that is what a reload leaves until the system
    /// posts the real status. A disabled configuration has nothing to wait for.
    private var isStatusTransient: Bool {
        guard case .saved(let configuration) = configurationState else { return false }
        return switch configuration.status {
        case .starting, .stopping: true
        case .invalid: configuration.isEnabled
        case .stopped, .running: false
        }
    }
    
    private func changeConfiguration(
        _ change: (any URLFilterConfigurationServiceProtocol) async throws(URLFilterConfigurationError) -> URLFilterConfigurationState
    ) async {
        changeStatus = .inProgress
        do {
            configurationState = try await change(service)
            changeStatus = .idle
        } catch {
            logger.warning("URL filter configuration change failed: \(error.logName)", privacy: .public)
            changeStatus = .failed(error)
            await refreshConfiguration()
        }
    }
    
    /// Only the policy of an already enabled filter changes, so this needs no consent: the stored document
    /// is replaced and the system drops its cached answers (ADR 0038 D4).
    private func savePolicyIfFilterOn() async {
        guard isFilterOn, changeStatus == .idle else { return }
        await changeConfiguration { service throws(URLFilterConfigurationError) in try await service.savePolicy() }
    }
}
