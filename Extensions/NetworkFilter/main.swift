//
//  main.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import NetworkExtension
import WardAxisFilter
import WardAxisTelemetry

/// The composition root of the extension (ADR 0030 D2). The recorder and the listener are
/// locals of this function, not globals: the system checks the Mach service in once per
/// process, so they are made here once and live until the process ends. The system creates
/// the provider itself, so it receives the recorder through one write-once handoff.
private func runNetworkFilter() {
    enableFilterLogging()
    let diagnostics = ProviderDiagnosticsRecorder()
    let listener = openDiagnosticsListener(recorder: diagnostics)
    FilterDataProvider.inject(diagnostics: diagnostics)
    // The listener is never invalidated: a second check-in of the service is not allowed.
    withExtendedLifetime(listener) {
        autoreleasepool {
            NEProvider.startSystemExtensionMode()
        }
        dispatchMain()
    }
}

/// `nil` when the configuration is invalid: the app then reads the provider as unavailable (TB2).
private func openDiagnosticsListener(recorder: ProviderDiagnosticsRecorder) -> ProviderDiagnosticsListener? {
    guard let listener = ProviderDiagnosticsListener.make(for: .main, recorder: recorder) else {
        Log(category: .filter).error("Diagnostics channel not opened: invalid configuration", privacy: .public)
        return nil
    }
    listener.resume()
    return listener
}

/// The filter category stays on in every preset, so the listener's failure line is written.
/// Only this process's `filter` category is turned on; its lines carry no flow field.
private func enableFilterLogging() {
    var configuration = Log.configuration
    configuration.categoryStates[.filter] = true
    Log.configure(configuration)
}

runNetworkFilter()
