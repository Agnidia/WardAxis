//
//  DNSReloadScheduleTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
@testable import WardAxisDNSPolicy

/// The proxy denies every query while it cannot read its policy, and it posts a change
/// notification itself when it reads: both must stay bounded.
@Suite("DNS reload schedule")
struct DNSReloadScheduleTests {
    // MARK: - Backoff
    
    @Test
    func `The delay doubles from one second and stops at thirty`() {
        var backoff = DNSReloadBackoff()
        
        let delays = (0..<9).map { _ in backoff.nextDelay() }
        
        #expect(delays == [1, 2, 4, 8, 16, 30, 30, 30, 30].map { Duration.seconds($0) })
    }
    
    @Test
    func `A read that worked starts the schedule again`() {
        var backoff = DNSReloadBackoff()
        for _ in 0..<7 {
            _ = backoff.nextDelay()
        }
        
        backoff.reset()
        
        #expect(backoff.nextDelay() == .seconds(1))
        #expect(backoff.nextDelay() == .seconds(2))
    }
    
    @Test
    func `A long outage never grows the delay past the cap`() {
        var backoff = DNSReloadBackoff()
        
        for _ in 0..<10_000 {
            #expect(backoff.nextDelay() <= DNSReloadBackoff.maximum)
        }
    }
    
    // MARK: - Own read window
    
    private let start = ContinuousClock.now
    
    @Test
    func `A notification with no own read in sight is delivered`() {
        #expect(DNSOwnReadWindow().shouldDeliver(at: start))
    }
    
    @Test
    func `A notification during an own read is not delivered`() {
        var window = DNSOwnReadWindow()
        
        window.begin()
        
        #expect(!window.shouldDeliver(at: start))
        #expect(!window.shouldDeliver(at: start + .seconds(60)))
    }
    
    @Test
    func `A notification inside the quiet period after an own read is not delivered, and one after it is`() {
        var window = DNSOwnReadWindow()
        window.begin()
        window.end(at: start)
        
        #expect(!window.shouldDeliver(at: start))
        #expect(!window.shouldDeliver(at: start + DNSOwnReadWindow.quietPeriod - .milliseconds(1)))
        #expect(window.shouldDeliver(at: start + DNSOwnReadWindow.quietPeriod))
    }
    
    @Test
    func `Overlapping reads keep the window shut until the last one ends`() {
        var window = DNSOwnReadWindow()
        window.begin()
        window.begin()
        window.end(at: start)
        
        #expect(!window.shouldDeliver(at: start + .seconds(30)))
        
        window.end(at: start + .seconds(31))
        
        #expect(!window.shouldDeliver(at: start + .seconds(31)))
        #expect(window.shouldDeliver(at: start + .seconds(31) + DNSOwnReadWindow.quietPeriod))
    }
    
    @Test
    func `An end without a begin cannot open the window early or leave it shut`() {
        var window = DNSOwnReadWindow()
        
        window.end(at: start)
        window.begin()
        
        #expect(!window.shouldDeliver(at: start + .seconds(5)))
        window.end(at: start + .seconds(5))
        #expect(window.shouldDeliver(at: start + .seconds(5) + DNSOwnReadWindow.quietPeriod))
    }
}
