//
//  DNSPolicyInbox.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import WardAxisPolicy

/// Carries each policy document the host app sends from the XPC listener to the current provider
/// session, one at a time, and returns that call's own outcome (ADR 0033 D6b).
///
/// Trust boundary: TB2. The listener lives as long as the process, while a provider and its session
/// come and go, so the listener holds this inbox and the session registers its handler with it.
/// The inbox decides nothing about the document: it only serializes, bounds and hands it on.
///
/// Serialization: the handler is synchronous, since applying a document is a bounded decode and one
/// small file write, so the inbox runs it under one lock: one call at a time, and each reads the
/// state the call before it left. The order between concurrent calls is unspecified: the lock is
/// not fair, and each XPC connection delivers on its own queue. The revision check in the policy
/// loader decides which document wins, not the arrival order. At most ``maximumPending`` calls are
/// in line, the running one included; the next gets ``DNSPolicyApplyOutcome/busy`` at once, so a
/// flood cannot hold more threads than that. A call returns exactly once, so the XPC reply is sent once.
///
/// A call with no session registered, or that raced a ``clear(_:)``, returns
/// ``DNSPolicyApplyOutcome/notRunning`` and never reaches a handler.
public final class DNSPolicyInbox: Sendable {
    /// The calls that may be in line at once, the running one included. The app sends one at a time.
    public static let maximumPending = 8
    
    /// Identifies one registration, so a session clears only its own entry.
    public struct Registration: Equatable, Sendable {
        fileprivate let id: UInt64
    }
    
    private enum Admission {
        case run(id: UInt64, handler: @Sendable (Data) -> DNSPolicyApplyOutcome)
        case notRunning
        case busy
    }
    
    private struct State {
        var nextID: UInt64 = 0
        var current: (id: UInt64, handler: @Sendable (Data) -> DNSPolicyApplyOutcome)?
        var pending = 0
        var calls = 0
    }
    
    private let state = Mutex(State())
    /// Held while a handler runs. Taken before `state` is ever taken inside it, never the other way round.
    private let serial = Mutex<Void>(())
    
    public init() {}
    
    /// Every call to ``apply(_:)`` since the inbox was made, whatever its outcome: a flood or a
    /// retry loop of the app shows here even when each call is answered busy or not running.
    public var callCount: Int {
        state.withLock { $0.calls }
    }
    
    /// Makes `handler` the target of ``apply(_:)``. It replaces an earlier registration: only one
    /// session runs at a time, and a newer one has taken over from one whose stop is pending.
    public func register(_ handler: @escaping @Sendable (Data) -> DNSPolicyApplyOutcome) -> Registration {
        state.withLock { state in
            state.nextID += 1
            state.current = (state.nextID, handler)
            return Registration(id: state.nextID)
        }
    }
    
    /// Removes the registration only while it is still the current one, so a late stop of an earlier
    /// session cannot unregister the session that replaced it. Returns after a handler that is
    /// running has returned, and no handler of this registration runs after it. Never call it from
    /// inside a handler.
    public func clear(_ registration: Registration) {
        state.withLock { state in
            if state.current?.id == registration.id {
                state.current = nil
            }
        }
        serial.withLock { _ in }
    }
    
    /// Runs the registered handler on `document`, after any call that is running.
    public func apply(_ document: Data) -> DNSPolicyApplyOutcome {
        let admission = state.withLock { state -> Admission in
            state.calls += 1
            guard let current = state.current else { return .notRunning }
            guard state.pending < Self.maximumPending else { return .busy }
            state.pending += 1
            return .run(id: current.id, handler: current.handler)
        }
        switch admission {
        case .notRunning:
            return .notRunning
        case .busy:
            return .busy
        case .run(let id, let handler):
            defer { state.withLock { $0.pending -= 1 } }
            return serial.withLock { _ in
                // A clear while this call waited: the session it was meant for has ended.
                guard state.withLock({ $0.current?.id == id }) else { return .notRunning }
                return handler(document)
            }
        }
    }
}
