//
//  DeviceCheckSupport.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import XCTest

/// Which device checks the run may execute, from the `WARDAXIS_DEVICE_CHECKS` environment variable
/// of the `WardAxisDeviceChecks` scheme: a comma-separated list of ``Suite`` names. Unset, empty, or a
/// list with an unknown name means none, so the normal gate never runs them.
///
/// Trust boundary: the host script to the lab device. Only `url-filter`, `safari` and `dns-tunnel` allow
/// the run to answer a system prompt, so a prompt is never tapped in a normal test run or in the
/// read-only tour.
struct DeviceChecksMode {
    enum Suite: String {
        case tour
        case urlFilter = "url-filter"
        case dnsTunnel = "dns-tunnel"
        case safari
    }
    
    static let environmentKey = "WARDAXIS_DEVICE_CHECKS"
    
    static var current: DeviceChecksMode {
        DeviceChecksMode(ProcessInfo.processInfo.environment[environmentKey] ?? "")
    }
    
    private let suites: Set<Suite>
    
    init(_ list: String) {
        let names = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let known = names.compactMap(Suite.init(rawValue:))
        suites = known.count == names.count ? Set(known) : []
    }
    
    func includes(_ suite: Suite) -> Bool {
        suites.contains(suite)
    }
    
    /// The suites that turn the URL filter on, which shows its system prompt.
    var mayAnswerURLFilterPrompt: Bool {
        includes(.urlFilter) || includes(.safari)
    }
}

/// The `AppCoordinator.Tab` raw values this target launches on; an independent copy, so a renamed
/// tab fails here.
enum DeviceCheckTab: String, CaseIterable {
    case home
    case decisions
    case networkFilter
    case dnsProxy
    case urlFilter
    case packetTunnel
    
    /// The tab exists on this platform; the app ignores an unavailable one and opens on Home.
    var isAvailable: Bool {
        switch self {
        case .home, .decisions:
            true
        case .networkFilter, .dnsProxy:
#if os(macOS)
            true
#else
            false
#endif
        case .urlFilter:
#if os(macOS) || os(iOS)
            true
#else
            false
#endif
        case .packetTunnel:
#if os(iOS) || os(tvOS)
            true
#else
            false
#endif
        }
    }
    
    var screenIdentifier: String {
        "screen.\(rawValue)"
    }
    
    /// The English tab title; the app is pinned to English at launch.
    var title: String {
        switch self {
        case .home: "Home"
        case .decisions: "Decisions"
        case .networkFilter: "Network Filter"
        case .dnsProxy: "DNS Protection"
        case .urlFilter: "URL Filter"
        case .packetTunnel: "DNS Protection"
        }
    }
}

/// The screen identifiers of `AccessibilityID.Screen` that are not tabs; an independent copy.
enum DeviceCheckScreen {
    static let settings = "screen.settings"
    static let help = "screen.help"
    static let providerDiagnostics = "screen.providerDiagnostics"
    static let logsPanel = "logs.panel"
}

extension XCTestCase {
    /// Cold launch and a tab switch both finish well inside this on a loaded device.
    static var deviceCheckTimeout: TimeInterval {
        20
    }
    
    /// `APP_URL_SCHEME` of the App Store build.
    static var deviceCheckScheme: String {
        "wardaxis"
    }
    
    /// Launches the app, on `tab` when given. `-WardAxisInitialTab` and the `-WardAxisDemo*` arguments
    /// act in a Debug build only; the scheme builds Debug.
    ///
    /// The app is pinned to English, because the checks read its strings.
    @MainActor
    func launch(tab: DeviceCheckTab?, arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
#if os(macOS)
        // Without it a direct launch on macOS 27 can restore no window, so no screen appears.
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
#endif
        if let tab {
            app.launchArguments += ["-WardAxisInitialTab", tab.rawValue]
        }
        app.launchArguments += arguments
        app.launch()
        return app
    }
    
    /// Attaches a screenshot of the main screen under exactly `name`; the host script finds it by
    /// that name. Kept always, also when the run passes.
    @MainActor
    func checkpoint(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    
    @MainActor
    func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }
    
