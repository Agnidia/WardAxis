//
//  PolicyFlow+Fixture.swift
//
//  Created on 03.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import WardAxisCore
import WardAxisPolicy

public extension PolicyFlow {
    /// A flow that reports each given field and leaves each omitted one `.unknown`,
    /// as a provider that did not observe it would. A host or address that does not
    /// normalize is reported as known but absent, so tests also reach that path.
    static func fixture(
        host: String? = nil,
        address: String? = nil,
        transport: TransportProtocol? = nil,
        port: UInt16? = nil
    ) -> PolicyFlow {
        PolicyFlow(
            host: host.map { .known(FlowHost(normalizing: $0)) } ?? .unknown,
            address: address.map { .known(FlowAddress(reported: $0)) } ?? .unknown,
            transport: transport.map { .known($0) } ?? .unknown,
            port: port.map { .known(FlowPort($0)) } ?? .unknown
        )
    }
}

public extension PolicySnapshotStore {
    /// A store with `policy` already published; throws if validation refuses it.
    static func published(
        _ policy: SecurityPolicy,
        onAuditOnly: (@Sendable (PolicyVerdict) -> Void)? = nil
    ) throws -> PolicySnapshotStore {
        let store = PolicySnapshotStore(onAuditOnly: onAuditOnly)
        try store.publish(policy)
        return store
    }
}
