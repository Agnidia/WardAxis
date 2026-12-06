//
//  main.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import NetworkExtension
import WardAxisTelemetry

/// Turns the `dns` category on in this process, whatever the build's logging preset sets,
/// so a drop reason is written. Its lines carry counters, fixed reason names and `.private`
/// audit verdicts and policy identifiers: no name, address or message byte.
private func enableDNSLogging() {
    var configuration = Log.configuration
    configuration.categoryStates[.dns] = true
    Log.configure(configuration)
}

/// The composition root of the extension (ADR 0033 D7). The system creates the provider
/// itself, and each provider owns its policy lifecycle, so there is nothing to hand over: the
/// write-once slot of ADR 0030 D2 is for objects that live as long as the process.
private func runDNSProxy() {
    enableDNSLogging()
    autoreleasepool {
        NEProvider.startSystemExtensionMode()
    }
    dispatchMain()
}

runDNSProxy()
