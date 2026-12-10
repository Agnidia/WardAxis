//
//  DNSResolverReassertionTests.swift
//
//  Created on 11.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Synchronization
import Testing
import WardAxisPolicy
@testable import WardAxisDNS
@testable import WardAxisDNSPolicy

private let wifi = DNSUnderlyingInterface(name: "en0", kind: .wifi)
private let cellular = DNSUnderlyingInterface(name: "pdp_ip0", kind: .cellular)
private let wifi2 = DNSUnderlyingInterface(name: "en1", kind: .wifi)
private let tunnel = DNSUnderlyingInterface(name: "utun4", kind: .other)
private let loopback = DNSUnderlyingInterface(name: "lo0", kind: .loopback)

private func candidate(_ address: [UInt8]) -> DNSNetworkResolverCandidate {
    DNSNetworkResolverCandidate(address: address, port: 53)
}

private func endpoint(_ address: String) -> DNSResolverEndpoint {
    DNSResolverEndpoint(address: address, port: 53)
}

private let lan = candidate([192, 168, 1, 1])
private let carrier = candidate([10, 64, 0, 1])

@Suite("DNS underlying interface")
struct DNSUnderlyingInterfaceTests {
    @Test
    func `The first interface that is neither a tunnel nor a loopback is the network`() {
        #expect(DNSUnderlyingInterface.underlying(in: [tunnel, loopback, cellular, wifi]) == cellular)
    }
    
    @Test
    func `The platform's order of preference decides between two networks`() {
        #expect(DNSUnderlyingInterface.underlying(in: [wifi, cellular]) == wifi)
        #expect(DNSUnderlyingInterface.underlying(in: [cellular, wifi]) == cellular)
    }
    
    @Test
    func `The packet tunnel's own interface is never the network`() {
        #expect(DNSUnderlyingInterface.underlying(in: [tunnel]) == nil)
        #expect(DNSUnderlyingInterface.underlying(in: [tunnel, DNSUnderlyingInterface(name: "en0", kind: .wired)])?.name == "en0")
    }
    
    @Test
    func `No interface and only loopback give no network`() {
        #expect(DNSUnderlyingInterface.underlying(in: []) == nil)
        #expect(DNSUnderlyingInterface.underlying(in: [loopback]) == nil)
    }
    
    @Test
    func `Name and type both identify an interface`() {
        #expect(wifi != wifi2)
        #expect(wifi != DNSUnderlyingInterface(name: "en0", kind: .wired))
        #expect(wifi == DNSUnderlyingInterface(name: "en0", kind: .wifi))
    }
}

@Suite("DNS resolver retention")
struct DNSResolverRetentionTests {
    @Test
    func `A list that holds resolvers on its own interface is kept`() {
        #expect(DNSResolverRetention.decide(binding: .bound(wifi), hasResolvers: true, current: wifi) == .keep)
    }
    
    @Test
    func `A list is never reused on another interface`() {
        #expect(DNSResolverRetention.decide(binding: .bound(wifi), hasResolvers: true, current: cellular) == .reread)
        #expect(DNSResolverRetention.decide(binding: .bound(wifi), hasResolvers: true, current: wifi2) == .reread)
        #expect(DNSResolverRetention.decide(binding: .bound(wifi), hasResolvers: true, current: DNSUnderlyingInterface(name: "en0", kind: .wired)) == .reread)
    }
    
    @Test
    func `An empty list is read again, also on the same interface`() {
        #expect(DNSResolverRetention.decide(binding: .bound(wifi), hasResolvers: false, current: wifi) == .reread)
    }
    
    @Test
    func `A list read with no network is read again when a network appears`() {
        #expect(DNSResolverRetention.decide(binding: .bound(nil), hasResolvers: false, current: wifi) == .reread)
        #expect(DNSResolverRetention.decide(binding: .provisional, hasResolvers: false, current: wifi) == .reread)
    }
    
    @Test
    func `The list of the start is tied to the first network reported, without another reading`() {
        #expect(DNSResolverRetention.decide(binding: .provisional, hasResolvers: true, current: wifi) == .adopt)
    }
    
    @Test
    func `No network drops a list and keeps an empty one`() {
        #expect(DNSResolverRetention.decide(binding: .bound(wifi), hasResolvers: true, current: nil) == .clear)
        #expect(DNSResolverRetention.decide(binding: .provisional, hasResolvers: true, current: nil) == .clear)
        #expect(DNSResolverRetention.decide(binding: .provisional, hasResolvers: false, current: nil) == .clear)
        #expect(DNSResolverRetention.decide(binding: .bound(nil), hasResolvers: false, current: nil) == .keep)
    }
}

@Suite("DNS network resolver list")
struct DNSNetworkResolverListTests {
    @Test
    func `A new list is provisional and empty`() {
        let list = DNSNetworkResolverList()
        
        #expect(list.snapshot.endpoints.isEmpty)
        #expect(list.snapshot.binding == .provisional)
    }
    
