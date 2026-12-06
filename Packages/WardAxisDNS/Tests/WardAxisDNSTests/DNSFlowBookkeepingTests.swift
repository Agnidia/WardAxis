//
//  DNSFlowBookkeepingTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Synchronization
import Testing
@testable import WardAxisDNS

/// Lets a test hold a flow task open until it says so.
private final class Gate: Sendable {
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation
    
    init() {
        (stream, continuation) = AsyncStream.makeStream(of: Void.self)
    }
    
    func wait() async {
        for await _ in stream {
            return
        }
    }
    
    func open() {
        continuation.yield()
        continuation.finish()
    }
}

/// TB10: the provider bounds every resource a local process can make it hold.
@Suite("DNS flow registry")
struct DNSFlowRegistryTests {
    @Test
    func `A closed registry refuses a flow`() {
        let registry = DNSFlowRegistry(limit: 2)
        
        #expect(!registry.admit {})
    }
    
    @Test
    func `The flow cap refuses the flow over it and a finished flow frees its slot`() async {
        let registry = DNSFlowRegistry(limit: 2)
        registry.open()
        let gate = Gate()
        
        #expect(registry.admit { await gate.wait() })
        #expect(registry.admit { await gate.wait() })
        #expect(!registry.admit { await gate.wait() })
        #expect(registry.count == 2)
        
        gate.open()
        while registry.count > 0 {
            await Task.yield()
        }
        #expect(registry.admit {})
    }
    
    @Test
    func `A refused flow is never started`() async {
        let registry = DNSFlowRegistry(limit: 1)
        let started = Mutex(false)
        
        #expect(!registry.admit { started.withLock { $0 = true } })
        try? await Task.sleep(for: .milliseconds(20))
        
        #expect(!started.withLock { $0 })
    }
    
    @Test
    func `closeAll cancels the running flows and refuses every flow after it`() async {
        let registry = DNSFlowRegistry(limit: 4)
        registry.open()
        let cancelled = Mutex(0)
        for _ in 0..<3 {
            #expect(registry.admit {
                // Sleeps until cancelled.
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled {
                    cancelled.withLock { $0 += 1 }
                }
            })
        }
        
        registry.closeAll()
        while cancelled.withLock({ $0 }) < 3 {
            await Task.yield()
        }
        
        #expect(registry.count == 0)
        #expect(!registry.admit {})
    }
    
    @Test
    func `closeAll twice is harmless and open admits again`() {
        let registry = DNSFlowRegistry(limit: 1)
        registry.open()
        registry.closeAll()
        registry.closeAll()
        #expect(!registry.admit {})
        
        registry.open()
        #expect(registry.admit {})
    }
}

@Suite("DNS flow tracker")
struct DNSFlowTrackerTests {
    private let start = ContinuousClock.now
    
    @Test
    func `close returns the registered resources once`() throws {
        let tracker = DNSFlowTracker<Int>(slotLimit: 4, now: start)
        _ = tracker.register(1)
        _ = tracker.register(2)
        
        let first = try #require(tracker.close())
        #expect(first.sorted() == [1, 2])
        #expect(tracker.close() == nil)
        #expect(tracker.isClosed)
    }
    
    @Test
    func `A resource registered after close is refused`() {
        let tracker = DNSFlowTracker<Int>(slotLimit: 4, now: start)
        _ = tracker.close()
        
        #expect(tracker.register(1) == nil)
        #expect(!tracker.reserveSlot())
    }
    
    @Test
    func `An unregistered resource is not returned by close`() throws {
        let tracker = DNSFlowTracker<Int>(slotLimit: 4, now: start)
        let token = try #require(tracker.register(1))
        _ = tracker.register(2)
        tracker.unregister(token)
        
        #expect(tracker.close() == [2])
    }
    
    @Test
    func `The per-flow cap refuses the exchange over it and a release frees a slot`() {
        let tracker = DNSFlowTracker<Int>(slotLimit: 2, now: start)
        
        #expect(tracker.reserveSlot())
        #expect(tracker.reserveSlot())
        #expect(!tracker.reserveSlot())
        #expect(!tracker.isClosed)
        
        tracker.releaseSlot()
        #expect(tracker.reserveSlot())
    }
    
    @Test
    func `A double release does not grant slots over the cap`() {
        let tracker = DNSFlowTracker<Int>(slotLimit: 1, now: start)
        #expect(tracker.reserveSlot())
        tracker.releaseSlot()
        tracker.releaseSlot()
        
        #expect(tracker.reserveSlot())
        #expect(!tracker.reserveSlot())
    }
    
    @Test
    func `A flow is idle after 30 seconds with nothing in flight`() {
        let tracker = DNSFlowTracker<Int>(now: start)
        
        #expect(!tracker.isIdle(now: start + .seconds(29)))
        #expect(tracker.isIdle(now: start + .seconds(30)))
    }
    
    @Test
    func `A flow with an exchange in flight is never idle`() {
        let tracker = DNSFlowTracker<Int>(now: start)
        #expect(tracker.reserveSlot())
        
        #expect(!tracker.isIdle(now: start + .seconds(3600)))
        
        tracker.releaseSlot()
        #expect(tracker.isIdle(now: start + .seconds(3600)))
    }
    
    @Test
    func `Activity restarts the idle clock`() {
        let tracker = DNSFlowTracker<Int>(now: start)
        tracker.noteActivity(now: start + .seconds(20))
        
        #expect(!tracker.isIdle(now: start + .seconds(40)))
        #expect(tracker.isIdle(now: start + .seconds(50)))
    }
}

@Suite("DNS exchange budget")
struct DNSExchangeBudgetTests {
    @Test
    func `The default budget is 1,024 exchanges`() {
        let budget = DNSExchangeBudget()
        var granted = 0
        while budget.reserve() {
            granted += 1
        }
        
        #expect(granted == 1024)
        #expect(budget.inUse == 1024)
    }
    
    @Test
    func `The budget refuses the exchange over it and a release frees one`() {
        let budget = DNSExchangeBudget(limit: 2)
        
        #expect(budget.reserve())
        #expect(budget.reserve())
        #expect(!budget.reserve())
        
        budget.release()
        #expect(budget.reserve())
    }
    
    @Test
    func `A release can not take the count below zero`() {
        let budget = DNSExchangeBudget(limit: 1)
        budget.release(5)
        
        #expect(budget.inUse == 0)
        #expect(budget.reserve())
        #expect(!budget.reserve())
    }
    
    @Test
    func `Many flows share one budget`() async {
        let budget = DNSExchangeBudget(limit: 100)
        let granted = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<10 {
                group.addTask { (0..<50).filter { _ in budget.reserve() }.count }
            }
            return await group.reduce(0, +)
        }
        
        #expect(granted == 100)
    }
}
