//
//  WriteOnceSlot.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Synchronization

/// The one handoff from an extension's `main.swift` to a provider the system creates with
/// `init()` (ADR 0030 D2). The first value set stays: nothing set later can swap what a listener
/// already serves.
public final class WriteOnceSlot<Value: Sendable>: Sendable {
    private let slot = Mutex<Value?>(nil)
    
    public init() {}
    
    /// Keeps `value` when the slot is empty; does nothing otherwise.
    public func set(_ value: Value) {
        slot.withLock { current in
            guard current == nil else { return }
            current = value
        }
    }
    
    /// The value set, or `nil` before the handoff. The caller decides the fallback, because it
    /// differs per provider: fail open or fail closed.
    public var value: Value? {
        slot.withLock { $0 }
    }
}
