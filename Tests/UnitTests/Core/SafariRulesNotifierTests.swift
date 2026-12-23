//
//  SafariRulesNotifierTests.swift
//
//  Created on 23.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import Testing
@testable import WardAxis

/// Trust boundary: TB6. A message to the extension launches a closed Safari, and it goes to whatever
/// identifier it names, so these tests pin when one is sent and to whom. Safari and the system send are
/// replaced, so no test reaches either.
@Suite("Safari rules notifier")
struct SafariRulesNotifierTests {
    private static let hostID = "com.example.host"
    private static let extensionID = "com.example.host.safari"

    private struct Sent: Equatable {
        let messageName: String
        let extensionIdentifier: String
    }

    private final class Safari: Sendable {
        private struct State {
            var isRunning: Bool
            var sent: [Sent] = []
        }

        private let state: Mutex<State>
        private let failure: CocoaError?

        init(isRunning: Bool, failure: CocoaError? = nil) {
            state = Mutex(State(isRunning: isRunning))
            self.failure = failure
        }

        var isRunning: Bool {
            get { state.withLock { $0.isRunning } }
            set { state.withLock { $0.isRunning = newValue } }
        }

        /// Every send that was attempted, a failed one included.
        var sent: [Sent] {
            state.withLock { $0.sent }
        }

        func dispatch(_ messageName: String, _ extensionIdentifier: String) throws {
            state.withLock { $0.sent.append(Sent(messageName: messageName, extensionIdentifier: extensionIdentifier)) }
            if let failure {
                throw failure
            }
        }
    }

    private func host(extensionIdentifier: String? = extensionID) throws -> TemporaryBundle {
        var info: [String: Any] = ["CFBundleIdentifier": Self.hostID]
        if let extensionIdentifier {
            info[SafariRulesNotifier.extensionInfoKey] = extensionIdentifier
        }
        return try TemporaryBundle(info: info)
    }

    private func notifier(_ host: TemporaryBundle, _ safari: Safari) -> SafariRulesNotifier {
        SafariRulesNotifier(
            bundle: host.bundle,
            isSafariRunning: { safari.isRunning },
            dispatch: { try safari.dispatch($0, $1) }
        )
    }

#if os(macOS)
    @Test
    func `A closed Safari is sent nothing, because the message would launch it`() async throws {
        let host = try host()
        let safari = Safari(isRunning: false)

        await notifier(host, safari).requestRulesCheck()

        #expect(safari.sent.isEmpty)
    }

    @Test
    func `A running Safari gets one check request for the extension of the bundle`() async throws {
        let host = try host()
        let safari = Safari(isRunning: true)

        await notifier(host, safari).requestRulesCheck()

        #expect(safari.sent == [Sent(messageName: SafariRulesNotifier.messageName, extensionIdentifier: Self.extensionID)])
    }

    @Test
    func `Whether Safari runs is asked at each request`() async throws {
        let host = try host()
        let safari = Safari(isRunning: false)
        let notifier = notifier(host, safari)

        await notifier.requestRulesCheck()
        safari.isRunning = true
        await notifier.requestRulesCheck()
        safari.isRunning = false
        await notifier.requestRulesCheck()

        #expect(safari.sent.count == 1)
    }

    @Test(arguments: [
        nil,
        "",
        "$(SAFARI_EXTENSION_BUNDLE_ID)",
        "com.example.host",
        "com.example.host.",
        "com.evil.safari",
        "com.example.hostx.safari",
        "com.example.host.safari.extra",
        "com.example.host.safari "
    ] as [String?])
    func `An identifier that is missing or not a child of the host gets no message`(identifier: String?) async throws {
        let host = try host(extensionIdentifier: identifier)
        let safari = Safari(isRunning: true)

        await notifier(host, safari).requestRulesCheck()

        #expect(safari.sent.isEmpty)
    }

    @Test
    func `A send that fails is swallowed and not repeated`() async throws {
        let host = try host()
        let safari = Safari(isRunning: true, failure: CocoaError(.featureUnsupported))

        await notifier(host, safari).requestRulesCheck()

        #expect(safari.sent.count == 1)
    }
#else
    @Test
    func `No message is sent off macOS, where an app cannot message its extension`() async throws {
        let host = try host()
        let safari = Safari(isRunning: true)

        await notifier(host, safari).requestRulesCheck()

        #expect(safari.sent.isEmpty)
    }
#endif
}
