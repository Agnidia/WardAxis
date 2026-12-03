//
//  AuditVerdictBuffer.swift
//
//  Created on 29.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization

/// The hand-off behind ``PolicySnapshotStore``'s `onAuditOnly` (ADR 0024 D4):
/// `PolicySnapshotStore(onAuditOnly: buffer.append)`.
///
/// Fixed capacity, storage allocated once, so ``append(_:)`` on the decision path
/// never allocates, blocks on I/O or grows (TB10). When full it drops the oldest
/// verdict and counts it: a flood of audit hits cannot hide the newest ones, and
/// the loss stays visible.
public final class AuditVerdictBuffer: Sendable {
    public struct Drain: Sendable, Hashable {
        /// Oldest first.
        public let verdicts: [PolicyVerdict]
        
        /// Verdicts overwritten since the previous drain.
        public let dropped: Int
    }
    
    private struct Ring: ~Copyable {
        var slots: [PolicyVerdict?]
        /// Cleared storage of the same size, swapped in by a drain so the lock never covers
        /// an allocation, a copy or a release; empty only while a drain runs.
        var spare: [PolicyVerdict?]
        var start = 0
        var count = 0
        var dropped = 0
    }
    
    public let capacity: Int
    private let ring: Mutex<Ring>
    
    /// Serializes drains, so each one finds the spare storage in place.
    private let drainLock = Mutex(())
    
    /// The capacity is clamped to `1...PolicyLimits.auditBufferMaximumCapacity`: the buffer
    /// always keeps the newest verdict, and its one allocation stays bounded.
    public init(capacity: Int = PolicyLimits.auditBufferCapacity) {
        self.capacity = min(max(1, capacity), PolicyLimits.auditBufferMaximumCapacity)
        ring = Mutex(Ring(
            slots: [PolicyVerdict?](repeating: nil, count: self.capacity),
            spare: [PolicyVerdict?](repeating: nil, count: self.capacity)
        ))
    }
    
    public func append(_ verdict: PolicyVerdict) {
        // The overwritten verdict is moved out and released after the lock, so a full
        // buffer under a flood never frees memory while other callbacks wait.
        var overwritten: PolicyVerdict? = verdict
        ring.withLock { ring in
            let capacity = ring.slots.count
            if ring.count == capacity {
                swap(&ring.slots[ring.start], &overwritten)
                ring.start = (ring.start + 1) % capacity
                ring.dropped &+= 1
            } else {
                swap(&ring.slots[(ring.start + ring.count) % capacity], &overwritten)
                ring.count += 1
            }
        }
    }
    
    /// Empties the buffer and resets the dropped count; off the decision path.
    ///
    /// Under the lock that ``append(_:)`` takes, a drain only swaps two storage
    /// references and resets three counters. Copying the verdicts out and releasing
    /// them happen after the lock is released, so a drain never stalls the decision path.
    public func drain() -> Drain {
        drainLock.withLock { _ in
            var (taken, start, count, dropped) = ring.withLock { ring in
                let taken = ring.slots
                ring.slots = ring.spare
                ring.spare = []
                let snapshot = (taken, ring.start, ring.count, ring.dropped)
                ring.start = 0
                ring.count = 0
                ring.dropped = 0
                return snapshot
            }
            let capacity = taken.count
            var verdicts: [PolicyVerdict] = []
            verdicts.reserveCapacity(count)
            while count > 0 {
                if let verdict = taken[start] {
                    verdicts.append(verdict)
                }
                taken[start] = nil
                start = (start + 1) % capacity
                count -= 1
            }
            // Slots outside the live range are already nil, so `taken` is the cleared spare.
            ring.withLock { ring in
                swap(&ring.spare, &taken)
            }
            return Drain(verdicts: verdicts, dropped: dropped)
        }
    }
}