    /// Whether `tab` is the selected one, and how that was decided. A screen identifier alone proves
    /// nothing, because a `TabView` can keep the screens of other tabs in the hierarchy.
    ///
    /// The tab items are looked up as tab bar buttons, tabs, segmented control buttons, radio
    /// buttons and buttons, since the bottom bar of an iPhone, the top pill of an iPad and the macOS
    /// and tvOS bars expose them differently. The tab counts as selected when its item reads selected.
    /// When no tab item reads selected, the selection is not exposed, and the check falls back to a
    /// hittable screen of the tab.
    @MainActor
    func tabSelection(_ tab: DeviceCheckTab, in app: XCUIApplication) -> (isSelected: Bool, path: String) {
        var anyTabReadsSelected = false
        var ownItem: (path: String, isSelected: Bool)?
        for candidate in DeviceCheckTab.allCases where candidate.isAvailable {
            guard let item = tabItem(candidate, in: app) else {
                continue
            }
            let selected = readsSelected(item.element)
            anyTabReadsSelected = anyTabReadsSelected || selected
            if candidate == tab {
                ownItem = (item.path, selected)
            }
        }
        if anyTabReadsSelected, let ownItem {
            return (ownItem.isSelected, "tab item \(ownItem.path)")
        }
        if anyTabReadsSelected {
            return (false, "another tab item reads selected, none for this tab")
        }
        let screen = element(tab.screenIdentifier, in: app)
        let found = ownItem == nil ? "no tab item found" : "tab item \(ownItem?.path ?? "") does not expose selection"
        return (screen.exists && screen.isHittable, "\(found); screen hittable")
    }
    
    @MainActor
    private func tabItem(_ tab: DeviceCheckTab, in app: XCUIApplication) -> (element: XCUIElement, path: String)? {
        let queries: [(String, XCUIElementQuery)] = [
            ("tabBars.buttons", app.tabBars.buttons),
            ("tabs", app.descendants(matching: .tab)),
            ("segmentedControls.buttons", app.segmentedControls.buttons),
            ("radioButtons", app.radioButtons),
            ("buttons", app.buttons)
        ]
        for (path, query) in queries {
            let item = query.matching(NSPredicate(format: "label == %@", tab.title)).firstMatch
            if item.exists {
                return (item, path)
            }
        }
        return nil
    }
    
    @MainActor
    private func readsSelected(_ item: XCUIElement) -> Bool {
        if item.isSelected {
            return true
        }
        let value = "\(item.value ?? "")".lowercased()
        return value == "1" || value == "selected"
    }
    
    /// Fails, naming the path the check used, unless `tab` is the selected one within `timeout`.
    @MainActor
    func assertTabSelected(_ tab: DeviceCheckTab, in app: XCUIApplication, timeout: TimeInterval = 0) {
        let deadline = Date().addingTimeInterval(timeout)
        var result = tabSelection(tab, in: app)
        while !result.isSelected, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            result = tabSelection(tab, in: app)
        }
        XCTAssertTrue(result.isSelected, "\(tab.title) is not the selected tab (\(result.path))")
    }
    
    @MainActor
    func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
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
    func deepLink(_ text: String) throws -> URL {
        try XCTUnwrap(URL(string: text), "Not a URL")
    }
    
    /// Opens `url`, in the app under test on macOS, so another installed copy cannot take it.
    @MainActor
    func openLink(_ url: URL, in app: XCUIApplication) {
#if os(macOS)
        app.open(url)
#else
        XCUIDevice.shared.system.open(url)
#endif
    }
}

#if os(iOS) || os(tvOS)

@MainActor
extension XCTestCase {
    /// Taps Allow on the system prompt that asks to add WardAxis's VPN configuration, when one shows
    /// within `timeout`; `true` when it answered.
    func allowWardAxisVPNPrompt(timeout: TimeInterval) -> Bool {
        answerWardAxisVPNPrompt(with: "Allow", timeout: timeout)
    }
    
    /// Declines the prompt, such as one a failed run left open; `true` when it answered.
    func declineWardAxisVPNPrompt(timeout: TimeInterval) -> Bool {
        answerWardAxisVPNPrompt(with: "Don’t Allow", timeout: timeout)
    }
    
    /// Refuses unless the run allows the tunnel checks, and answers only an alert that names
    /// WardAxis and mentions VPN.
    private func answerWardAxisVPNPrompt(with answer: String, timeout: TimeInterval) -> Bool {
        guard DeviceChecksMode.current.includes(.dnsTunnel) else {
            XCTFail("A VPN prompt may be answered only when \(DeviceChecksMode.environmentKey) includes dns-tunnel")
            return false
        }
        // The system writes Don't with a typographic apostrophe; either form matches.
        let labels = [answer, answer.replacingOccurrences(of: "’", with: "'")]
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            for host in systemPromptHosts {
                let alert = host.alerts.matching(NSPredicate(format: "label CONTAINS[c] 'WardAxis'")).firstMatch
                let button = alert.buttons.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
                if alert.exists, button.exists, mentionsVPN(alert) {
                    return press(button, in: host, sideways: true)
                }
            }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < deadline
        return false
    }
    
