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
/// so a drop reason is written. Its lines carry only counters and fixed reason names: no
/// name, address or message byte.
private func enableDNSLogging() {
    var configuration = Log.configuration
    configuration.categoryStates[.dns] = true
    Log.configure(configuration)
}

enableDNSLogging()

autoreleasepool {
    NEProvider.startSystemExtensionMode()
}

dispatchMain()
