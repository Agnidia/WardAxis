//
//  SafariRulesStatusModelTests.swift
//
//  Created on 23.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SwiftUI
import Testing
import WardAxisCore
import WardAxisPolicy
@testable import WardAxis

/// Trust boundary: TB2. The report is forgeable, so the screen only shows it: these tests pin that each
/// report shows exactly its own values, that nothing of an earlier report outlives it, that the time of
/// the last check is always there, and that the model does nothing but read.
@Suite("SafariRulesStatusModel")
@MainActor
struct SafariRulesStatusModelTests {
    private nonisolated static let since = Date(timeIntervalSince1970: 1_800_000_000)
    private nonisolated static let checkedAt = since + 120

    /// Every combination of state, installation and issue that the schema accepts, so that a new case in
    /// one of them changes the count below instead of going untested.
    private nonisolated static let reports: [SafariRulesStatus] = {
        let states: [SafariRulesStatus.State] = [.serving, .withdrawn, .noPolicy, .kept]
        let installations: [SafariRulesStatus.Installation?] = [nil, .pending, .installed, .failed]
        let issues: [SafariRulesStatus.Issue?] = [nil, .overflow, .policyRefused, .recordFault]
        return states.flatMap { state in
            installations.flatMap { installation in
                issues.map { issue in
                    SafariRulesStatus(
                        state: state,
                        revision: state == .serving ? 7 : nil,
                        ruleCount: state == .serving ? 2 : nil,
                        issue: issue,
                        installation: installation,
                        since: since,
                        checkedAt: checkedAt
                    )
                }
            }
        }
        .filter { (try? SchemaCodec.encode($0)) != nil }
    }()

    private func makeModel(_ reading: SafariRulesStatusReading) async -> SafariRulesStatusModel {
        let model = SafariRulesStatusModel(service: MockSafariRulesStatusService(result: reading))
        await model.refresh()
        return model
    }

    private func expectNoReportValues(_ model: SafariRulesStatusModel, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(model.revision == nil, sourceLocation: sourceLocation)
        #expect(model.ruleCount == nil, sourceLocation: sourceLocation)
        #expect(model.installation == nil, sourceLocation: sourceLocation)
        #expect(model.installationText == nil, sourceLocation: sourceLocation)
        #expect(model.issue == nil, sourceLocation: sourceLocation)
        #expect(model.issueText == nil, sourceLocation: sourceLocation)
        #expect(model.issueSince == nil, sourceLocation: sourceLocation)
        #expect(model.checkedAt == nil, sourceLocation: sourceLocation)
    }

    /// Bounded, so a monitor that never reads fails the test instead of hanging it.
    private func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            try #require(ContinuousClock.now < deadline, "The condition did not hold in time")
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    // MARK: - Before and without a report

    @Test
    func `Nothing is read or shown before the first read`() {
        let service = MockSafariRulesStatusService(result: .reported(Self.reports[0]))
        let model = SafariRulesStatusModel(service: service)

        #expect(model.reading == nil)
        #expect(model.state == nil)
        #expect(model.stateText == nil)
        expectNoReportValues(model)
        #expect(service.readCount == 0)
    }

    @Test(arguments: [
        (SafariRulesStatusReading.notReported, SafariRulesStatusModel.DisplayState.notReported, "urlFilter.safari.state.notReported"),
        (.unreadable, .unreadable, "urlFilter.safari.state.unreadable")
    ])
    func `A read without a usable report shows its state alone`(
        reading: SafariRulesStatusReading,
        state: SafariRulesStatusModel.DisplayState,
        key: String
    ) async {
        let model = await makeModel(reading)

        #expect(model.reading == reading)
        #expect(model.state == state)
        #expect(model.stateText == LocalizedStringKey(key))
        expectNoReportValues(model)
    }

    // MARK: - Reports

    @Test
    func `The reports under test are every combination the extension can write`() {
        // serving: 3 installations by 4 issues; withdrawn: 3; noPolicy: 1; kept: 3 issues.
        #expect(Self.reports.count == 19)
    }