    /// Taps `element`, or on tvOS moves the focus to it and presses Select; `false` when the focus
    /// never reached it. `root` is the app that shows the element. `sideways` also moves left and
    /// right, which only a screen without the top tab bar allows: there it would switch the tab.
    @discardableResult
    func press(_ element: XCUIElement, in root: XCUIApplication, sideways: Bool = false) -> Bool {
#if os(tvOS)
        let directions: [XCUIRemote.Button] = sideways ? [.right, .left, .down, .up] : [.down, .up]
        for direction in directions {
            for _ in 0..<8 {
                if isFocused(element, in: root) {
                    XCUIRemote.shared.press(.select)
                    return true
                }
                XCUIRemote.shared.press(direction)
                Thread.sleep(forTimeInterval: 0.4)
            }
        }
        return false
#else
        element.tap()
        return true
#endif
    }

#if os(tvOS)
    /// A focused row is often the cell around the control, which then does not read focused itself.
    private func isFocused(_ element: XCUIElement, in root: XCUIApplication) -> Bool {
        guard element.exists else {
            return false
        }
        if element.hasFocus {
            return true
        }
        let focused = root.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard focused.exists else {
            return false
        }
        let target = element.frame
        return focused.frame.contains(CGPoint(x: target.midX, y: target.midY))
    }
#endif

    /// Where iOS and tvOS show a system alert for the app.
    private var systemPromptHosts: [XCUIApplication] {
#if os(tvOS)
        [XCUIApplication(bundleIdentifier: "com.apple.PineBoard"), XCUIApplication()]
#else
        [XCUIApplication(bundleIdentifier: springboardIdentifier)]
#endif
    }
    
    private func mentionsVPN(_ alert: XCUIElement) -> Bool {
        let texts = alert.staticTexts
        let limit = min(texts.count, 10)
        let all = ([alert.label] + (0..<limit).map { texts.element(boundBy: $0).label }).joined(separator: " ")
        return all.localizedCaseInsensitiveContains("VPN")
    }
}

#endif

#if os(iOS)

private let springboardIdentifier = "com.apple.springboard"
private let safariIdentifier = "com.apple.mobilesafari"
/// `SAFARI_EXTENSION_BUNDLE_ID` of the App Store build; Settings uses it as the row's identifier.
private let safariExtensionIdentifier = "com.agnidia.wardaxis.safari"

@MainActor
extension XCTestCase {
    /// Taps Allow on a system prompt from WardAxis about its URL filter, when one shows within
    /// `timeout`; `true` when it tapped. Refuses to act unless the run allows the URL filter checks,
    /// and answers only an alert that names WardAxis and mentions a filter or URLs, so no other
    /// prompt gets an answer.
    func allowWardAxisSystemPrompt(timeout: TimeInterval) -> Bool {
        guard DeviceChecksMode.current.mayAnswerURLFilterPrompt else {
            XCTFail("A system prompt may be answered only when \(DeviceChecksMode.environmentKey) includes url-filter or safari")
            return false
        }
        let springboard = XCUIApplication(bundleIdentifier: springboardIdentifier)
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            let alert = springboard.alerts.matching(NSPredicate(format: "label CONTAINS[c] 'WardAxis'")).firstMatch
            let allow = alert.buttons.matching(NSPredicate(format: "label == 'Allow'")).firstMatch
            if alert.exists, allow.exists, allow.isHittable, isURLFilterPrompt(alert) {
                allow.tap()
                return true
            }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < deadline
        return false
    }
    
    /// The prompt's title and message mention a filter or URLs; the exact iOS wording is not fixed
    /// here, so this is the loose form.
    private func isURLFilterPrompt(_ alert: XCUIElement) -> Bool {
        let texts = alert.staticTexts
        let limit = min(texts.count, 10)
        let all = ([alert.label] + (0..<limit).map { texts.element(boundBy: $0).label }).joined(separator: " ").lowercased()
        return all.contains("filter") || all.contains("url")
    }
    
