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
    ///
    /// A write the app made through `writer` is delivered even inside the quiet window: the caller
    /// that wrote reads its own result back, but another screen on the same service would not
    /// learn of it, as when Withdraw Consent in Settings removes the configuration an open tab
    /// shows. The read that follows is an own call, so it causes no further delivery. The observers
    /// register on their own task, so a write in the moment after this returns may go unseen; the
    /// next system notification covers it.
    static func changes(
        named name: Notification.Name,
        center: NotificationCenter = .default,
        writesBy writer: AnyObject? = nil,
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
            // Matched by identity rather than registered as the object, so the stream holds no
            // reference that keeps the writer alive and the `nil` end above stays reachable.
            let writes = writer.map { writer in
                let writerID = ObjectIdentifier(writer)
                return Task { @MainActor in
                    for await note in center.notifications(named: appWrite) {
                        if let sender = note.object as AnyObject?, ObjectIdentifier(sender) == writerID {
                            continuation.yield()
                        }
                    }
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                writes?.cancel()
            }
        }
    }
    
    /// Posted with the writing service as its object after each successful save or removal.
    static let appWrite = Notification.Name("com.agnidia.wardaxis.configuration.appWrite")
    
    static func announceWrite(by writer: AnyObject, center: NotificationCenter = .default) {
        center.post(name: appWrite, object: writer)
    }
}

/// Who owns a configuration read from the system. Fails closed: a configuration is the app's own
/// only when its provider is exactly the validated provider ID, and an empty identifier is no
/// configuration, as the system hands out an empty one when nothing is saved.
enum ConfigurationOwnership: Equatable, Sendable {
    case none
    case own
    case foreign
    
    init(provider: String?, ownProviderIdentifier: String) {
        guard let provider, !provider.isEmpty else {
            self = .none
            return
        }
        self = provider == ownProviderIdentifier ? .own : .foreign
    }
}

/// How the app delivers a policy document to a running provider that has not taken it yet.
enum PolicyDeliveryLimits {
    /// The waits between the sends of one delivery, so one more send follows each: six in all, over
    /// about 30 s. The provider may still be starting when the first send arrives. Each service
    /// decides which outcomes earn another send.
    static let retrySchedule: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)]
}

/// How long a tab reads a transient system status again before it shows the status it has. A
/// status change can come late or never, so the wait is bounded.
enum ConfigurationStatusSettle {
    /// How many times the status is read again while it is still transient.
    static let attempts = 5
    /// The wait before each read.
    static let interval: Duration = .seconds(1)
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
