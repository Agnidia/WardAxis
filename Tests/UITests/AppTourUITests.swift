//
//  AppTourUITests.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import XCTest

/// A read-only tour of every screen of the app on a real device, one named screenshot each. It
/// changes no setting and answers no system prompt. It runs only when `WARDAXIS_DEVICE_CHECKS` is
/// `tour` or `all` (see ``DeviceChecksMode``), so the normal gate skips it.
///
/// The tests are separate, so a screen that fails to appear does not hide the later ones. The
/// checkpoint names are the contract with the host script.
final class AppTourUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(DeviceChecksMode.current.includesTour, "Device checks off: set \(DeviceChecksMode.environmentKey)=tour")
    }
    
    // MARK: - Tabs
    
    @MainActor
    func test01Home() throws {
        try showTab(.home, checkpoint: "tour-01-home")
    }
    
    @MainActor
    func test02Decisions() throws {
        try showTab(.decisions, checkpoint: "tour-02-decisions")
    }
    
    @MainActor
    func test03URLFilter() throws {
        try showTab(.urlFilter, checkpoint: "tour-03-urlFilter")
    }
    
    @MainActor
    func test04NetworkFilter() throws {
        try showTab(.networkFilter, checkpoint: "tour-04-networkFilter")
    }
    
    @MainActor
    func test05DNSProxy() throws {
        try showTab(.dnsProxy, checkpoint: "tour-05-dnsProxy")
    }
    
    /// The DNS Protection tab of iOS and tvOS. The tour only views it and never turns the tunnel on.
    @MainActor
    func test11DNSProtection() throws {
        try showTab(.packetTunnel, checkpoint: "tour-11-dns-protection")
    }
    
    /// Opens the provider diagnostics from the Network Filter tab; the screen is read-only.
    @MainActor
    func test06Diagnostics() throws {
#if os(macOS)
        let app = launch(tab: .networkFilter)
        XCTAssertTrue(element(DeviceCheckTab.networkFilter.screenIdentifier, in: app).waitForExistence(timeout: Self.deviceCheckTimeout))
        assertTabSelected(.networkFilter, in: app, timeout: Self.deviceCheckTimeout)
        let link = element("networkFilterDiagnostics.openButton", in: app)
        try XCTSkipUnless(link.waitForExistence(timeout: 5), "The diagnostics link is not reachable")
        link.click()
        XCTAssertTrue(element(DeviceCheckScreen.providerDiagnostics, in: app).waitForExistence(timeout: Self.deviceCheckTimeout))
        checkpoint("tour-06-diagnostics")
#else
        throw XCTSkip("The provider diagnostics exist on macOS only")
#endif
    }
    
    // MARK: - Sheets and deep links
    
    @MainActor
    func test07Settings() throws {
        let app = try launchHome()
        try openLink(deepLink("\(Self.deviceCheckScheme)://settings"), in: app)
        XCTAssertTrue(element(DeviceCheckScreen.settings, in: app).waitForExistence(timeout: Self.deviceCheckTimeout))
        checkpoint("tour-07-settings")
    }
    
    @MainActor
    func test08Help() throws {
        let app = try launchHome()
        try openLink(deepLink("\(Self.deviceCheckScheme)://help"), in: app)
        XCTAssertTrue(element(DeviceCheckScreen.help, in: app).waitForExistence(timeout: Self.deviceCheckTimeout))
        checkpoint("tour-08-help")
    }
    
    /// Reads the log viewer from Settings. The viewer shows the app's own log lines; nothing is
    /// cleared, shared or generated.
    @MainActor
    func test09Logs() throws {
#if os(tvOS)
        throw XCTSkip("The log viewer is a placeholder on Apple TV")
#else
        let app = try launchHome()
        // Through the Home button, not a link: on macOS a link starts the app anew, and the first
        // proxy then names the old process and cannot resolve a click.
        let settingsButton = element("home.settings", in: app)
        XCTAssertTrue(settingsButton.waitForExistence(timeout: Self.deviceCheckTimeout))
#if os(macOS)
        settingsButton.click()
#else
        settingsButton.tap()
#endif
        XCTAssertTrue(element(DeviceCheckScreen.settings, in: app).waitForExistence(timeout: Self.deviceCheckTimeout))
        // The sheet's first elements are replaced while it settles; click only a link whose frame
        // held for two reads.
        let link = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Logs'")).firstMatch
        try XCTSkipUnless(link.waitForExistence(timeout: 10), "The log viewer is not reachable from Settings")
        var frame = link.frame
        var stableReads = 0
        let deadline = Date().addingTimeInterval(10)
        while stableReads < 2, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            let current = link.exists ? link.frame : .null
            stableReads = current == frame ? stableReads + 1 : 0
            frame = current
        }
        try XCTSkipUnless(stableReads >= 2 && link.exists, "The log viewer is not reachable from Settings")
        // A click on the settling sheet can go unseen, so try again when the panel stays away.
        let panel = element(DeviceCheckScreen.logsPanel, in: app)
        for _ in 0..<3 where !panel.exists {
#if os(macOS)
            link.click()
#else
            link.tap()
#endif
            _ = panel.waitForExistence(timeout: 7)
        }
        XCTAssertTrue(panel.exists, "The log viewer did not open")
        checkpoint("tour-09-logs")