    // MARK: URL filter switch
    
    /// Launches the app on the URL Filter tab and waits for its switch.
    func openURLFilterTab(arguments: [String]) -> XCUIApplication {
        let app = launch(tab: .urlFilter, arguments: arguments)
        XCTAssertTrue(element(DeviceCheckTab.urlFilter.screenIdentifier, in: app).waitForExistence(timeout: Self.deviceCheckTimeout))
        XCTAssertTrue(urlFilterSwitch(in: app).waitForExistence(timeout: Self.deviceCheckTimeout), "The filter switch did not appear")
        return app
    }
    
    /// Sets the filter switch to `on` and waits for the screen to show it. The switch stays disabled
    /// until the configuration was read, so wait for it to enable before the tap.
    func setURLFilter(on: Bool, in app: XCUIApplication, answeringPrompt: Bool = false) {
        let toggle = urlFilterSwitch(in: app)
        if readsOn(toggle) == on {
            return
        }
        XCTAssertTrue(waitUntil(Self.deviceCheckTimeout) { toggle.isEnabled }, "The filter switch stayed disabled")
        // The switch element spans the row; only its trailing end is the control.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let mayAskPasscode = on && answeringPrompt
        if mayAskPasscode {
            // The consent screen comes before the system prompt (ADR 0041 D3). It shows only while the
            // app holds no consent, and a lab device keeps it across runs, so it may not show.
            let allow = app.buttons["consent.allowButton"]
            if allow.waitForExistence(timeout: 10) {
                allow.tap()
            }
            // The prompt shows only while the system holds no allowed configuration, so it may not show.
            _ = allowWardAxisSystemPrompt(timeout: 15)
        }
        // Two minutes for a passcode, which only a person types. "passcode" makes the host script
        // report a person step.
        let hint = mayAskPasscode ? "; the system may still wait for the passcode after its prompt" : ""
        XCTAssertTrue(waitUntil(mayAskPasscode ? 120 : 30) { readsOn(toggle) == on }, "The filter switch did not turn \(on ? "on" : "off")\(hint)")
    }
    
    /// Turns the filter off whatever state the run ended in, and fails unless the switch reads off.
    /// `arguments` name a demo policy, because the tab load saves the policy.
    func turnURLFilterOff(arguments: [String]) {
        // Continue after a failed step, so this still reports its own outcome.
        continueAfterFailure = true
        let app = launch(tab: .urlFilter, arguments: arguments)
        let toggle = urlFilterSwitch(in: app)
        guard toggle.waitForExistence(timeout: Self.deviceCheckTimeout) else {
            XCTFail("The filter may still be on: the switch did not appear")
            return
        }
        if readsOn(toggle) {
            setURLFilter(on: false, in: app)
        }
        XCTAssertFalse(readsOn(toggle), "The filter may still be on: the switch does not read off")
    }
    
    private func urlFilterSwitch(in app: XCUIApplication) -> XCUIElement {
        app.switches["urlFilter.toggle"]
    }
    
    private func readsOn(_ toggle: XCUIElement) -> Bool {
        (toggle.value as? String) == "1"
    }
    
    // MARK: Safari extension switch
    
    /// Sets every switch of the WardAxis page in Settings, Apps, Safari, Extensions: the extension itself,
    /// each Safari profile and Private Browsing. Fails unless all of them hold the wanted state, so a suite
    /// never runs with the extension in the wrong one.
    ///
    /// Trust boundary: the host script to the lab device. Refuses to act outside the suites that need the
    /// switch, finds each page by its identifier, and taps switches on the page of ``safariExtensionIdentifier``
    /// only. A passcode stays with a person.
    func setSafariExtension(on: Bool) {
        guard DeviceChecksMode.current.mayAnswerURLFilterPrompt else {
            XCTFail("The Safari extension may be switched only when \(DeviceChecksMode.environmentKey) includes url-filter or safari")
            return
        }
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        // Settings opens on its last page otherwise.
        settings.terminate()
        settings.launch()
        defer { settings.terminate() }
        for page in ["com.apple.settings.apps", safariIdentifier, "WEB_EXTENSIONS", safariExtensionIdentifier] {
            guard openSettingsPage(page, in: settings) else {
                XCTFail("Settings shows no \(page), so the Safari extension could not be switched")
                return
            }
        }
        // The row switch has an identifier; the control inside it has none.
        let switches = settings.switches.matching(NSPredicate(format: "identifier != ''"))
        XCTAssertTrue(switches.firstMatch.waitForExistence(timeout: Self.deviceCheckTimeout), "The extension page shows no switch")
        // A switch can appear or go away when the one above it changes, so read them again each time.
        let isSet = waitUntil(120) {
            guard let next = switches.allElementsBoundByIndex.first(where: { $0.isHittable && $0.isEnabled && readsOn($0) != on }) else {
                return true
            }
            next.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            Thread.sleep(forTimeInterval: 2)
            return false
        }
        // The host script reads "Safari extension is on|off" as a person step.
        XCTAssertTrue(
            isSet && readsOn(switches.firstMatch) == on,
            "The Safari extension is \(on ? "off" : "on") and the switch in Settings did not change it"
        )
    }
    
