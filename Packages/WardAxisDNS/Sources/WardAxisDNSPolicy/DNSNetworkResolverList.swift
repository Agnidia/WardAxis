//
//  DNSNetworkResolverList.swift
//
//  Created on 11.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Synchronization
import WardAxisPolicy

/// A physical network interface of the device, by the name and the type the platform reports.
public struct DNSUnderlyingInterface: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case wifi
        case cellular
        case wired
        case loopback
        /// Every other type. Tunnels, the packet tunnel's own among them, report this one.
        case other
    }
    
    public let name: String
    public let kind: Kind
    
    public init(name: String, kind: Kind) {
        self.name = name
        self.kind = kind
    }
    
    /// The first interface of `available`, which the platform lists in the order it prefers, that
    /// can be a network of its own: not a loopback and not a tunnel. The packet tunnel's own
    /// interface is a tunnel, so it never counts as the network whose resolvers the tunnel asks.
    public static func underlying(in available: [DNSUnderlyingInterface]) -> DNSUnderlyingInterface? {
        available.first { $0.kind != .loopback && $0.kind != .other }
    }
}

/// What the tunnel does with its network resolver list when the network under it is reported.
public enum DNSResolverRetention {
    /// What the list is tied to.
    public enum Binding: Equatable, Sendable {
        /// Read at start, before the tunnel's own settings applied, from a network not yet named.
        case provisional
        /// Read on this interface; `nil` when the device had none.
        case bound(DNSUnderlyingInterface?)
    }
    
    public enum Decision: Equatable, Sendable {
        /// The list belongs to this interface and holds resolvers.
        case keep
        /// The provisional list belongs to the interface the device is on now: tie it to it.
        case adopt
        /// Read the network's resolvers again.
        case reread
        /// There is no network: drop the list.
        case clear
    }
    
    /// A list is never reused on another interface: a resolver address that serves one network can
    /// mean another server, or a hostile one, on the next. A list that is empty is read again, so
    /// a tunnel that started without a network learns its resolvers when one appears.
    public static func decide(binding: Binding, hasResolvers: Bool, current: DNSUnderlyingInterface?) -> Decision {
        guard let current else {
            return binding == .bound(nil) && !hasResolvers ? .keep : .clear
        }
        switch binding {
        case .provisional:
            return hasResolvers ? .adopt : .reread
        case .bound(let held):
            return held == current && hasResolvers ? .keep : .reread
        }
    }
}

/// The upstream resolvers of the network the tunnel runs over, the interface they were read on,
/// and the epoch of the reading (ADR 0040).
///
/// The epoch rises on every change of the list, so an answer cached under one list is never served
/// under another.
public final class DNSNetworkResolverList: Sendable {
    public struct Snapshot: Equatable, Sendable {
        public let endpoints: [DNSResolverEndpoint]
        public let epoch: UInt64
        public let binding: DNSResolverRetention.Binding
    }
    
    private let state = Mutex(Snapshot(endpoints: [], epoch: 0, binding: .provisional))
    
    public init() {}
    
    public var snapshot: Snapshot {
        state.withLock { $0 }
    }
    
    /// The reading of the start: its interface is named by the first report of the network.
    public func start(reading candidates: [DNSNetworkResolverCandidate]) {
        state.withLock { current in
            current = Snapshot(endpoints: DNSNetworkResolvers.select(from: candidates), epoch: current.epoch + 1, binding: .provisional)
        }
    }
    
    public func decide(for current: DNSUnderlyingInterface?) -> DNSResolverRetention.Decision {
        let held = snapshot
        return DNSResolverRetention.decide(binding: held.binding, hasResolvers: !held.endpoints.isEmpty, current: current)
    }
    
    /// Ties the provisional list to `interface`. The list and the epoch stay.
    public func adopt(_ interface: DNSUnderlyingInterface) {
        state.withLock { current in
            current = Snapshot(endpoints: current.endpoints, epoch: current.epoch, binding: .bound(interface))
        }
    }
    
