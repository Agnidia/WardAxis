//
//  ConsentServiceProtocol.swift
//
//  Created on 16.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// A protection that the app can turn on, each with its own consent (ADR 0013 D4, ADR 0041 D1).
///
/// A component joins this list only when the app can activate it: the Agent login item, the
/// transparent proxy and Mail stay fail-closed shells until their consent ships (ADR 0005 D2). The
/// Safari extension joins before it reads page text; its block rules read none (ADR 0042).
/// `CodingKeyRepresentable` makes the records a keyed JSON object, not an array of alternating keys and values.
enum ConsentComponent: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
    case networkFilter
    case dnsProxy
    case urlFilter
    case packetTunnel
    
    /// The revision of the text the user agreed to. A change to what the component inspects or sends
    /// raises it, and a record of a lower revision then reads as no consent, so the user is asked again.
    var copyRevision: Int {
        switch self {
        case .networkFilter, .dnsProxy, .urlFilter, .packetTunnel: 1
        }
    }
    
    /// The components this platform can turn on, in the order Settings lists them.
    static var availableOnThisPlatform: [ConsentComponent] {
#if os(macOS)
        [.networkFilter, .dnsProxy, .urlFilter]
#elseif os(iOS)
        [.urlFilter, .packetTunnel]
#elseif os(tvOS)
        [.packetTunnel]
#else
        []
#endif
    }
}

/// Why a consent change could not be stored. Fixed names only, never a path or a file byte.
enum ConsentError: Error, Equatable, Sendable {
    /// The app has no storage directory: no bundle identifier, or none that is one safe path component.
    case storageUnavailable
    case writeFailed
    case removeFailed
    
    var logName: String {
        switch self {
        case .storageUnavailable: "storageUnavailable"
        case .writeFailed: "writeFailed"
        case .removeFailed: "removeFailed"
        }
    }
}

/// The user's consent to each protection.
///
/// Contract: only ``grant(_:)`` creates consent, and every record that cannot be read as written by
/// this app reads as no consent. Withdrawal never fails open: a record that cannot be removed is
/// reported, and the caller still turns the protection off.
protocol ConsentServiceProtocol: Sendable {
    func hasConsent(for component: ConsentComponent) async -> Bool
    
    /// The components with consent at their current ``ConsentComponent/copyRevision``.
    func granted() async -> Set<ConsentComponent>
    
    func grant(_ component: ConsentComponent) async throws(ConsentError)
    
    func withdraw(_ component: ConsentComponent) async throws(ConsentError)
    
    /// Emits after each successful ``grant(_:)`` or ``withdraw(_:)``, so a tab re-reads its answer.
    /// The buffer keeps only the newest signal: a consumer reads the store, not the event.
    func changes() async -> AsyncStream<Void>
}
