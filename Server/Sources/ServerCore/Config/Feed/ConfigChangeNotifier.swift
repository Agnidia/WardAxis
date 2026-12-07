//
//  ConfigChangeNotifier.swift
//
//  Created on 12.10.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// Wakes the relay when the configuration may have changed.
///
/// A wake-up carries no data: the relay reads the store, the source of truth. A lost or
/// coalesced wake-up costs latency, never a change. Implementations also wake once after
/// every reconnect, since changes can commit while they are not listening.
package protocol ConfigChangeNotifier: Sendable {
    /// A stream of wake-ups that stops its producer when the consumer stops iterating.
    func wakeUps() -> AsyncStream<Void>
}
