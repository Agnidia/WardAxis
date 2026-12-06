//
//  DNSReloadBackoff.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// The wait between two reads of a configuration that could not be read at start.
///
/// The provider denies every query while it cannot read its policy, so a retry that comes
/// too late keeps the Mac without DNS, and one that comes too often spends the preferences
/// daemon's time. The delay doubles from one second and stops at ``maximum``.
public struct DNSReloadBackoff: Sendable, Equatable {
    public static let initial: Duration = .seconds(1)
    public static let maximum: Duration = .seconds(30)
    
    private var next: Duration = initial
    
    public init() {}
    
    /// The delay before the next try, then the delay after it: 1, 2, 4, 8, 16, 30, 30, ... seconds.
    public mutating func nextDelay() -> Duration {
        let current = next
        next = min(next * 2, Self.maximum)
        return current
    }
    
    /// Back to ``initial``, after a read that worked.
    public mutating func reset() {
        next = Self.initial
    }
}