    @Test(arguments: reports)
    func `Each report shows its own values and the texts that belong to them`(report: SafariRulesStatus) async {
        let (state, stateKey): (SafariRulesStatusModel.DisplayState, String) = switch report.state {
        case .serving: (.serving, "urlFilter.safari.state.serving")
        case .withdrawn: (.withdrawn, "urlFilter.safari.state.withdrawn")
        case .noPolicy: (.noPolicy, "urlFilter.safari.state.noPolicy")
        case .kept: (.kept, "urlFilter.safari.state.kept")
        }
        let installationKey: String? = report.installation.map {
            switch ($0, report.state) {
            case (.pending, _): "urlFilter.safari.installation.pending"
            case (.installed, .withdrawn): "urlFilter.safari.installation.cleared"
            case (.failed, .withdrawn): "urlFilter.safari.installation.notCleared"
            case (.installed, _): "urlFilter.safari.installation.installed"
            case (.failed, _): "urlFilter.safari.installation.failed"
            }
        }
        let issueKey: String? = report.issue.map {
            switch $0 {
            case .overflow: "urlFilter.safari.issue.overflow"
            case .policyRefused: "urlFilter.safari.issue.policyRefused"
            case .recordFault: "urlFilter.safari.issue.recordFault"
            }
        }

        let model = await makeModel(.reported(report))

        #expect(model.state == state)
        #expect(model.stateText == LocalizedStringKey(stateKey))
        #expect(model.revision == (report.state == .serving ? 7 : nil))
        #expect(model.ruleCount == (report.state == .serving ? 2 : nil))
        #expect(model.installation == report.installation)
        #expect(model.installationText == installationKey.map { LocalizedStringKey($0) })
        #expect(model.issue == report.issue)
        #expect(model.issueText == issueKey.map { LocalizedStringKey($0) })
        #expect(model.issueSince == (report.issue == nil ? nil : Self.since))
        #expect(model.checkedAt == Self.checkedAt)
    }

    @Test
    func `An overflow with an accepted copy shows the old revision, the overflow and when it began`() async throws {
        let accepted = SecurityPolicy(identifier: "status-test", revision: 6, mode: .enforce, defaultAction: .allow, rules: [])
        let compiled = try #require(SafariBlockingRules.compile(accepted))
        let served = SafariRulesStatus(reply: .rules(compiled, .document(isNew: true, fault: nil)), previous: nil, now: Self.since)
        let overflowReply = SafariRulesReply.rules(compiled, .acceptedCopy(.tooManyKeywords))
        let overflowStart = Self.since + 60
        let overflow = SafariRulesStatus(reply: overflowReply, previous: served, now: overflowStart)
        let repeated = SafariRulesStatus(reply: overflowReply, previous: overflow, now: overflowStart + 600)
        let service = MockSafariRulesStatusService(result: .reported(overflow))
        let model = SafariRulesStatusModel(service: service)

        await model.refresh()

        #expect(model.state == .serving)
        #expect(model.revision == 6)
        #expect(model.ruleCount == compiled.rules.count)
        #expect(model.issue == .overflow)
        #expect(model.issueText == LocalizedStringKey("urlFilter.safari.issue.overflow"))
        #expect(model.issueSince == overflowStart)
        #expect(model.checkedAt == overflowStart)

        service.result = .reported(repeated)
        await model.refresh()

        #expect(model.issueSince == overflowStart)
        #expect(model.checkedAt == overflowStart + 600)
    }

    @Test(arguments: [SafariRulesStatusReading.notReported, .unreadable])
    func `A later read without a usable report clears every value of the earlier one`(later: SafariRulesStatusReading) async {
        let service = MockSafariRulesStatusService(result: .reported(SafariRulesStatus(
            state: .serving,
            revision: 7,
            ruleCount: 2,
            issue: .overflow,
            installation: .installed,
            since: Self.since,
            checkedAt: Self.checkedAt
        )))
        let model = SafariRulesStatusModel(service: service)
        await model.refresh()
        #expect(model.revision == 7)

        service.result = later
        await model.refresh()

        #expect(model.reading == later)
        expectNoReportValues(model)
    }

    @Test
    func `A later report replaces the whole of the earlier one`() async {
        let service = MockSafariRulesStatusService(result: .reported(SafariRulesStatus(
            state: .serving,
            revision: 7,
            ruleCount: 2,
            issue: .recordFault,
            installation: .failed,
            since: Self.since,
            checkedAt: Self.since
        )))
        let model = SafariRulesStatusModel(service: service)
        await model.refresh()

        service.result = .reported(SafariRulesStatus(state: .noPolicy, since: Self.checkedAt, checkedAt: Self.checkedAt))
        await model.refresh()

        #expect(model.state == .noPolicy)
        #expect(model.revision == nil)
        #expect(model.ruleCount == nil)
        #expect(model.installationText == nil)
        #expect(model.issueText == nil)
        #expect(model.issueSince == nil)
        #expect(model.checkedAt == Self.checkedAt)
    }

    // MARK: - Extension state

