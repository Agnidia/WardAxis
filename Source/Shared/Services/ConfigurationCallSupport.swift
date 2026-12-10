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

/// Tells a change the app caused from one made elsewhere. The configuration notifications carry no
/// sender, and the app's own load and save post them too. A read per notification would cause the
/// next one, so a notification during an own call, or within ``quietPeriod`` after it, is dropped.
/// A change in that window is picked up at the next notification; every own write reads back.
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

@MainActor
extension OwnChangeWindow {
    /// The notifications named `name` that `center` posts, less the ones `shouldDeliver` drops. The
    /// stream ends when `shouldDeliver` returns `nil`, which an owner that has gone away returns,
    /// and its observer ends when the consumer stops listening. A change that arrives while the
    /// consumer is still busy with the last one is merged into it: the consumer reads the whole state.
    static func changes(
        named name: Notification.Name,
        center: NotificationCenter = .default,
        shouldDeliver: @escaping @MainActor () -> Bool?
    ) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { @MainActor in
                for await _ in center.notifications(named: name) {
                    guard let deliver = shouldDeliver() else { break }
                    if deliver {
                        continuation.yield()
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// The name System Settings shows for one of the app's Network Extension configurations, read from
/// the app's own Info.plist and cut to ``maxLength`` so a long localized name cannot overflow it.
enum ConfigurationDisplayName {
    static let maxLength = 64
    
    static func resolve(in bundle: Bundle) -> String? {
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
        return name.map { String($0.prefix(maxLength)) }
    }
}
