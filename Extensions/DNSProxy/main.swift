//
//  main.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import NetworkExtension
import WardAxisDNSPolicy
import WardAxisFilter
import WardAxisTelemetry

/// Turns the `dns` category on in this process, whatever the build's logging preset sets,
/// so a drop reason is written. Its lines carry counters, fixed reason names and `.private`
/// audit verdicts and policy identifiers: no name, address or message byte.
private func enableDNSLogging() {
    var configuration = Log.configuration
    configuration.categoryStates[.dns] = true
    Log.configure(configuration)
}

/// The composition root of the extension (ADR 0033 D7, D6b). The system creates the provider
/// itself, and each provider owns its policy lifecycle. Only what lives as long as the process
/// is handed over, through the write-once slot of ADR 0030 D2: the inbox, which the listener
/// serves and each provider's session registers with, and the store of the last accepted
/// policy. The listener is a local of this function, not a global: the system checks the Mach
/// service in once per process.
private func runDNSProxy() {
    enableDNSLogging()
    let handover = DNSProxyHandover(inbox: DNSPolicyInbox(), store: DNSPolicyStore(fileURL: policyFileURL()))
    let listener = openPolicyListener(inbox: handover.inbox)
    DNSProxyProvider.inject(handover)
    // The listener is never invalidated: a second check-in of the service is not allowed.
    withExtendedLifetime(listener) {
        autoreleasepool {
            NEProvider.startSystemExtensionMode()
        }
        dispatchMain()
    }
}

/// The file of the last accepted policy, inside the extension's own sandbox container (it runs as
/// root, so the container is root's). `nil` when the system names no such directory: the store then
/// reads as unreadable, so the provider blocks every query instead of running on a guess.
private func policyFileURL() -> URL? {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    guard let base else {
        Log(category: .dns).error("DNS policy store not opened: no application support directory", privacy: .public)
        return nil
    }
    return base.appendingPathComponent("DNSProxy", isDirectory: true).appendingPathComponent("policy.json")
}

/// `nil` when the configuration is invalid: the app then reads the provider as not running (TB2),
/// and the provider keeps the stored policy.
private func openPolicyListener(inbox: DNSPolicyInbox) -> ProviderChannelListener? {
    guard let listener = ProviderChannelListener.dnsProxy(for: .main, onApply: { inbox.apply($0) }) else {
        Log(category: .dns).error("Policy channel not opened: invalid configuration", privacy: .public)
        return nil
    }
    listener.resume()
    return listener
}

runDNSProxy()
