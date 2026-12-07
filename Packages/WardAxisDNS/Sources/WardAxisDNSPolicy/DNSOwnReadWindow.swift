//
//  DNSOwnReadWindow.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// Tells the provider's own configuration reads apart from changes made elsewhere.
///
/// The notification carries no sender, and the provider's own `loadFromPreferences` can post
/// it (ADR 0026). Reacting to it would loop forever, so a notification during an own read, or
/// within ``quietPeriod`` after it, is ignored. A change saved by the app in that window is
/// seen at the next notification or start.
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