    @Test
    func `The reading of the start keeps only usable addresses and stays provisional`() {
        let list = DNSNetworkResolverList()
        
        list.start(reading: [candidate([127, 0, 0, 1]), lan])
        
        #expect(list.snapshot.endpoints == [endpoint("192.168.1.1")])
        #expect(list.snapshot.binding == .provisional)
    }
    
    @Test
    func `Adopting ties the list to the interface and changes neither list nor epoch`() {
        let list = DNSNetworkResolverList()
        list.start(reading: [lan])
        let before = list.snapshot
        
        list.adopt(wifi)
        
        #expect(list.snapshot.endpoints == before.endpoints)
        #expect(list.snapshot.epoch == before.epoch)
        #expect(list.snapshot.binding == .bound(wifi))
    }
    
    @Test
    func `A replacement keeps nothing of the earlier list and raises the epoch`() {
        let list = DNSNetworkResolverList()
        list.start(reading: [lan])
        list.adopt(wifi)
        let epoch = list.snapshot.epoch
        
        list.replace(reading: [carrier], on: cellular)
        
        #expect(list.snapshot.endpoints == [endpoint("10.64.0.1")])
        #expect(list.snapshot.epoch > epoch)
        #expect(list.snapshot.binding == .bound(cellular))
    }
    
    @Test
    func `A reading that gives nothing usable leaves the list empty, never the earlier one`() {
        let list = DNSNetworkResolverList()
        list.start(reading: [lan])
        list.adopt(wifi)
        
        list.replace(reading: [candidate([127, 0, 0, 1]), candidate(DNSTunnelAddresses.standard.ipv4Server)], on: cellular)
        
        #expect(list.snapshot.endpoints.isEmpty)
    }
    
    @Test
    func `Clearing empties the list, ties it to no interface and raises the epoch`() {
        let list = DNSNetworkResolverList()
        list.start(reading: [lan])
        let epoch = list.snapshot.epoch
        
        list.clear()
        
        #expect(list.snapshot.endpoints.isEmpty)
        #expect(list.snapshot.binding == .bound(nil))
        #expect(list.snapshot.epoch > epoch)
    }
}

/// Scripts the system side of a reassertion and records what the tunnel was told, in order.
private final class FakeTunnel: Sendable {
    private let state = Mutex(State())
    
    private struct State {
        var events: [String] = []
        var readings: [[DNSNetworkResolverCandidate]] = []
        var refuseWithoutDNS = false
        var refuseWithDNS = false
        var listDuringRead: [DNSResolverEndpoint]?
    }
    
    var events: [String] {
        state.withLock { $0.events }
    }
    
    func script(readings: [[DNSNetworkResolverCandidate]] = [], refuseWithoutDNS: Bool = false, refuseWithDNS: Bool = false) {
        state.withLock {
            $0.readings = readings
            $0.refuseWithoutDNS = refuseWithoutDNS
            $0.refuseWithDNS = refuseWithDNS
        }
    }
    
    func record(_ event: String) {
        state.withLock { $0.events.append(event) }
    }
    
    func nextReading() -> [DNSNetworkResolverCandidate] {
        state.withLock { state in
            state.events.append("read")
            return state.readings.isEmpty ? [] : state.readings.removeFirst()
        }
    }
    
    func apply(includesDNS: Bool) -> Bool {
        state.withLock { state in
            state.events.append(includesDNS ? "settings+dns" : "settings-dns")
            return includesDNS ? !state.refuseWithDNS : !state.refuseWithoutDNS
        }
    }
}

@Suite("DNS resolver reassertion")
struct DNSResolverReassertionTests {
    private func make(_ tunnel: FakeTunnel, list: DNSNetworkResolverList) -> DNSResolverReassertion {
        DNSResolverReassertion(
            list: list,
            read: { tunnel.nextReading() },
            setReasserting: { tunnel.record("reasserting=\($0)") },
            applySettings: { tunnel.apply(includesDNS: $0) }
        )
    }
    
    private func started(on interface: DNSUnderlyingInterface, reading: [DNSNetworkResolverCandidate]) -> DNSNetworkResolverList {
        let list = DNSNetworkResolverList()
        list.start(reading: reading)
        list.adopt(interface)
        return list
    }
    
    @Test
    func `A new interface runs the window in order and takes the new network's resolvers`() async {
        let tunnel = FakeTunnel()
        tunnel.script(readings: [[carrier]])
        let list = started(on: wifi, reading: [lan])
        
        let outcome = await make(tunnel, list: list).handle(cellular)
        
        #expect(outcome == .reread(usable: true))
        #expect(tunnel.events == ["reasserting=true", "settings-dns", "read", "settings+dns", "reasserting=false"])
        #expect(list.snapshot.endpoints == [endpoint("10.64.0.1")])
        #expect(list.snapshot.binding == .bound(cellular))
    }
    
    @Test
    func `The old network's list is gone before the window opens`() async {
        let list = started(on: wifi, reading: [lan])
        let observed = Mutex<[DNSResolverEndpoint]?>(nil)
        let reassertion = DNSResolverReassertion(
            list: list,
            read: { [] },
            setReasserting: { _ in },
            applySettings: { includesDNS in
                if !includesDNS {
                    observed.withLock { $0 = list.snapshot.endpoints }
                }
                return true
            }
        )
        
        _ = await reassertion.handle(cellular)
        
        #expect(observed.withLock { $0 } == [])
    }
    
