//
//  ConfigurationCallSupport.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// Runs a service's calls one at a time, in the order they arrive.
///
/// Every call works on one shared `NE*Manager`, and a call yields at each await. A load
/// that completes during another call's save would overwrite the manager's fields with the old
/// configuration, and that call would then report or save it. On the main actor, so no lock.
@MainActor
final class SerialCalls {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    
    /// Returns when no other call runs. Every `enter()` must be followed by one `leave()`.
    func enter() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }
    
    /// Hands the turn to the next waiting call, so no new call can overtake it.
    func leave() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}

/// Tells a change notification the app caused from one made elsewhere.
///
/// `NEFilterConfigurationDidChange` and `NEDNSProxyConfigurationDidChange` carry no sender, and the app's own load and
/// save post it too. A read on every notification would then cause the next one, and
/// the tab would read the preferences without end. A notification that arrives while
/// an own call runs, or within ``quietPeriod`` after it, is dropped. A change made
/// elsewhere in that window is missed only until the next notification; every own
/// write already reads the configuration back.
struct OwnChangeWindow {
    static let quietPeriod: Duration = .seconds(1)
    
    private var running = 0
    private var quietUntil: ContinuousClock.Instant?
    
    mutating func begin() {
        running += 1
    }
    
    mutating func end(at now: ContinuousClock.Instant) {
        running = max(0, running - 1)
        quietUntil = now + Self.quietPeriod
    }
    
    func shouldDeliver(at now: ContinuousClock.Instant) -> Bool {
        guard running == 0 else { return false }
        guard let quietUntil else { return true }
        return now >= quietUntil
    }
}
