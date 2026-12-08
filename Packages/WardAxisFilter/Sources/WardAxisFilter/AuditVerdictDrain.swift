//
//  AuditVerdictDrain.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Dispatch
import Synchronization
import WardAxisPolicy
import WardAxisTelemetry

/// Drains a provider's audit-only verdicts off the decision path, on a timer of its own, and
/// writes them to the provider's log category (ADR 0024). Sendable, so a start task can arm it
/// without touching the provider.
public final class AuditVerdictDrain: Sendable {
    /// How long verdicts wait in the buffer before they are written. The buffer is bounded, so a
    /// longer wait drops more of a burst and a shorter one wakes the provider more often.
    public static let interval: DispatchTimeInterval = .seconds(10)
    
    private let logger: Log
    private let queue: DispatchQueue
    private let timer = Mutex<DispatchSourceTimer?>(nil)
    
    /// `label` names the timer's queue in a crash report; `logger` is the provider's category.
    public init(label: String, logger: Log) {
        self.logger = logger
        queue = DispatchQueue(label: label, qos: .utility)
    }
    
    /// Starts draining `buffer`; a running timer is replaced.
    public func start(_ buffer: AuditVerdictBuffer) {
        // Made inside the lock, so the timer never leaves the slot that owns it.
        timer.withLock { [queue, logger] current in
            current?.cancel()
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now() + Self.interval, repeating: Self.interval)
            source.setEventHandler { Self.report(buffer.drain(), to: logger) }
            source.resume()
            current = source
        }
    }
    
    public func stop() {
        timer.withLock { current in
            current?.cancel()
            current = nil
        }
    }
    
    /// Writes one drain, such as the last one at stop.
    public func report(_ drain: AuditVerdictBuffer.Drain) {
        Self.report(drain, to: logger)
    }
    
    /// Identifiers only; issuer-chosen rule and policy names keep the lines `.private` (ADR 0024 D3).
    private static func report(_ drain: AuditVerdictBuffer.Drain, to logger: Log) {
        for verdict in drain.verdicts {
            logger.info("Audit-only verdict: \(verdict.logDescription)", privacy: .private)
        }
        if drain.dropped > 0 {
            logger.warning("Audit-only verdicts dropped: \(drain.dropped)", privacy: .public)
        }
    }
}
