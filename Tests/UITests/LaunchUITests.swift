//
//  LaunchUITests.swift
//
//  Created on 08.03.2023.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import XCTest

final class LaunchUITests: XCTestCase {
    /// Cold launch and a deep link both finish well inside this on a loaded runner.
    private static let appearanceTimeout: TimeInterval = 10
    
    override func setUpWithError() throws {
        continueAfterFailure = false
    }
    
    @MainActor
    func testLaunchPerformance() throws {
        // Launch-performance metrics are non-deterministic on the macOS unit-test target
        // (no simulator cold-launch semantics). Skip to avoid flaky CI failures.
        try XCTSkipIf(
            ProcessInfo.processInfo.environment["SIMULATOR_RUNTIME_VERSION"] == nil,
            "Launch performance skipped on macOS — non-deterministic on unit-test target"
        )
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
    
    @MainActor
    func testSettingsDeepLinkOnColdLaunch() throws {
        let app = XCUIApplication()
        app.terminate()
        try openLink(link("settings"), in: app)
        XCTAssertTrue(element(DeviceCheckScreen.settings, in: app).waitForExistence(timeout: Self.appearanceTimeout))
    }
    
    @MainActor
    func testHelpDeepLinkOnWarmLaunch() throws {
        let app = XCUIApplication()
        // Without it a direct launch on macOS 27 can restore no window, so Home never appears.
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(element(DeviceCheckTab.home.screenIdentifier, in: app).waitForExistence(timeout: Self.appearanceTimeout))
        try openLink(link("help"), in: app)
        XCTAssertTrue(element(DeviceCheckScreen.help, in: app).waitForExistence(timeout: Self.appearanceTimeout))
        try openLink(link("home"), in: app)
        XCTAssertTrue(element(DeviceCheckTab.home.screenIdentifier, in: app).waitForExistence(timeout: Self.appearanceTimeout))
        XCTAssertFalse(element(DeviceCheckScreen.help, in: app).exists)
    }
    
    @MainActor
    private func link(_ host: String) throws -> URL {
        try deepLink("\(Self.deviceCheckScheme)://\(host)")
    }
}