    /// Takes the reading of `interface` as the whole list: nothing is kept from an earlier one, so
    /// a reading that gives nothing usable leaves the list empty.
    public func replace(reading candidates: [DNSNetworkResolverCandidate], on interface: DNSUnderlyingInterface?) {
        state.withLock { current in
            current = Snapshot(endpoints: DNSNetworkResolvers.select(from: candidates), epoch: current.epoch + 1, binding: .bound(interface))
        }
    }
    
    /// Empties the list and ties it to no interface.
    public func clear() {
        replace(reading: [], on: nil)
    }
}

/// Learns the resolvers of the network again when the network under the tunnel changed.
///
/// Why the tunnel's own settings must come off for the reading: once they apply, the system
/// reports the tunnel's DNS server and nothing else, so a reading then cannot find the resolvers
/// of the network. The order is: mark the tunnel as reasserting, apply the settings without the DNS
/// part (the routes stay), read, apply the full settings again, and clear the mark.
///
/// Security trade-off: while the DNS settings are off, the device's lookups go to the network's
/// resolver unfiltered, because nothing sends them into the tunnel. The window is the length of
/// two settings calls and one read. The alternative, keeping the first network's resolvers, sends
/// names to an address that means another server on another network, or to none at all, for the
/// rest of the session. The list is emptied before the window opens, so no query the tunnel
/// answers meanwhile goes to the old network.
///
/// Fail closed: a reading that gives nothing usable leaves the list empty, which answers every
/// query with SERVFAIL until the next network report. Calls must not overlap: the one task that
/// owns the tunnel's network reports makes them one after another.
public struct DNSResolverReassertion: Sendable {
    public enum Outcome: Equatable, Sendable {
        case kept
        case adopted
        case cleared
        /// The network was read again. `usable` is `false` when the list is empty now.
        case reread(usable: Bool)
        /// The settings without DNS were refused: nothing was read and the list is empty.
        case settingsRefused
        /// The full settings were refused after the DNS part had come off. The caller must end the
        /// tunnel, or the device's lookups stay unfiltered.
        case dnsNotRestored
        /// The task was cancelled before the window opened: the tunnel is stopping, and stopping
        /// removes its settings.
        case cancelled
    }
    
    private let list: DNSNetworkResolverList
    private let read: @Sendable () -> [DNSNetworkResolverCandidate]
    private let setReasserting: @Sendable (Bool) -> Void
    private let applySettings: @Sendable (_ includesDNS: Bool) async -> Bool
    
    /// `read` returns the system's resolvers. `applySettings` applies the tunnel's settings, with
    /// or without the DNS part, and returns whether the system took them.
    public init(
        list: DNSNetworkResolverList,
        read: @escaping @Sendable () -> [DNSNetworkResolverCandidate],
        setReasserting: @escaping @Sendable (Bool) -> Void,
        applySettings: @escaping @Sendable (_ includesDNS: Bool) async -> Bool
    ) {
        self.list = list
        self.read = read
        self.setReasserting = setReasserting
        self.applySettings = applySettings
    }
    
    public func handle(_ current: DNSUnderlyingInterface?) async -> Outcome {
        switch list.decide(for: current) {
        case .keep:
            return .kept
        case .adopt:
            if let current {
                list.adopt(current)
            }
            return .adopted
        case .clear:
            list.clear()
            return .cleared
        case .reread:
            return await reread(on: current)
        }
    }
    
    private func reread(on current: DNSUnderlyingInterface?) async -> Outcome {
        guard !Task.isCancelled else { return .cancelled }
        list.clear()
        setReasserting(true)
        guard await applySettings(false) else {
            setReasserting(false)
            return .settingsRefused
        }
        let candidates = read()
        list.replace(reading: candidates, on: current)
        // Restored even when cancelled: a tunnel that is stopping has its settings removed by the
        // system, but one that is not must never be left with the DNS part off.
        let restored = await applySettings(true)
        setReasserting(false)
        guard restored else { return .dnsNotRestored }
        return .reread(usable: !list.snapshot.endpoints.isEmpty)
    }
}
