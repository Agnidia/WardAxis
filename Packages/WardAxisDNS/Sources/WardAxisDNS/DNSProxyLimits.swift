//
//  DNSProxyLimits.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// The bounds the DNS proxy enforces on what any local process can ask of it (TB10).
///
/// Every bound is a fixed number: a cap, not a setting. A message or a flow over a cap is
/// dropped or closed and counted, never queued.
public enum DNSProxyLimits {
    /// Flows open at once, across all processes.
    public static let maximumConcurrentFlows = 512
    /// UDP datagrams one flow has in flight, and TCP queries one flow has unanswered.
    public static let maximumInFlightPerFlow = 32
    /// Exchanges in flight across all flows. One process cannot starve the others by
    /// opening many flows that each stay under the per-flow cap.
    public static let maximumInFlightTotal = 1024
    /// The longest query the proxy forwards. A real query is a few hundred bytes; the
    /// wire format would allow 65,535.
    public static let maximumQueryLength = 4096
    /// The only port the proxy accepts queries for from an app. A DNS proxy that takes any
    /// port is a relay for arbitrary datagrams. A resolver that the policy names may use another
    /// port: that address comes from the validated policy, never from the app.
    public static let resolverPort: UInt16 = 53
    /// Time from a query to its answer. Fixed: the provider has no retry and no failover.
    public static let exchangeTimeout: Duration = .seconds(5)
    /// A flow with no complete message and nothing in flight is closed after this time.
    /// One limit for UDP and TCP.
    public static let idleTimeout: Duration = .seconds(30)
    /// How often a flow checks for ``idleTimeout`` and its exchange deadlines. A flow closes at
    /// most this much after a limit passes.
    public static let idleCheckInterval: Duration = .seconds(1)
    /// Answers that fail the exchange check, per UDP exchange or TCP flow, before it is abandoned.
    public static let maximumRejectedResponses = 8
    /// CNAME records in one answer that policy decides. More is refused: a real chain is a
    /// handful, and a longer one only spends decisions.
    public static let maximumAliases = 16
    /// The longest an answer is kept or advertised, in seconds, whatever its TTL says. A
    /// resolver chooses the TTLs, so the cap keeps one answer from outliving a policy change
    /// or a renumbering by more than an hour. Applied to forwarded and cached answers alike.
    static let maximumTTL: UInt32 = 3600
}
