//
//  URLFilterDeviceUITests.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if os(iOS)
import XCTest

/// The URL filter check of docs/TEST-DEVICES.md on a lab iPhone or iPad: turns the system filter on,
/// allows the consent screen and answers its system prompt, and checks in Safari that the demo policy blocks
/// `blocked.wardaxis.test` and nothing else. Runs only when `WARDAXIS_DEVICE_CHECKS` is `url-filter`
/// or `all` (see ``DeviceChecksMode``).
///
/// Trust boundary: the host script to the lab device. This is the only suite that taps a system
/// prompt, and only one that names WardAxis (`allowWardAxisSystemPrompt`). The tear-down always turns
/// the filter off: a filter left on sends the host of every URL to the PIR server, and breaks
/// browsing once that server stops.
///
/// One test, so the steps keep the filter state between them; the checkpoint names are the contract
/// with the host script.
final class URLFilterDeviceUITests: XCTestCase {
    private enum ID {
        static let toggle = "urlFilter.toggle"
        static let status = "urlFilter.status"
        static let consentAllow = "consent.allowButton"
    }
    
    private static let blockedURL = "https://blocked.wardaxis.test"
    private static let allowedURL = "https://example.com"
    
    /// iPadOS 27.2.1 reports a running filter of a supervised iPad as Starting, so both count.
    private static let runningStatuses = ["Running", "Starting"]
    
    private static let demoPolicy = "-WardAxisDemoFilterPolicy"
    private static let demoResolver = "-WardAxisDemoUpstreamResolver"
    private static let demoRefused = "-WardAxisDemoRefusedFilterPolicy"
    