    @Test(arguments: [(false, true), (true, false), (nil, false)] as [(Bool?, Bool)])
    func `Only a clear off from the system shows the warning`(enabled: Bool?, warns: Bool) async {
        let model = SafariRulesStatusModel(service: MockSafariRulesStatusService(isExtensionEnabled: enabled))
        #expect(!model.isExtensionOff)

        await model.refreshExtensionState()

        #expect(model.isExtensionOff == warns)
    }

    @Test
    func `A forged report cannot hide that the extension is off`() async {
        let service = MockSafariRulesStatusService(result: .reported(Self.reports[0]), isExtensionEnabled: false)
        let model = SafariRulesStatusModel(service: service)

        await model.refreshExtensionState()
        await model.refresh()

        #expect(model.isExtensionOff)
        #expect(model.state == .serving)
    }

    @Test(.timeLimit(.minutes(1)))
    func `The warning goes away when the extension is turned on again`() async throws {
        let service = MockSafariRulesStatusService(isExtensionEnabled: false)
        let model = SafariRulesStatusModel(service: service, interval: .milliseconds(1))
        let monitor = Task { await model.monitorExtensionState() }
        defer { monitor.cancel() }
        try await wait { model.isExtensionOff }

        service.extensionEnabled = true
        try await wait { !model.isExtensionOff }

        #expect(service.readCount == 0)
    }

    // MARK: - Monitoring

    @Test(.timeLimit(.minutes(1)))
    func `Monitoring reads at once and then waits for the injected interval`() async throws {
        let service = MockSafariRulesStatusService(result: .unreadable)
        let model = SafariRulesStatusModel(service: service, interval: .seconds(3600))
        let monitor = Task { await model.monitor() }
        defer { monitor.cancel() }

        try await wait { model.state == .unreadable }
        try await Task.sleep(for: .milliseconds(20))
        #expect(service.readCount == 1)

        // Ends although the interval is an hour: cancellation cuts the wait short.
        monitor.cancel()
        await monitor.value
        #expect(service.readCount == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func `Monitoring reads again at each interval and shows what changed`() async throws {
        let service = MockSafariRulesStatusService()
        let model = SafariRulesStatusModel(service: service, interval: .milliseconds(1))
        let monitor = Task { await model.monitor() }
        defer { monitor.cancel() }
        try await wait { model.state == .notReported }

        service.result = .unreadable
        try await wait { model.state == .unreadable }
        service.result = .reported(SafariRulesStatus(state: .noPolicy, since: Self.since, checkedAt: Self.since))
        try await wait { model.state == .noPolicy }

        #expect(service.readCount >= 3)
    }

    @Test(.timeLimit(.minutes(1)))
    func `Monitoring stops reading once its task is cancelled`() async throws {
        let service = MockSafariRulesStatusService()
        let model = SafariRulesStatusModel(service: service, interval: .milliseconds(1))
        let monitor = Task { await model.monitor() }
        defer { monitor.cancel() }
        try await wait { service.readCount >= 2 }

        monitor.cancel()
        await monitor.value
        let reads = service.readCount
        service.result = .unreadable
        try await Task.sleep(for: .milliseconds(20))

        #expect(service.readCount == reads)
        #expect(model.state == .notReported)
    }

    @Test(.timeLimit(.minutes(1)))
    func `A monitor cancelled before it starts reads nothing`() async {
        let service = MockSafariRulesStatusService()
        let model = SafariRulesStatusModel(service: service)
        // Both run on the main actor, so the task cannot start before the cancellation.
        let monitor = Task { await model.monitor() }
        monitor.cancel()

        await monitor.value

        #expect(service.readCount == 0)
        #expect(model.reading == nil)
    }

    // MARK: - Read only

    @Test
    func `Showing a report reads it and calls no other service`() async throws {
        let container = AppContainer.testing()
        let status = try #require(container.safariRulesStatus as? MockSafariRulesStatusService)
        let urlFilter = try #require(container.urlFilterConfiguration as? MockURLFilterConfigurationService)
        let consent = try #require(container.consent as? MockConsentService)
        let telemetry = try #require(container.telemetry as? MockTelemetryService)
        let model = SafariRulesStatusModel(service: container.safariRulesStatus)

        for report in Self.reports {
            status.result = .reported(report)
            await model.refresh()
        }

        #expect(status.readCount == Self.reports.count)
        #expect(urlFilter.loadCount == 0)
        #expect(urlFilter.loadedStateCount == 0)
        #expect(urlFilter.savedValues.isEmpty)
        #expect(urlFilter.savePolicyCount == 0)
        #expect(urlFilter.removeCount == 0)
        #expect(consent.events.isEmpty)
        #expect(telemetry.recorded.isEmpty)
    }
}
