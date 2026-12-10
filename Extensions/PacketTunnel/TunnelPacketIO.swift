//
//  TunnelPacketIO.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import NetworkExtension
import WardAxisDNS

/// The tunnel's packet flow, as the one object that touches it.
///
/// `@unchecked Sendable`: `NEPacketTunnelFlow` is not annotated, so every write goes through one
/// serial queue, and reading is one callback chain that never overlaps itself: the next read is
/// requested only from the completion of the previous one.
final class TunnelPacketIO: @unchecked Sendable {
    private let flow: NEPacketTunnelFlow
    private let writes = DispatchQueue(label: "wardaxis.tunnel.write", qos: .userInitiated)
    
    init(flow: NEPacketTunnelFlow) {
        self.flow = flow
    }
    
    /// Delivers each batch of packets to `handler` until it returns `false`. The read pending at
    /// that moment ends when the system closes the flow.
    func startReading(_ handler: @escaping @Sendable ([Data]) -> Bool) {
        flow.readPackets { [self] packets, _ in
            if handler(packets) {
                startReading(handler)
            }
        }
    }
    
    func write(_ packet: [UInt8], family: DNSTunnelIPFamily) {
        let protocolNumber = NSNumber(value: family == .ipv4 ? AF_INET : AF_INET6)
        writes.async { [self] in
            flow.writePackets([Data(packet)], withProtocols: [protocolNumber])
        }
    }
}
