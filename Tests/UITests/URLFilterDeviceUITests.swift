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
/// `blocked.wardaxis.test`, its subdomains and paths, and nothing else. Runs only when `WARDAXIS_DEVICE_CHECKS` includes
/// `url-filter` (see ``DeviceChecksMode``).
///
/// Trust boundary: the host script to the lab device. It taps only a system prompt that names
/// WardAxis (`allowWardAxisSystemPrompt`). The tear-down always turns
/// the filter off: a filter left on sends the host of every URL to the PIR server, and breaks
/// browsing once that server stops.
///
/// One test, so the steps keep the filter state between them; the checkpoint names are the contract
/// with the host script.
final class URLFilterDeviceUITests: XCTestCase {
    private static let statusID = "urlFilter.status"
    
    private static let blockedURL = "https://blocked.wardaxis.test"
    /// A deny covers these too (ADR 0038 D1).
    private static let blockedBelow = [
        "https://sub.blocked.wardaxis.test",
        "https://a.b.blocked.wardaxis.test/one/two?three=4",
        "https://blocked.wardaxis.test/one/two?three=4",
        "https://www.blocked.wardaxis.test"
    ]
    /// Shares the ending of a denied name without being below it.
    private static let siblingURL = "https://notblocked.wardaxis.test"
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
            DeviceChecksMode.current.includes(.urlFilter),
            "Device checks off: set \(DeviceChecksMode.environmentKey)=url-filter"
        )
    }
    
    @MainActor
    override func tearDown() async throws {
        if filterMayBeOn {
            turnURLFilterOff(arguments: [Self.demoPolicy])
        }
        try await super.tearDown()
    }
    
    @MainActor
    func testURLFilterLifecycle() throws {
        // The extension blocks the same hosts, which would hide what the filter does.
        setSafariExtension(on: false)
        filterMayBeOn = true
        
        let app = openURLFilterTab(arguments: [Self.demoPolicy])
        setURLFilter(on: true, in: app, answeringPrompt: true)
        let running = waitForStatus(in: app, oneOf: Self.runningStatuses)
        checkpoint("uf-01-running")
        assertStatus(reached: running, oneOf: Self.runningStatuses)
        
        let blocked = try safariOutcome(opening: deepLink(Self.blockedURL))
        checkpoint("uf-02-blocked")
        assertBlocked(blocked)
        
        for url in Self.blockedBelow {
            try XCTAssertEqual(safariOutcome(opening: deepLink(url)), .blocked, "The filter let \(url) pass")
        }
        try XCTAssertEqual(safariOutcome(opening: deepLink(Self.siblingURL)), .nameNotFound, "The filter blocked a host the policy does not name")
        
        let example = try safariOutcome(opening: deepLink(Self.allowedURL))
        checkpoint("uf-03-example")
        XCTAssertEqual(example, .allowed, "The unlisted URL did not load")
        
        // Revision 4 replaces revision 3; a restart of the filter keeps blocking.
        let rev4 = openURLFilterTab(arguments: [Self.demoPolicy, Self.demoResolver])
        setURLFilter(on: false, in: rev4)
        setURLFilter(on: true, in: rev4)
        let rev4Running = waitForStatus(in: rev4, oneOf: Self.runningStatuses)
        let rev4Outcome = try safariOutcome(opening: deepLink(Self.blockedURL))
        checkpoint("uf-04-rev4-blocked")
        assertStatus(reached: rev4Running, oneOf: Self.runningStatuses)
        assertBlocked(rev4Outcome)
        
        let off = openURLFilterTab(arguments: [Self.demoPolicy, Self.demoResolver])
        setURLFilter(on: false, in: off)
        _ = waitForStatus(in: off, oneOf: ["Stopped", "Invalid"])
        let offOutcome = try safariOutcome(opening: deepLink(Self.blockedURL))
        checkpoint("uf-05-off-not-blocked")
        XCTAssertEqual(offOutcome, .nameNotFound, "With the filter off the blocked name should not resolve")
        
        // Revision 3 is a replay of a lower revision; the filter keeps the accepted policy.
        let replay = openURLFilterTab(arguments: [Self.demoPolicy])
        setURLFilter(on: true, in: replay)
        let replayRunning = waitForStatus(in: replay, oneOf: Self.runningStatuses)
        checkpoint("uf-06-replay-running")
        assertStatus(reached: replayRunning, oneOf: Self.runningStatuses)
        try assertBlocked(safariOutcome(opening: deepLink(Self.blockedURL)))
        
        // A refused document shows the refusal; the filter keeps the accepted policy.
        let refused = openURLFilterTab(arguments: [Self.demoRefused])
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
        turnURLFilterOff(arguments: [Self.demoPolicy])
    }
    
    // MARK: - Steps
    
    @MainActor
    private func assertBlocked(_ outcome: SafariOutcome) {
        // Its block hides what the URL filter does. The host script reports these words as a person step.
        XCTAssertNotEqual(outcome, .contentBlocked, "The Safari extension is on; turn it off in Safari's settings for this suite")
        XCTAssertEqual(outcome, .blocked, "Safari did not show the block page")
    }
    
    /// Waits for the status row to read one of `statuses`; reports a miss instead of failing, so the
    /// caller can take its screenshot first.
    @MainActor
    private func waitForStatus(in app: XCUIApplication, oneOf statuses: [String]) -> Bool {
        let status = element(Self.statusID, in: app)
        return waitUntil(45) {
            let text = "\(status.label) \(status.value as? String ?? "")"
            return statuses.contains { text.contains($0) }
        }
    }
    
    @MainActor
    private func assertStatus(reached: Bool, oneOf statuses: [String]) {
        XCTAssertTrue(reached, "The system status did not reach \(statuses.joined(separator: " or "))")
    }
}
#endif
