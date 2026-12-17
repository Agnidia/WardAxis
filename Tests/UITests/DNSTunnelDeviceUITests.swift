//
//  DNSTunnelDeviceUITests.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if os(iOS) || os(tvOS)
import XCTest

/// The acceptance check of ADR 0040 on a lab iPhone, iPad or Apple TV: turns the DNS protection
/// tunnel on with demo policy revision 7, answers the VPN prompt, and reads the app's lookup probe:
/// the denied `example.net` is not found while `example.com` resolves, and with the tunnel off
/// `example.net` resolves again. Runs only when `WARDAXIS_DEVICE_CHECKS` is `dns-tunnel` or `all`.
///
/// Trust boundary: the host script to the lab device. The tear-down always turns the tunnel off,
/// so the device does not keep blocking a real name after the run.
final class DNSTunnelDeviceUITests: XCTestCase {
    private enum ID {
        static let toggle = "packetTunnel.toggle"
        static let allowConsent = "consent.allowButton"
        static let state = "packetTunnel.state"
        static let status = "packetTunnel.status"
        static let blocked = "packetTunnel.probe.blocked"
        static let allowed = "packetTunnel.probe.allowed"
    }
    
    private static let arguments = ["-WardAxisDemoFilterPolicy", "-WardAxisDemoLookupProbe"]
    
    /// Covers the passcode an iPhone asks for after the VPN prompt, which a person types.
    private static let enableTimeout: TimeInterval = 120
    
    private var tunnelMayBeOn = false
    
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(
            DeviceChecksMode.current.includesDNSTunnel,
            "Device checks off: set \(DeviceChecksMode.environmentKey)=dns-tunnel"
        )
    }
    
    @MainActor
    override func tearDown() async throws {
        if tunnelMayBeOn {
            turnTunnelOff()
        }
        try await super.tearDown()
    }
    
    @MainActor
    func testTunnelBlocksDeniedName() {
        tunnelMayBeOn = true
        
        let app = openTab()
        setTunnel(on: true, in: app)
        let running = waitForText(ID.status, in: app, "Running", timeout: 60)
        let blocked = waitForText(ID.blocked, in: app, "Not found", timeout: 30)
        let allowed = waitForText(ID.allowed, in: app, "Resolves", timeout: 30)
        checkpoint("dt-01-running")
        XCTAssertTrue(running, "The tunnel did not reach Running")
        XCTAssertTrue(blocked, "example.net was not blocked")
        XCTAssertTrue(allowed, "example.com did not resolve through the tunnel")
        
        let off = openTab()
        setTunnel(on: false, in: off)
        let stopped = waitForText(ID.status, in: off, "Stopped", timeout: 30)
        let unblocked = waitForText(ID.blocked, in: off, "Resolves", timeout: 30)
        checkpoint("dt-02-off")
        XCTAssertTrue(stopped, "The tunnel did not stop")
        XCTAssertTrue(unblocked, "example.net did not resolve with the tunnel off")
    }
    
    /// For a run that ended without its tear-down: turns the tunnel off and fails unless it reads off.
    @MainActor
    func testTurnTunnelOff() {
        turnTunnelOff()
    }
    
    // MARK: - Steps
    
    @MainActor
    private func openTab() -> XCUIApplication {
        let app = launch(tab: .packetTunnel, arguments: Self.arguments)
        XCTAssertTrue(element(DeviceCheckTab.packetTunnel.screenIdentifier, in: app).waitForExistence(timeout: Self.deviceCheckTimeout))
        XCTAssertTrue(element(ID.toggle, in: app).waitForExistence(timeout: Self.deviceCheckTimeout), "The tunnel switch did not appear")
        // The state row reads Checking until the configuration was read.
        XCTAssertTrue(waitUntil(Self.deviceCheckTimeout) { !self.text(of: ID.state, in: app).contains("Checking") })
        return app
    }
    
    /// Switching on goes through the app's consent screen, when no consent is recorded, and the system's
    /// VPN prompt; switching off acts at once.
    @MainActor
    private func setTunnel(on: Bool, in app: XCUIApplication) {
        // A prompt an earlier run left open holds the focus, so it is answered first.
        if on, allowWardAxisVPNPrompt(timeout: 2) {
            _ = waitUntil(Self.enableTimeout) { self.isOn(app) }
        }
        if isOn(app) == on {
            return
        }
        let toggle = element(ID.toggle, in: app)
        XCTAssertTrue(waitUntil(Self.deviceCheckTimeout) { toggle.isEnabled }, "The tunnel switch stayed disabled")
#if os(iOS)
        // The switch element spans the row; only its trailing end is the control.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
#else
        XCTAssertTrue(press(toggle, in: app), "The focus did not reach the tunnel switch")
#endif
        if on {
            // The consent screen shows only until consent is recorded, so a repeat run sees none.
            let allow = element(ID.allowConsent, in: app)
            if allow.waitForExistence(timeout: 5) {
                XCTAssertTrue(press(allow, in: app), "The consent screen could not be answered")
            }
            // The prompt shows only while the system holds no allowed configuration of the app.
            _ = allowWardAxisVPNPrompt(timeout: 15)
        }
        let timeout = on ? Self.enableTimeout : 30
        // "passcode" makes the host script report a person step.
        let hint = on ? "; the system may still wait for the passcode after the VPN prompt" : ""
        XCTAssertTrue(waitUntil(timeout) { self.isOn(app) == on }, "The tunnel did not turn \(on ? "on" : "off")\(hint)")
    }
    
    @MainActor
    private func isOn(_ app: XCUIApplication) -> Bool {
        text(of: ID.state, in: app).range(of: #"\bOn\b"#, options: .regularExpression) != nil
    }
    
    @MainActor
    private func text(of identifier: String, in app: XCUIApplication) -> String {
        let row = element(identifier, in: app)
        guard row.exists else {
            return ""
        }
        return "\(row.label) \(row.value as? String ?? "")"
    }
    
    /// Reports a miss instead of failing, so the caller can take its screenshot first.
    @MainActor
    private func waitForText(_ identifier: String, in app: XCUIApplication, _ expected: String, timeout: TimeInterval) -> Bool {
        waitUntil(timeout) { self.text(of: identifier, in: app).contains(expected) }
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
    
    @MainActor
    private func turnTunnelOff() {
        // Continue after a failed step, so this still reports its own outcome.
        continueAfterFailure = true
        let app = launch(tab: .packetTunnel, arguments: Self.arguments)
        _ = declineWardAxisVPNPrompt(timeout: 2)
        guard element(ID.state, in: app).waitForExistence(timeout: Self.deviceCheckTimeout) else {
            XCTFail("The tunnel may still be on: the state row did not appear")
            return
        }
        _ = waitUntil(Self.deviceCheckTimeout) { !self.text(of: ID.state, in: app).contains("Checking") }
        if isOn(app) {
            setTunnel(on: false, in: app)
        }
        XCTAssertFalse(isOn(app), "The tunnel may still be on: the state does not read off")
    }
}
#endif
