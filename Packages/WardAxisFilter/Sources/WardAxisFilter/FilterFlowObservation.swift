//
//  FilterFlowObservation.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
import WardAxisPolicy

/// What a content filter provider read from one new flow, before any policy meaning.
///
/// Trust boundary: TB10. Every value comes from the system's view of a socket that
/// another process opened, so each field is classified by the ADR 0017 D3 and
/// ADR 0018 D3 rules in ``policyFlow(application:)``, and anything unclassifiable is `unknown`.
public struct FilterFlowObservation: Sendable, Hashable {
    /// The remote endpoint of the socket.
    public enum RemoteEndpoint: Sendable, Hashable {
        /// An IP endpoint: address bytes in network byte order, as in `in_addr` and `in6_addr`.
        case address(bytes: [UInt8], port: UInt16)
        /// A name endpoint: the text the process connected by, which may be an IP literal.
        case host(String, port: UInt16)
    }
    
    /// Who opened the flow, as the system reports it.
    public enum Direction: Sendable, Hashable {
        /// The Mac connects out; the port that names the service is the remote one.
        case outbound
        /// A peer connects in; the port that names the service is the local one.
        case inbound
    }
    
    /// `false` for a flow that is not a socket flow; every field is then `unknown`.
    public let isSocketFlow: Bool
    /// The name the process resolved, when the system knows one.
    public let remoteHostname: String?
    /// `nil` when the system has no remote endpoint for the flow yet.
    public let remoteEndpoint: RemoteEndpoint?
    /// `nil` when not reported; the port is then `unknown`.
    public let direction: Direction?
    /// The local port of the socket; `nil` when the system has no local endpoint.
    public let localPort: UInt16?
    /// The IP protocol number of the socket, such as `IPPROTO_TCP`; `nil` when not reported.
    public let socketProtocol: Int32?
    /// The audit token of the process that owns the socket; `nil` when not reported.
    public let auditToken: Data?
    
    /// Every argument is the system's report, unvalidated; ``policyFlow(application:)``
    /// classifies each one.
    public init(
        direction: Direction?,
        remoteHostname: String?,
        remoteEndpoint: RemoteEndpoint?,
        localPort: UInt16?,
        socketProtocol: Int32?,
        auditToken: Data?
    ) {
        isSocketFlow = true
        self.direction = direction
        self.remoteHostname = remoteHostname
        self.remoteEndpoint = remoteEndpoint
        self.localPort = localPort
        self.socketProtocol = socketProtocol
        self.auditToken = auditToken
    }
    
    private init() {
        isSocketFlow = false
        direction = nil
        remoteHostname = nil
        remoteEndpoint = nil
        localPort = nil
        socketProtocol = nil
        auditToken = nil
    }
    
    /// A flow the provider cannot read: every field is `unknown`, so a deny rule
    /// applies and an allow rule never does.
    public static let unreadable = FilterFlowObservation()
    
    /// The flow as the policy sees it. `application` comes from the audit token
    /// (``AuditTokenIdentityResolver``), as the provider resolves it.
    public func policyFlow(application: FlowApplication) -> PolicyFlow {
        guard isSocketFlow else {
            return PolicyFlow()
        }
        let transport = transport
        return PolicyFlow(
            application: application,
            host: host,
            address: address,
            transport: transport,
            port: port(transport: transport)
        )
    }
    
    // MARK: - Private
    
    /// The name source: the resolved name first, then a name endpoint. With none,
    /// the flow has no name (ADR 0017 D3), and host rules give `noMatch`.
    private var nameText: String? {
        if let remoteHostname {
            return remoteHostname
        }
        if case .host(let text, _) = remoteEndpoint {
            return text
        }
        return nil
    }
    
    private var host: Observed<FlowHost?> {
        nameText.map(FlowHost.observed(reportedName:)) ?? .known(nil)
    }
    
    /// Socket bytes win, then an IP literal from the endpoint or the name. A name
    /// alone gives `unknown`, not "no address": the filter decides once, before the name
    /// may resolve into a denied network, so a network deny must still apply (ADR 0027 D3).
    private var address: Observed<FlowAddress?> {
        if case .address(let bytes, _) = remoteEndpoint {
            return FlowAddress(bytes: bytes).map { .known($0) } ?? .unknown
        }
        var candidates: [String] = []
        if case .host(let text, _) = remoteEndpoint {
            candidates.append(text)
        }
        if let remoteHostname {
            candidates.append(remoteHostname)
        }
        for text in candidates where FlowHost.observed(reportedName: text) == .known(nil) {
            // The host side accepts one trailing dot on a literal; the address parser does not.
            return FlowAddress.observed(reported: text.hasSuffix(".") ? String(text.dropLast()) : text)
        }
        return .unknown
    }
    
    /// Only protocols known to carry no ports are `.known(nil)`. Any other value,
    /// `0` included, is `unknown`, so it never escapes a transport or port deny.
    private var transport: Observed<TransportProtocol?> {
        guard let socketProtocol else {
            return .unknown
        }
        // Glibc declares the IPPROTO constants as Int, Darwin as Int32.
        return switch Int(socketProtocol) {
        case Int(IPPROTO_TCP): .known(.tcp)
        case Int(IPPROTO_UDP): .known(.udp)
        case Int(IPPROTO_ICMP), Int(IPPROTO_ICMPV6): .known(nil)
        default: .unknown
        }
    }
    
    /// A transport with no ports, such as ICMP, has no port (ADR 0020). Otherwise the
    /// port is the service port: the remote one going out, the local one coming in, so
    /// a port rule names the same service in both directions (ADR 0027 D3).
    private func port(transport: Observed<TransportProtocol?>) -> Observed<FlowPort?> {
        if case .known(nil) = transport {
            return .known(nil)
        }
        switch direction {
        case .outbound:
            switch remoteEndpoint {
            case .address(_, let port), .host(_, let port):
                return .known(FlowPort(port))
            case nil:
                return .unknown
            }
        case .inbound:
            return localPort.map { .known(FlowPort($0)) } ?? .unknown
        case nil:
            return .unknown
        }
    }
}
