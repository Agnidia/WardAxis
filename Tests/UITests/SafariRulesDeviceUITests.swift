//
//  SafariRulesDeviceUITests.swift
//
//  Created on 23.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if os(iOS)
import XCTest

/// The Safari rule update check of docs/TEST-DEVICES.md on a lab iPhone or iPad (ADR 0043): a new
/// policy, an older one and a withdrawal reach the Safari extension while Safari stays open. Runs only
/// when `WARDAXIS_DEVICE_CHECKS` includes `safari` (see ``DeviceChecksMode``).
///
/// Trust boundary: the host script to the lab device. Turning the URL filter on is what stores the
/// policy, so the suite answers that filter's system prompt, and turns the filter off at once: it
/// needs no PIR server.
///
/// A person turns the extension on in Safari's settings before the first run. The suite never opens
/// Settings and never quits Safari, so a rule change can arrive only through the extension's alarm.
///
/// One test, so the steps keep the rules between them; the checkpoint names are the contract with the
/// host script.
final class SafariRulesDeviceUITests: XCTestCase {
    /// Revision 3 does not deny `example.net`; revision 7 does. So an older policy that the extension
    /// wrongly accepts makes the page load.
    private static let olderPolicy = ["-WardAxisDemoFilterPolicy"]
    private static let newerPolicy = ["-WardAxisDemoFilterPolicy", "-WardAxisDemoLookupProbe"]
    
    /// The alarm runs once a minute; the rest is Safari's compile time and the page load.
    private static let updateLimit: TimeInterval = 180
    /// Two alarms, so the extension has read the older policy at least once.
    private static let twoAlarms: TimeInterval = 130
    
    private static let withdrawButtonPrefix = "consent.withdrawButton"
    
    private var policyMayBeStored = false
    
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(
            DeviceChecksMode.current.includes(.safari),
            "Device checks off: set \(DeviceChecksMode.environmentKey)=safari"
        )
    }
    
    @MainActor
    override func tearDown() async throws {
        if policyMayBeStored {
            turnURLFilterOff(arguments: Self.olderPolicy)
            withdrawURLFilterConsent(mayBeGone: true)
        }
        try await super.tearDown()
    }
    
    @MainActor
    func testRuleUpdates() throws {
        policyMayBeStored = true
        
        publish(Self.newerPolicy)
        let blocked = try reachesInSafari(.contentBlocked)
        checkpoint("sr-01-blocked")
        // The host script reports these words as a person step.
        XCTAssertTrue(blocked, "The page was not blocked. Perhaps the Safari extension is off: turn it on in Safari's settings")
        
        publish(Self.olderPolicy)
        XCUIApplication(bundleIdentifier: "com.apple.mobilesafari").activate()
        Thread.sleep(forTimeInterval: Self.twoAlarms)
        let afterOlder = try openInSafari()
        checkpoint("sr-02-older-policy-blocked")
        XCTAssertEqual(afterOlder, .contentBlocked, "An older policy lifted the block")
        
        withdrawURLFilterConsent()
        let withdrawn = try reachesInSafari(.allowed)
        checkpoint("sr-03-withdrawn-loads")
        XCTAssertTrue(withdrawn, "The withdrawal did not clear the rules")
        
        // Control: the page loaded because of the withdrawal, not because the extension went off.
        publish(Self.newerPolicy)
        let blockedAgain = try reachesInSafari(.contentBlocked)
        checkpoint("sr-04-blocked-again")
        XCTAssertTrue(blockedAgain, "The policy did not come back after the withdrawal")
        
        withdrawURLFilterConsent()
        policyMayBeStored = false
        let cleared = try reachesInSafari(.allowed)
        checkpoint("sr-05-withdrawn-again-loads")
        XCTAssertTrue(cleared, "The second withdrawal did not clear the rules")
    }
    
    // MARK: - Steps
    
    @MainActor
    private func publish(_ arguments: [String]) {
        let app = openURLFilterTab(arguments: arguments)
        setURLFilter(on: true, in: app, answeringPrompt: true)
        setURLFilter(on: false, in: app)
    }
    
    /// `mayBeGone` accepts that Settings lists no consent, for a clean-up after a failed step.
    @MainActor
    private func withdrawURLFilterConsent(mayBeGone: Bool = false) {
        let app = launch(tab: .home, arguments: Self.olderPolicy)
        let settings = element("home.settings", in: app)
        XCTAssertTrue(settings.waitForExistence(timeout: Self.deviceCheckTimeout), "The Settings button did not appear")
        settings.tap()
        let withdraw = app.buttons["\(Self.withdrawButtonPrefix).urlFilter"]
        var swipes = 0
        while !(withdraw.waitForExistence(timeout: 2) && withdraw.isHittable), swipes < 8 {
            app.swipeUp()
            swipes += 1
        }
        if mayBeGone, !withdraw.exists {
            return
        }
        XCTAssertTrue(withdraw.exists, "Settings lists no URL filter consent")
        withdraw.tap()
        // The confirmation has the same title as each row's button, which it does not share an identifier with.
        let confirm = app.buttons.matching(
            NSPredicate(format: "label == 'Withdraw Consent' AND NOT identifier BEGINSWITH %@", Self.withdrawButtonPrefix)
        ).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: Self.deviceCheckTimeout), "The confirmation did not appear")
        confirm.tap()
        XCTAssertTrue(waitUntil(30) { !withdraw.exists }, "The consent is still listed")
    }
    
    /// Opens the page until it settles on `wanted` or ``updateLimit`` passes.
    @MainActor
    private func reachesInSafari(_ wanted: SafariOutcome) throws -> Bool {
        let deadline = Date().addingTimeInterval(Self.updateLimit)
        repeat {
            if try openInSafari() == wanted {
                return true
            }
            Thread.sleep(forTimeInterval: 8)
        } while Date() < deadline
        return false
    }
    
    @MainActor
    private func openInSafari() throws -> SafariOutcome {
        let url = try deepLink("https://example.net/?t=\(Int(Date().timeIntervalSince1970))")
        return safariOutcome(opening: url, timeout: 15, keepingSafariOpen: true)
    }
}
#endif
