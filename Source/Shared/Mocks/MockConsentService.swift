//
//  MockConsentService.swift
//
//  Created on 16.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Foundation
import Synchronization

/// Keeps consent in memory and records each change in order.
final class MockConsentService: ConsentServiceProtocol, Sendable {
    enum Event: Equatable, Sendable {
        case grant(ConsentComponent)
        case withdraw(ConsentComponent)
    }
    
    private struct State {
        var granted: Set<ConsentComponent>
        var events: [Event] = []
        var error: ConsentError?
        var subscribers: [UUID: AsyncStream<Void>.Continuation] = [:]
    }
    
    private let state: Mutex<State>
    
    init(granted: Set<ConsentComponent> = [], error: ConsentError? = nil) {
        state = Mutex(State(granted: granted, error: error))
    }
    
    var events: [Event] {
        state.withLock { $0.events }
    }
    
    var current: Set<ConsentComponent> {
        state.withLock { $0.granted }
    }
    
    /// The number of ``changes()`` streams still open; a test waits for it before it changes consent.
    var subscriberCount: Int {
        state.withLock { $0.subscribers.count }
    }
    
    /// Thrown by the next ``grant(_:)`` and ``withdraw(_:)`` calls instead of acting.
    var error: ConsentError? {
        get { state.withLock { $0.error } }
        set { state.withLock { $0.error = newValue } }
    }
    
    func hasConsent(for component: ConsentComponent) async -> Bool {
        state.withLock { $0.granted.contains(component) }
    }
    
    func granted() async -> Set<ConsentComponent> {
        state.withLock { $0.granted }
    }
    
    func grant(_ component: ConsentComponent) async throws(ConsentError) {
        let result: ConsentError? = state.withLock {
            $0.events.append(.grant(component))
            if let error = $0.error {
                return error
            }
            $0.granted.insert(component)
            return nil
        }
        if let result {
            throw result
        }
        publishChange()
    }
    
    func withdraw(_ component: ConsentComponent) async throws(ConsentError) {
        let result: ConsentError? = state.withLock {
            $0.events.append(.withdraw(component))
            if let error = $0.error {
                return error
            }
            $0.granted.remove(component)
            return nil
        }
        if let result {
            throw result
        }
        publishChange()
    }
    
    func changes() async -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        state.withLock { $0.subscribers[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { $0.subscribers[id] = nil }
        }
        return stream
    }
    
    private func publishChange() {
        state.withLock { $0.subscribers.values.forEach { $0.yield() } }
    }
}
#endif