#endif
    }
    
    // MARK: - Abuse paths
    
    /// Links the app refuses (`AppCoordinator.handleDeepLink`): a query, a fragment, a path, a port,
    /// user information, an unknown host, and one over the 2048-byte bound. Each leaves Home on the
    /// screen. A link that names a known host is still handled afterwards.
    @MainActor
    func test10RefusedLink() throws {
        let app = try launchHome()
        let scheme = Self.deviceCheckScheme
        let refused = [
            "\(scheme)://settings?x=1",
            "\(scheme)://settings#x",
            "\(scheme)://settings/extra",
            "\(scheme)://settings:8080",
            "\(scheme)://user@settings",
            "\(scheme)://unknownhost",
            "\(scheme)://settings/" + String(repeating: "a", count: 2100)
        ]
        for (index, text) in refused.enumerated() {
            try openLink(deepLink(text), in: app)
            // A refused link changes nothing. On macOS `XCUIApplication.open` starts the app anew with
            // the link, so there it also covers a refused link at launch; on iOS the app is warm.
            XCTAssertTrue(
                element(DeviceCheckTab.home.screenIdentifier, in: app).waitForExistence(timeout: Self.deviceCheckTimeout),
                "Home left the screen"
            )
            Thread.sleep(forTimeInterval: 2)
            if index == refused.count - 1 {
                checkpoint("tour-10-refused-link")
            }
            assertTabSelected(.home, in: app)
            XCTAssertFalse(element(DeviceCheckScreen.settings, in: app).exists, "A refused link opened Settings")
            XCTAssertFalse(element(DeviceCheckScreen.help, in: app).exists, "A refused link opened Help")
        }
        
        try openLink(deepLink("\(scheme)://help"), in: app)
        XCTAssertTrue(element(DeviceCheckScreen.help, in: app).waitForExistence(timeout: Self.deviceCheckTimeout), "A valid link stopped working")
    }
    
    // MARK: - Support
    
    @MainActor
    private func launchHome() throws -> XCUIApplication {
        let app = launch(tab: .home)
        XCTAssertTrue(element(DeviceCheckTab.home.screenIdentifier, in: app).waitForExistence(timeout: Self.deviceCheckTimeout))
        assertTabSelected(.home, in: app, timeout: Self.deviceCheckTimeout)
        return app
    }
    
    @MainActor
    private func showTab(_ tab: DeviceCheckTab, checkpoint name: String) throws {
        try XCTSkipUnless(tab.isAvailable, "The \(tab.rawValue) tab does not exist on this platform")
        let app = launch(tab: tab)
        XCTAssertTrue(element(tab.screenIdentifier, in: app).waitForExistence(timeout: Self.deviceCheckTimeout))
        checkpoint(name)
        assertTabSelected(tab, in: app, timeout: Self.deviceCheckTimeout)
    }
}