    private var filterMayBeOn = false
    
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(
            DeviceChecksMode.current.includesURLFilter,
            "Device checks off: set \(DeviceChecksMode.environmentKey)=url-filter"
        )
    }
    
    @MainActor
    override func tearDown() async throws {
        if filterMayBeOn {
            turnFilterOff()
        }
        try await super.tearDown()
    }
    
    @MainActor
    func testURLFilterLifecycle() throws {
        filterMayBeOn = true
        
        let app = openTab(arguments: [Self.demoPolicy])
        setFilter(on: true, in: app, answeringPrompt: true)
        let running = waitForStatus(in: app, oneOf: Self.runningStatuses)
        checkpoint("uf-01-running")
        assertStatus(reached: running, oneOf: Self.runningStatuses)
        
        let blocked = try safariOutcome(opening: deepLink(Self.blockedURL))
        checkpoint("uf-02-blocked")
        assertBlocked(blocked)
        
        let example = try safariOutcome(opening: deepLink(Self.allowedURL))
        checkpoint("uf-03-example")
        XCTAssertEqual(example, .allowed, "The unlisted URL did not load")
        
        // Revision 4 replaces revision 3; a restart of the filter keeps blocking.
        let rev4 = openTab(arguments: [Self.demoPolicy, Self.demoResolver])
        setFilter(on: false, in: rev4)
        setFilter(on: true, in: rev4)
        let rev4Running = waitForStatus(in: rev4, oneOf: Self.runningStatuses)
        let rev4Outcome = try safariOutcome(opening: deepLink(Self.blockedURL))
        checkpoint("uf-04-rev4-blocked")
        assertStatus(reached: rev4Running, oneOf: Self.runningStatuses)
        assertBlocked(rev4Outcome)
        
        let off = openTab(arguments: [Self.demoPolicy, Self.demoResolver])
        setFilter(on: false, in: off)
        _ = waitForStatus(in: off, oneOf: ["Stopped", "Invalid"])
        let offOutcome = try safariOutcome(opening: deepLink(Self.blockedURL))
        checkpoint("uf-05-off-not-blocked")
        XCTAssertEqual(offOutcome, .nameNotFound, "With the filter off the blocked name should not resolve")
        
        // Revision 3 is a replay of a lower revision; the filter keeps the accepted policy.
        let replay = openTab(arguments: [Self.demoPolicy])
        setFilter(on: true, in: replay)
        let replayRunning = waitForStatus(in: replay, oneOf: Self.runningStatuses)
        checkpoint("uf-06-replay-running")
        assertStatus(reached: replayRunning, oneOf: Self.runningStatuses)
        try assertBlocked(safariOutcome(opening: deepLink(Self.blockedURL)))
        
        // A refused document shows the refusal; the filter keeps the accepted policy.
        let refused = openTab(arguments: [Self.demoRefused])
        let refusal = refused.staticTexts.matching(NSPredicate(format: "label CONTAINS 'The policy was refused'")).firstMatch
        let refusalShown = refusal.waitForExistence(timeout: Self.deviceCheckTimeout)
        checkpoint("uf-07-refused")
        XCTAssertTrue(refusalShown, "The tab does not show the refusal")
        try assertBlocked(safariOutcome(opening: deepLink(Self.blockedURL)))
    }
    
    /// For a run that ended without its tear-down, such as a killed one: turns the filter off and
    /// fails unless the switch reads off.
    @MainActor
    func testTurnFilterOff() {
        turnFilterOff()
    }
    
    // MARK: - Steps
    
    @MainActor
    private func assertBlocked(_ outcome: SafariOutcome) {
        XCTAssertEqual(outcome, .blocked, "Safari did not show the block page")
    }
    
    @MainActor
    private func openTab(arguments: [String]) -> XCUIApplication {
        let app = launch(tab: .urlFilter, arguments: arguments)
        XCTAssertTrue(element(DeviceCheckTab.urlFilter.screenIdentifier, in: app).waitForExistence(timeout: Self.deviceCheckTimeout))
        XCTAssertTrue(app.switches[ID.toggle].waitForExistence(timeout: Self.deviceCheckTimeout), "The filter switch did not appear")
        return app
    }
    
    /// Sets the filter switch to `on` and waits for the screen to show it. The switch stays disabled
    /// until the configuration was read, so wait for it to enable before the tap.
    @MainActor
    private func setFilter(on: Bool, in app: XCUIApplication, answeringPrompt: Bool = false) {
        let toggle = app.switches[ID.toggle]
        if isOn(toggle) == on {
            return
        }
        XCTAssertTrue(waitUntil(Self.deviceCheckTimeout) { toggle.isEnabled }, "The filter switch stayed disabled")
        // The switch element spans the row; only its trailing end is the control.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        if on, answeringPrompt {
            // The consent screen comes before the system prompt (ADR 0041 D3). It shows only while the
            // app holds no consent, and a lab device keeps it across runs, so it may not show.
            allowConsentIfShown(in: app, timeout: 10)
            // The prompt shows only while the system holds no allowed configuration, so it may not show.
            _ = allowWardAxisSystemPrompt(timeout: 15)
        }
        XCTAssertTrue(waitUntil(30) { isOn(toggle) == on }, "The filter switch did not turn \(on ? "on" : "off")")
    }
    
    /// Taps Allow on the app's own consent screen, when it shows within `timeout`.
    @MainActor
    private func allowConsentIfShown(in app: XCUIApplication, timeout: TimeInterval) {
        let allow = app.buttons[ID.consentAllow]
        if allow.waitForExistence(timeout: timeout) {
            allow.tap()
        }
    }
    
    @MainActor
    private func isOn(_ toggle: XCUIElement) -> Bool {
        (toggle.value as? String) == "1"
    }
    
    /// Waits for the status row to read one of `statuses`; reports a miss instead of failing, so the
    /// caller can take its screenshot first.
    @MainActor
    private func waitForStatus(in app: XCUIApplication, oneOf statuses: [String]) -> Bool {
        let status = element(ID.status, in: app)
        return waitUntil(45) {
            let text = "\(status.label) \(status.value as? String ?? "")"
            return statuses.contains { text.contains($0) }
        }
    }
    
    @MainActor
    private func assertStatus(reached: Bool, oneOf statuses: [String]) {
        XCTAssertTrue(reached, "The system status did not reach \(statuses.joined(separator: " or "))")
    }
    
    @MainActor
    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() {
                return true
            }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < deadline
        return condition()
    }
    
    /// Turns the filter off whatever state the run ended in, and fails unless the switch reads off.
    /// It launches with the demo policy, so the tab load saves a policy the extension accepts.
    @MainActor
    private func turnFilterOff() {
        // Continue after a failed step, so this still reports its own outcome.
        continueAfterFailure = true
        let app = launch(tab: .urlFilter, arguments: [Self.demoPolicy])
        let toggle = app.switches[ID.toggle]
        guard toggle.waitForExistence(timeout: Self.deviceCheckTimeout) else {
            XCTFail("The filter may still be on: the switch did not appear")
            return
        }
        if isOn(toggle) {
            setFilter(on: false, in: app)
        }
        XCTAssertFalse(isOn(toggle), "The filter may still be on: the switch does not read off")
    }
}
#endif
