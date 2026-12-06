//
//  DNSOwnReadWindow.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// Tells a change notification the provider caused from one made elsewhere.
///
/// `NEDNSProxyConfigurationDidChange` carries no sender, and the provider's own
/// `loadFromPreferences` can post it (ADR 0026). A reload on every notification would then
/// cause the next one, without end. A notification that arrives while an own read runs, or
/// within ``quietPeriod`` after it, is not acted on.
///
/// The trade-off is the one the app's own windows make: a change saved by the app inside
/// that window is seen only at the next notification or the next start.
public struct DNSOwnReadWindow: Sendable {
    public static let quietPeriod: Duration = .seconds(1)
    
    private var running = 0
    private var quietUntil: ContinuousClock.Instant?
    
    public init() {}
    
    public mutating func begin() {
        running += 1
    }
    
    public mutating func end(at now: ContinuousClock.Instant) {
        running = max(0, running - 1)
        quietUntil = now + Self.quietPeriod
    }
    
    public func shouldDeliver(at now: ContinuousClock.Instant) -> Bool {
        guard running == 0 else { return false }
        guard let quietUntil else { return true }
        return now >= quietUntil
    }
}