    /// Taps the row `identifier`, scrolling to it. On an iPad the first page is a sidebar of its own.
    private func openSettingsPage(_ identifier: String, in settings: XCUIApplication) -> Bool {
        let sidebar = settings.collectionViews["com.apple.settings.sidebar.collectionView"]
        let row = settings.descendants(matching: .any).matching(identifier: identifier).firstMatch
        var swipes = 0
        while !(row.waitForExistence(timeout: 2) && row.isHittable) {
            guard swipes < 12 else { return false }
            swipes += 1
            if identifier == "com.apple.settings.apps", sidebar.exists {
                sidebar.swipeUp()
            } else {
                settings.swipeUp()
            }
        }
        row.tap()
        return true
    }
    
    // MARK: Safari
    
    /// Opens `url` in a fresh Safari and returns which known page it settles on, or `.undecided`
    /// when none appears before `timeout`. Markers avoid apostrophes, which Safari types as U+2019,
    /// and Safari's no-break spaces are read as spaces.
    /// No page text is read out or logged; only the presence of a marker is queried.
    ///
    /// `keepingSafariOpen` leaves a running Safari alone, for a check of what reaches its extension
    /// without a restart. Give each such call its own URL, so that no cached page answers.
    func safariOutcome(opening url: URL, timeout: TimeInterval = 40, keepingSafariOpen: Bool = false) -> SafariOutcome {
        let safari = XCUIApplication(bundleIdentifier: safariIdentifier)
        // A restored tab of an earlier step would otherwise answer for the new page.
        if !keepingSafariOpen, safari.state != .notRunning {
            safari.terminate()
        }
        XCUIDevice.shared.system.open(url)
        _ = safari.wait(for: .runningForeground, timeout: 20)
        if keepingSafariOpen {
            // The page of the call before stays on screen until the new one replaces it.
            Thread.sleep(forTimeInterval: 6)
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 1)
            // A query for a web content element can miss what the snapshot holds, so the snapshot
            // text is searched; it is never stored or logged.
            let snapshot = safari.debugDescription.lowercased().replacingOccurrences(of: "\u{00A0}", with: " ")
            for outcome in SafariOutcome.decided where outcome.markers.contains(where: { snapshot.contains($0) }) {
                return outcome
            }
        }
        // The tree stays in the local result bundle only (ADR 0039 D3), to show why no page settled.
        let tree = XCTAttachment(string: safari.debugDescription)
        tree.name = "safari-tree"
        tree.lifetime = .keepAlways
        XCTContext.runActivity(named: "Safari page did not settle") { $0.add(tree) }
        return .undecided
    }
}

/// The pages a step can end on in Safari (iOS 27.2.1 and 27.3 wording).
enum SafariOutcome: Equatable {
    /// "Safari can't open the page because it couldn't load any data": the request was denied. A
    /// filter that fails closed shows the same page; the report's PIR request counts tell them apart.
    case blocked
    /// "The URL was blocked by a content blocker": the rules of the Safari extension, never the URL filter.
    case contentBlocked
    /// The page of the unlisted site loaded.
    case allowed
    /// The name did not resolve, which is not proof of the filter.
    case nameNotFound
    case undecided
    
    static let decided: [SafariOutcome] = [.blocked, .contentBlocked, .allowed, .nameNotFound]
    
    var markers: [String] {
        switch self {
        case .blocked: ["load any data"]
        case .contentBlocked: ["content blocker"]
        case .allowed: ["documentation examples"]
        case .nameNotFound: ["find the server", "be found"]
        case .undecided: []
        }
    }
}

#endif
