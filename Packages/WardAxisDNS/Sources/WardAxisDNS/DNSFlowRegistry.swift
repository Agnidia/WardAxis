//
//  DNSFlowRegistry.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Synchronization

/// The flows in flight, bounded; the provider cancels them all on stop.
///
/// A flow is a task. Cancelling it is how a flow learns to close, so the registry needs
/// no type from NetworkExtension.
public final class DNSFlowRegistry: Sendable {
    private struct State {
        var isOpen = false
        var nextID: UInt64 = 0
        var tasks: [UInt64: Task<Void, Never>] = [:]
    }
    
    private let state = Mutex(State())
    private let limit: Int
    
    public init(limit: Int = DNSProxyLimits.maximumConcurrentFlows) {
        self.limit = limit
    }
    
    public var count: Int {
        state.withLock { $0.tasks.count }
    }
    
    public func open() {
        state.withLock { $0.isOpen = true }
    }
    
    /// Starts `run`, or returns `false` when the registry is closed or the cap is reached.
    /// `run` is not started then.
    public func admit(_ run: @escaping @Sendable () async -> Void) -> Bool {
        state.withLock { state in
            guard state.isOpen, state.tasks.count < limit else { return false }
            let id = state.nextID
            state.nextID &+= 1
            // The task cannot finish before this lock is released: `finish` takes the same lock.
            state.tasks[id] = Task { [self] in
                await run()
                finish(id)
            }
            return true
        }
    }
    
    /// Refuses new flows and cancels every running one.
    public func closeAll() {
        let tasks = state.withLock { state in
            state.isOpen = false
            defer { state.tasks = [:] }
            return Array(state.tasks.values)
        }
        tasks.forEach { $0.cancel() }
    }
    
    private func finish(_ id: UInt64) {
        state.withLock { _ = $0.tasks.removeValue(forKey: id) }
    }
}