    @Test
    func `A reading with nothing usable leaves the list empty and the settings restored`() async {
        let tunnel = FakeTunnel()
        tunnel.script(readings: [[candidate(DNSTunnelAddresses.standard.ipv4Server)]])
        let list = started(on: wifi, reading: [lan])
        
        let outcome = await make(tunnel, list: list).handle(cellular)
        
        #expect(outcome == .reread(usable: false))
        #expect(list.snapshot.endpoints.isEmpty)
        #expect(tunnel.events.last == "reasserting=false")
        #expect(tunnel.events.contains("settings+dns"))
    }
    
    @Test
    func `The same interface with its list runs nothing`() async {
        let tunnel = FakeTunnel()
        let list = started(on: wifi, reading: [lan])
        let epoch = list.snapshot.epoch
        
        let outcome = await make(tunnel, list: list).handle(wifi)
        
        #expect(outcome == .kept)
        #expect(tunnel.events.isEmpty)
        #expect(list.snapshot.epoch == epoch)
    }
    
    @Test
    func `The first report ties the list of the start to its network and touches no setting`() async {
        let tunnel = FakeTunnel()
        let list = DNSNetworkResolverList()
        list.start(reading: [lan])
        
        let outcome = await make(tunnel, list: list).handle(wifi)
        
        #expect(outcome == .adopted)
        #expect(tunnel.events.isEmpty)
        #expect(list.snapshot.binding == .bound(wifi))
    }
    
    @Test
    func `A start without a network learns the resolvers when one appears`() async {
        let tunnel = FakeTunnel()
        tunnel.script(readings: [[lan]])
        let list = DNSNetworkResolverList()
        list.start(reading: [])
        let reassertion = make(tunnel, list: list)
        
        #expect(await reassertion.handle(nil) == .cleared)
        #expect(await reassertion.handle(wifi) == .reread(usable: true))
        
        #expect(list.snapshot.endpoints == [endpoint("192.168.1.1")])
    }
    
    @Test
    func `Losing the network drops the list, and nothing runs`() async {
        let tunnel = FakeTunnel()
        let list = started(on: wifi, reading: [lan])
        
        let outcome = await make(tunnel, list: list).handle(nil)
        
        #expect(outcome == .cleared)
        #expect(list.snapshot.endpoints.isEmpty)
        #expect(tunnel.events.isEmpty)
    }
    
    @Test
    func `Switching to a network and back never reuses the first list`() async {
        let tunnel = FakeTunnel()
        tunnel.script(readings: [[carrier], []])
        let list = started(on: wifi, reading: [lan])
        let reassertion = make(tunnel, list: list)
        
        _ = await reassertion.handle(cellular)
        _ = await reassertion.handle(wifi)
        
        #expect(list.snapshot.endpoints.isEmpty)
    }
    
    @Test
    func `Settings without DNS refused: nothing is read, the list is empty and the mark is cleared`() async {
        let tunnel = FakeTunnel()
        tunnel.script(readings: [[carrier]], refuseWithoutDNS: true)
        let list = started(on: wifi, reading: [lan])
        
        let outcome = await make(tunnel, list: list).handle(cellular)
        
        #expect(outcome == .settingsRefused)
        #expect(!tunnel.events.contains("read"))
        #expect(list.snapshot.endpoints.isEmpty)
        #expect(tunnel.events.last == "reasserting=false")
    }
    
    @Test
    func `A refused window is tried again at the next report`() async {
        let tunnel = FakeTunnel()
        tunnel.script(readings: [[carrier]], refuseWithoutDNS: true)
        let list = started(on: wifi, reading: [lan])
        let reassertion = make(tunnel, list: list)
        _ = await reassertion.handle(cellular)
        
        tunnel.script(readings: [[carrier]])
        let outcome = await reassertion.handle(cellular)
        
        #expect(outcome == .reread(usable: true))
    }
    
    @Test
    func `Full settings refused after the DNS part came off is reported, so the caller ends the tunnel`() async {
        let tunnel = FakeTunnel()
        tunnel.script(readings: [[carrier]], refuseWithDNS: true)
        let list = started(on: wifi, reading: [lan])
        
        let outcome = await make(tunnel, list: list).handle(cellular)
        
        #expect(outcome == .dnsNotRestored)
        #expect(tunnel.events.last == "reasserting=false")
    }
    
    @Test
    func `A cancelled task opens no window`() async {
        let tunnel = FakeTunnel()
        let list = started(on: wifi, reading: [lan])
        let reassertion = make(tunnel, list: list)
        
        let outcome = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await reassertion.handle(cellular)
        }.value
        
        #expect(outcome == .cancelled)
        #expect(tunnel.events.isEmpty)
        #expect(list.snapshot.endpoints == [endpoint("192.168.1.1")])
    }
}
