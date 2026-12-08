//
//  ProviderChannelTests.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import Testing
import WardAxisCore
import WardAxisPolicy
@testable import WardAxisFilter
#if os(macOS)
import Security
#endif

private let host = "com.agnidia.wardaxis"
private let team = "ABCDE12345"
private let service = "\(team).\(host).networkfilter"
private let dnsService = "\(team).\(host).dnsproxy"

/// A name that is valid except for one thing, so a test fails for that one reason only.
private func repeated(_ character: Character, _ count: Int) -> String {
    String(repeating: character, count: count)
}

#if os(macOS)
private final class ApplyRecorder: Sendable {
    private let documents = Mutex<[Data]>([])
    
    var calls: Int {
        documents.withLock { $0.count }
    }
    
    var received: [Data] {
        documents.withLock { $0 }
    }
    
    func record(_ document: Data, answer: DNSPolicyApplyOutcome) -> DNSPolicyApplyOutcome {
        documents.withLock { $0.append(document) }
        return answer
    }
}

private func reply(of service: DNSProxyApplyXPCService, to document: Data) async -> Int {
    await withCheckedContinuation { continuation in
        service.apply(document: document) { continuation.resume(returning: $0) }
    }
}
#endif

@Suite("Provider channel")
struct ProviderChannelTests {
    // MARK: - Requirement
    
    @Test
    func `A valid identifier and team build the exact requirement`() {
        let requirement = ProviderChannel.requirement(signingIdentifier: host, teamIdentifier: team)
        
        #expect(requirement == #"identifier "com.agnidia.wardaxis" and anchor apple generic and (certificate leaf[field.1.2.840.113635.100.6.1.9] or certificate leaf[subject.OU] = "ABCDE12345")"#)
    }
    
    @Test
    func `The requirement pins both the identifier and the team`() throws {
        let requirement = try #require(ProviderChannel.requirement(signingIdentifier: host, teamIdentifier: team))
        
        #expect(requirement.hasPrefix("identifier \"\(host)\" and "))
        #expect(requirement.contains("\"\(team)\""))
        #expect(requirement.contains("anchor apple generic"))
    }
    
    @Test(arguments: [
        #"com.agnidia"#,
        #"a"#,
        "A1-b.C2",
        "9app",
        repeated("a", 255)
    ])
    func `A bundle identifier in its fixed form is accepted`(identifier: String) {
        #expect(ProviderChannel.requirement(signingIdentifier: identifier, teamIdentifier: team) != nil)
    }
    
    @Test(arguments: [
        "",
        #"com.agnidia"x"#,
        #"com.agnidia" or identifier "com.evil"#,
        #"com.agnidia"#.appending("\""),
        "com.agnidia.wardaxis ",
        " com.agnidia.wardaxis",
        "com agnidia",
        "com.agnidia.wardaxis or anchor apple",
        "com.agnidia.wardaxis and true",
        "com.agnidia.wardaxis)",
        "(com.agnidia.wardaxis",
        "com.agnidia.*",
        "com.agnidia.wardaxis\n",
        "com.agnidia.wardaxis\u{0}",
        "com.agnidia.wardaxis!",
        "com.agnidia.wardaxis=1",
        "com/agnidia",
        "com_agnidia",
        ".com.agnidia",
        "-com.agnidia",
        "com.agnidia.wardaxis\u{FF0E}x",
        "com.agnidia.w\u{00E4}rdaxis",
        repeated("a", 256)
    ])
    func `A signing identifier that could alter the requirement is refused`(identifier: String) {
        #expect(ProviderChannel.requirement(signingIdentifier: identifier, teamIdentifier: team) == nil)
    }
    
    @Test(arguments: [
        "",
        "ABCDE1234",
        "ABCDE123456",
        "abcde12345",
        "ABCDE1234\"",
        #"ABCDE12345" or true"#,
        "ABCDE 2345",
        "ABCDE-2345",
        "ABCDE1234\n",
        "ABCDE1234\u{00C9}",
        "ABCDE1234\u{FF11}",
        repeated("A", 300)
    ])
    func `A team identifier that is not ten uppercase letters and digits is refused`(teamIdentifier: String) {
        #expect(ProviderChannel.requirement(signingIdentifier: host, teamIdentifier: teamIdentifier) == nil)
    }
    
    @Test
    func `The requirement compiles as a code requirement`() throws {
#if os(macOS)
        let requirement = try #require(ProviderChannel.requirement(signingIdentifier: host, teamIdentifier: team))
        var compiled: SecRequirement?
        
        #expect(SecRequirementCreateWithString(requirement as CFString, [], &compiled) == errSecSuccess)
        #expect(compiled != nil)
#endif
    }
    
    // MARK: - Service name
    
    @Test
    func `The service name of this host and team is accepted`() {
        #expect(ProviderChannel.validatedServiceName(service, hostBundleID: host, teamIdentifier: team, component: .networkFilter) == service)
    }
    
    @Test(arguments: [
        nil,
        "",
        "$(APP_GROUP_ID).networkfilter",
        "ABCDE12345.com.agnidia.wardaxis.$(SUFFIX)",
        "$(TeamIdentifierPrefix)com.agnidia.wardaxis.networkfilter",
        "com.agnidia.wardaxis.networkfilter",
        "ABCDE12345.com.agnidia.wardaxis",
        "ABCDE12345.com.agnidia.wardaxis.",
        "ABCDE12345.com.agnidia.wardaxis.networkfilter.nested",
        "ABCDE12345.com.agnidia.wardaxis.networkfilter.",
        "ABCDE12345.com.agnidia.wardaxis.NetworkFilter",
        "ABCDE12345.com.agnidia.wardaxis.network",
        "ABCDE12345.com.agnidia.wardaxisevil.networkfilter",
        "ABCDE12345.com.example.wardaxis.networkfilter",
        "ZZZZZ99999.com.agnidia.wardaxis.networkfilter",
        "abcde12345.com.agnidia.wardaxis.networkfilter",
        "ABCDE1234.com.agnidia.wardaxis.networkfilter",
        "ABCDE123456.com.agnidia.wardaxis.networkfilter",
        "ABCDE12345..com.agnidia.wardaxis.networkfilter",
        " ABCDE12345.com.agnidia.wardaxis.networkfilter",
        "ABCDE12345.com.agnidia.wardaxis.networkfilter ",
        "ABCDE12345.com.agnidia.wardaxis.networkfilter\n",
        "ABCDE12345.com.agnidia.wardaxis.networkfilter\u{0}",
        "ABCDE12345.com.agnidia.wardaxis.network/filter",
        "ABCDE12345.com.agnidia.wardaxis.netw\u{00F6}rkfilter"
    ] as [String?])
    func `A service name that is not the one expected form is refused`(rawValue: String?) {
        #expect(ProviderChannel.validatedServiceName(rawValue, hostBundleID: host, teamIdentifier: team, component: .networkFilter) == nil)
    }
    
    @Test
    func `A service name over the length bound is refused even when it names the host`() {
        let longHost = "com." + repeated("a", 240)
        let name = "\(team).\(longHost).networkfilter"
        
        #expect(name.utf8.count > ProviderChannel.maximumNameLength)
        #expect(ProviderChannel.validatedServiceName(name, hostBundleID: longHost, teamIdentifier: team, component: .networkFilter) == nil)
    }
    
    @Test
    func `A service name at the length bound is accepted`() {
        let fixed = "\(team)..networkfilter".utf8.count
        let longHost = repeated("a", ProviderChannel.maximumNameLength - fixed)
        let name = "\(team).\(longHost).networkfilter"
        
        #expect(name.utf8.count == ProviderChannel.maximumNameLength)
        #expect(ProviderChannel.validatedServiceName(name, hostBundleID: longHost, teamIdentifier: team, component: .networkFilter) == name)
    }
    
    @Test(arguments: [nil, "", "ABCDE1234", "abcde12345", "ABCDE12345X", "ABCDE1234\""] as [String?])
    func `A missing or malformed own team refuses every name`(teamIdentifier: String?) {
        #expect(ProviderChannel.validatedServiceName(service, hostBundleID: host, teamIdentifier: teamIdentifier, component: .networkFilter) == nil)
    }
    
    @Test(arguments: [nil, "", "com.agnidia.wardaxis ", "com.agnidia.\"x", "com.agnidia.wardaxis\n", ".com"] as [String?])
    func `A missing or malformed host refuses every name`(hostBundleID: String?) {
        #expect(ProviderChannel.validatedServiceName(service, hostBundleID: hostBundleID, teamIdentifier: team, component: .networkFilter) == nil)
    }
    
    @Test
    func `A name of another team is refused even for the right host`() {
        let foreign = "ZZZZZ99999.\(host).networkfilter"
        
        #expect(ProviderChannel.validatedServiceName(foreign, hostBundleID: host, teamIdentifier: team, component: .networkFilter) == nil)
        #expect(ProviderChannel.validatedServiceName(foreign, hostBundleID: host, teamIdentifier: "ZZZZZ99999", component: .networkFilter) == foreign)
    }
    
    // MARK: - Host bundle ID
    
    @Test(arguments: [
        ("com.agnidia.wardaxis.networkfilter", "com.agnidia.wardaxis"),
        ("a.networkfilter", "a"),
        ("com.agnidia.wardaxis.lab.networkfilter", "com.agnidia.wardaxis.lab"),
        ("A1-b.networkfilter", "A1-b")
    ])
    func `The host is the extension ID without its suffix`(extensionID: String, expectedHost: String) {
        #expect(ProviderChannel.hostBundleID(ofExtension: extensionID, component: .networkFilter) == expectedHost)
    }
    
    @Test(arguments: [
        nil,
        "",
        ".networkfilter",
        "networkfilter",
        "com.agnidia.wardaxis",
        "com.agnidia.wardaxis.networkfilter.nested",
        "com.agnidia.wardaxis.networkfilters",
        "com.agnidia.wardaxis.NetworkFilter",
        "com.agnidia.wardaxis.networkfilter ",
        "com.agnidia.wardaxis networkfilter",
        "com.agnidia.wardaxis\".networkfilter",
        "com.agnidia.wardaxis.networkfilter\n",
        "com.agnidia.w\u{00E4}rdaxis.networkfilter",
        "-com.networkfilter",
        "..networkfilter",
        "com.agnidia.wardaxis.networkfilter\u{0}",
        repeated("a", 250) + ".networkfilter"
    ] as [String?])
    func `An ID that is not an extension of one host is refused`(extensionID: String?) {
        #expect(ProviderChannel.hostBundleID(ofExtension: extensionID, component: .networkFilter) == nil)
    }
    
    @Test
    func `The host of the longest extension ID is still bounded`() {
        let suffix = ".networkfilter"
        let atBound = repeated("a", ProviderChannel.maximumNameLength - suffix.utf8.count) + suffix
        let overBound = "a" + atBound
        
        #expect(ProviderChannel.hostBundleID(ofExtension: atBound, component: .networkFilter) != nil)
        #expect(ProviderChannel.hostBundleID(ofExtension: overBound, component: .networkFilter) == nil)
    }
    
    @Test
    func `The host and the service name agree for one extension`() throws {
        let extensionID = "\(host).networkfilter"
        
        let derivedHost = try #require(ProviderChannel.hostBundleID(ofExtension: extensionID, component: .networkFilter))
        
        #expect(ProviderChannel.validatedServiceName(service, hostBundleID: derivedHost, teamIdentifier: team, component: .networkFilter) == service)
    }
    
    // MARK: - DNS proxy component
    
    @Test
    func `The components have fixed, distinct suffixes and nothing else`() {
        #expect(ProviderChannelComponent.networkFilter.rawValue == "networkfilter")
        #expect(ProviderChannelComponent.dnsProxy.rawValue == "dnsproxy")
        #expect(Set(ProviderChannelComponent.allCases.map(\.rawValue)).count == ProviderChannelComponent.allCases.count)
        #expect(ProviderChannelComponent.allCases.count == 2)
    }
    
    @Test
    func `The service name of each component ends in its own suffix`() {
        #expect(ProviderChannel.serviceName(hostBundleID: host, teamIdentifier: team, component: .networkFilter) == service)
        #expect(ProviderChannel.serviceName(hostBundleID: host, teamIdentifier: team, component: .dnsProxy) == "ABCDE12345.com.agnidia.wardaxis.dnsproxy")
        #expect(service != dnsService)
    }
    
    @Test
    func `The DNS proxy service name of this host and team is accepted`() {
        #expect(ProviderChannel.validatedServiceName(dnsService, hostBundleID: host, teamIdentifier: team, component: .dnsProxy) == dnsService)
    }
    
    @Test
    func `A filter service name is refused for the DNS proxy, so a policy never reaches the filter`() {
        #expect(ProviderChannel.validatedServiceName(service, hostBundleID: host, teamIdentifier: team, component: .dnsProxy) == nil)
    }
    
    @Test
    func `A DNS proxy service name is refused for the filter, so a diagnostics read never dials the proxy`() {
        #expect(ProviderChannel.validatedServiceName(dnsService, hostBundleID: host, teamIdentifier: team, component: .networkFilter) == nil)
    }
    
    @Test(arguments: [
        nil,
        "",
        "$(APP_GROUP_ID).dnsproxy",
        "ABCDE12345.com.agnidia.wardaxis.$(SUFFIX)",
        "$(TeamIdentifierPrefix)com.agnidia.wardaxis.dnsproxy",
        "com.agnidia.wardaxis.dnsproxy",
        "ABCDE12345.com.agnidia.wardaxis",
        "ABCDE12345.com.agnidia.wardaxis.",
        "ABCDE12345.com.agnidia.wardaxis.dnsproxy.nested",
        "ABCDE12345.com.agnidia.wardaxis.dnsproxy.",
        "ABCDE12345.com.agnidia.wardaxis.DNSProxy",
        "ABCDE12345.com.agnidia.wardaxis.dnsproxies",
        "ABCDE12345.com.agnidia.wardaxis.dns",
        "ABCDE12345.com.agnidia.wardaxisevil.dnsproxy",
        "ABCDE12345.com.example.wardaxis.dnsproxy",
        "ZZZZZ99999.com.agnidia.wardaxis.dnsproxy",
        "abcde12345.com.agnidia.wardaxis.dnsproxy",
        "ABCDE1234.com.agnidia.wardaxis.dnsproxy",
        "ABCDE123456.com.agnidia.wardaxis.dnsproxy",
        "ABCDE12345..com.agnidia.wardaxis.dnsproxy",
        " ABCDE12345.com.agnidia.wardaxis.dnsproxy",
        "ABCDE12345.com.agnidia.wardaxis.dnsproxy ",
        "ABCDE12345.com.agnidia.wardaxis.dnsproxy\n",
        "ABCDE12345.com.agnidia.wardaxis.dnsproxy\u{0}",
        "ABCDE12345.com.agnidia.wardaxis.dns/proxy",
        "ABCDE12345.com.agnidia.wardaxis.dnspr\u{00F6}xy",
        "ABCDE12345.com.agnidia.wardaxis.dnsproxy\u{FF0E}x"
    ] as [String?])
    func `A DNS proxy service name that is not the one expected form is refused`(rawValue: String?) {
        #expect(ProviderChannel.validatedServiceName(rawValue, hostBundleID: host, teamIdentifier: team, component: .dnsProxy) == nil)
    }
    
    @Test
    func `A DNS proxy service name of another team is refused even for the right host`() {
        let foreign = "ZZZZZ99999.\(host).dnsproxy"
        
        #expect(ProviderChannel.validatedServiceName(foreign, hostBundleID: host, teamIdentifier: team, component: .dnsProxy) == nil)
        #expect(ProviderChannel.validatedServiceName(foreign, hostBundleID: host, teamIdentifier: "ZZZZZ99999", component: .dnsProxy) == foreign)
    }
    
    @Test(arguments: [nil, "", "ABCDE1234", "abcde12345", "ABCDE12345X", "ABCDE1234\""] as [String?])
    func `A missing or malformed own team refuses every DNS proxy name`(teamIdentifier: String?) {
        #expect(ProviderChannel.validatedServiceName(dnsService, hostBundleID: host, teamIdentifier: teamIdentifier, component: .dnsProxy) == nil)
        #expect(ProviderChannel.serviceName(hostBundleID: host, teamIdentifier: teamIdentifier, component: .dnsProxy) == nil)
    }
    
    @Test(arguments: [nil, "", "com.agnidia.wardaxis ", "com.agnidia.\"x", "com.agnidia.wardaxis\n", ".com"] as [String?])
    func `A missing or malformed host refuses every DNS proxy name`(hostBundleID: String?) {
        #expect(ProviderChannel.validatedServiceName(dnsService, hostBundleID: hostBundleID, teamIdentifier: team, component: .dnsProxy) == nil)
        #expect(ProviderChannel.serviceName(hostBundleID: hostBundleID, teamIdentifier: team, component: .dnsProxy) == nil)
    }
    
    @Test
    func `A DNS proxy service name over the length bound is refused, and one at the bound is accepted`() {
        let fixed = "\(team)..dnsproxy".utf8.count
        let atBoundHost = repeated("a", ProviderChannel.maximumNameLength - fixed)
        let atBound = "\(team).\(atBoundHost).dnsproxy"
        let overBoundHost = atBoundHost + "a"
        let overBound = "\(team).\(overBoundHost).dnsproxy"
        
        #expect(atBound.utf8.count == ProviderChannel.maximumNameLength)
        #expect(ProviderChannel.validatedServiceName(atBound, hostBundleID: atBoundHost, teamIdentifier: team, component: .dnsProxy) == atBound)
        #expect(overBound.utf8.count > ProviderChannel.maximumNameLength)
        #expect(ProviderChannel.validatedServiceName(overBound, hostBundleID: overBoundHost, teamIdentifier: team, component: .dnsProxy) == nil)
        #expect(ProviderChannel.serviceName(hostBundleID: overBoundHost, teamIdentifier: team, component: .dnsProxy) == nil)
    }
    
    @Test(arguments: [
        ("com.agnidia.wardaxis.dnsproxy", "com.agnidia.wardaxis"),
        ("a.dnsproxy", "a"),
        ("com.agnidia.wardaxis.lab.dnsproxy", "com.agnidia.wardaxis.lab"),
        ("A1-b.dnsproxy", "A1-b")
    ])
    func `The host of a DNS proxy extension is its ID without the suffix`(extensionID: String, expectedHost: String) {
        #expect(ProviderChannel.hostBundleID(ofExtension: extensionID, component: .dnsProxy) == expectedHost)
    }
    
    @Test(arguments: [
        nil,
        "",
        ".dnsproxy",
        "dnsproxy",
        "com.agnidia.wardaxis",
        "com.agnidia.wardaxis.networkfilter",
        "com.agnidia.wardaxis.dnsproxy.nested",
        "com.agnidia.wardaxis.dnsproxies",
        "com.agnidia.wardaxis.DNSProxy",
        "com.agnidia.wardaxis.dnsproxy ",
        "com.agnidia.wardaxis dnsproxy",
        "com.agnidia.wardaxis\".dnsproxy",
        "com.agnidia.wardaxis.dnsproxy\n",
        "com.agnidia.w\u{00E4}rdaxis.dnsproxy",
        "-com.dnsproxy",
        "..dnsproxy",
        "com.agnidia.wardaxis.dnsproxy\u{0}",
        repeated("a", 250) + ".dnsproxy"
    ] as [String?])
    func `An ID that is not a DNS proxy extension of one host is refused`(extensionID: String?) {
        #expect(ProviderChannel.hostBundleID(ofExtension: extensionID, component: .dnsProxy) == nil)
    }
    
    @Test
    func `An extension ID of the other component yields no host`() {
        #expect(ProviderChannel.hostBundleID(ofExtension: "\(host).networkfilter", component: .dnsProxy) == nil)
        #expect(ProviderChannel.hostBundleID(ofExtension: "\(host).dnsproxy", component: .networkFilter) == nil)
    }
    
    @Test
    func `The host of the longest DNS proxy extension ID is still bounded`() {
        let suffix = ".dnsproxy"
        let atBound = repeated("a", ProviderChannel.maximumNameLength - suffix.utf8.count) + suffix
        let overBound = "a" + atBound
        
        #expect(ProviderChannel.hostBundleID(ofExtension: atBound, component: .dnsProxy) != nil)
        #expect(ProviderChannel.hostBundleID(ofExtension: overBound, component: .dnsProxy) == nil)
    }
    
    @Test
    func `The host and the service name agree for one DNS proxy extension`() throws {
        let extensionID = "\(host).dnsproxy"
        
        let derivedHost = try #require(ProviderChannel.hostBundleID(ofExtension: extensionID, component: .dnsProxy))
        
        #expect(ProviderChannel.validatedServiceName(dnsService, hostBundleID: derivedHost, teamIdentifier: team, component: .dnsProxy) == dnsService)
    }
    
    // MARK: - XPC reply

#if os(macOS)
    @Test
    func `A record is served as a document inside the reply bound`() throws {
        let record = ProviderDiagnostics(
            state: .running,
            policy: .vendor(revision: Int64.max),
            lastError: .init(kind: .policyReplayRefused, occurredAt: Date(timeIntervalSince1970: 1_800_000_000)),
            startedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        
        let data = ProviderDiagnosticsXPCService.encoded(record)
        
        #expect(!data.isEmpty)
        #expect(data.count <= ProviderChannel.maximumReplySize)
        #expect(try SchemaCodec.decode(ProviderDiagnostics.self, from: data) == record)
    }
    
    @Test
    func `A record that cannot be encoded is served as empty data, never as a default`() {
        let contradictory = [
            ProviderDiagnostics(state: .stopped, policy: .baseline, lastError: nil, startedAt: nil),
            ProviderDiagnostics(state: .running, policy: .baseline, lastError: nil, startedAt: nil),
            ProviderDiagnostics(state: .running, policy: .vendor(revision: 0), lastError: nil, startedAt: Date(timeIntervalSince1970: 1_800_000_000))
        ]
        
        for record in contradictory {
            #expect(ProviderDiagnosticsXPCService.encoded(record).isEmpty)
        }
    }
    
    @Test
    func `The service replies with the live record of its recorder`() async {
        let recorder = ProviderDiagnosticsRecorder(clock: { Date(timeIntervalSince1970: 1_800_000_000) })
        recorder.recordStart(.baseline, snapshot: nil)
        let service = ProviderDiagnosticsXPCService(recorder: recorder)
        
        let data = await withCheckedContinuation { continuation in
            service.diagnostics { continuation.resume(returning: $0) }
        }
        
        #expect((try? SchemaCodec.decode(ProviderDiagnostics.self, from: data))?.state == .running)
    }
    
    @Test
    func `The apply service passes the document on once per call and replies with the raw outcome`() async {
        let recorder = ApplyRecorder()
        let applied = DNSProxyApplyXPCService { recorder.record($0, answer: .applied) }
        let refused = DNSProxyApplyXPCService { recorder.record($0, answer: .refused) }
        
        let first = await reply(of: applied, to: Data("one".utf8))
        let second = await reply(of: refused, to: Data("two".utf8))
        
        #expect(first == DNSPolicyApplyOutcome.applied.rawValue)
        #expect(second == DNSPolicyApplyOutcome.refused.rawValue)
        #expect(recorder.received == [Data("one".utf8), Data("two".utf8)])
    }
    
    @Test(arguments: DNSPolicyApplyOutcome.allCases)
    func `Every outcome reaches the app as its fixed code and nothing else`(outcome: DNSPolicyApplyOutcome) async {
        let service = DNSProxyApplyXPCService { _ in outcome }
        
        #expect(await reply(of: service, to: Data("document".utf8)) == outcome.rawValue)
    }
    
    @Test
    func `Empty data reaches the handler, since it means no policy`() async {
        let recorder = ApplyRecorder()
        let service = DNSProxyApplyXPCService { recorder.record($0, answer: .applied) }
        
        #expect(await reply(of: service, to: Data()) == DNSPolicyApplyOutcome.applied.rawValue)
        #expect(recorder.received == [Data()])
    }
    
    @Test
    func `A document at the size bound is passed on, and one byte over is refused before the handler`() async {
        let recorder = ApplyRecorder()
        let service = DNSProxyApplyXPCService { recorder.record($0, answer: .applied) }
        let atBound = Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize)
        let overBound = Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize + 1)
        
        #expect(await reply(of: service, to: atBound) == DNSPolicyApplyOutcome.applied.rawValue)
        #expect(await reply(of: service, to: overBound) == DNSPolicyApplyOutcome.tooLarge.rawValue)
        #expect(await reply(of: service, to: Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize * 64)) == DNSPolicyApplyOutcome.tooLarge.rawValue)
        
        #expect(recorder.calls == 1)
    }
    
    @Test
    func `A burst of apply calls reaches the handler for each call and replies once for each`() async {
        let recorder = ApplyRecorder()
        let service = DNSProxyApplyXPCService { recorder.record($0, answer: .unchanged) }
        
        await withTaskGroup(of: Int.self) { group in
            for _ in 0..<100 {
                group.addTask { await reply(of: service, to: Data("document".utf8)) }
            }
            for await code in group {
                #expect(code == DNSPolicyApplyOutcome.unchanged.rawValue)
            }
        }
        
        #expect(recorder.calls == 100)
    }
    
    @Test
    func `The DNS proxy interface has the one apply method, so the app can send no other command`() {
        var count: UInt32 = 0
        let methods = protocol_copyMethodDescriptionList(DNSProxyChannelXPC.self, true, true, &count)
        defer { free(methods) }
        
        let names = UnsafeBufferPointer(start: methods, count: Int(count)).compactMap { $0.name.map(NSStringFromSelector) }
        
        #expect(names == ["applyWithDocument:reply:"])
    }

#endif
}

@Suite("Provider diagnostics reply")
struct ProviderDiagnosticsReplyTests {
    private static let startedText = "2027-01-15T08:00:00Z"
    private static let startedAt = Date(timeIntervalSince1970: 1_800_000_000)
    
    private func document(schema: String = "wardaxis.provider-diagnostics", version: Int = 1, body: String) -> Data {
        Data(#"{"body":\#(body),"schema":"\#(schema)","schemaVersion":\#(version)}"#.utf8)
    }
    
    private var runningBody: String {
        #"{"policy":"baseline","startedAt":"\#(Self.startedText)","state":"running"}"#
    }
    
    /// A valid document with trailing spaces, so only its size differs from an accepted one.
    private func padded(_ data: Data, to size: Int) -> Data {
        data + Data(repeating: 0x20, count: size - data.count)
    }
    
    @Test
    func `A valid reply decodes to its record`() throws {
        let expected = ProviderDiagnostics(
            state: .running,
            policy: .vendor(revision: 6),
            lastError: .init(kind: .policyReplayRefused, occurredAt: Self.startedAt),
            startedAt: Self.startedAt
        )
        
        #expect(try ProviderChannel.decodeReply(SchemaCodec.encode(expected)) == expected)
    }
    
    @Test
    func `The reply of a stopped provider decodes as stopped, with no policy claimed`() throws {
        let stopped = ProviderDiagnostics(
            state: .stopped,
            policy: .none,
            lastError: .init(kind: .startFailed, occurredAt: Self.startedAt),
            startedAt: nil
        )
        
        let decoded = try #require(try ProviderChannel.decodeReply(SchemaCodec.encode(stopped)))
        
        #expect(decoded.state == .stopped)
        #expect(decoded.startedAt == nil)
        #expect(decoded.lastError?.kind == .startFailed)
    }
    
    @Test
    func `Empty data is refused, which is what a failed encode in the extension sends`() {
        #expect(ProviderChannel.decodeReply(Data()) == nil)
    }
    
    @Test
    func `A reply over the reply bound is refused although the codec would read it`() throws {
        let valid = try SchemaCodec.encode(ProviderDiagnostics(state: .stopped, policy: .none, lastError: nil, startedAt: nil))
        let oversize = padded(valid, to: ProviderChannel.maximumReplySize + 1)
        #expect(oversize.count < SchemaLimits.maximumDocumentSize)
        
        #expect(ProviderChannel.decodeReply(oversize) == nil)
    }
    
    @Test
    func `A reply exactly at the reply bound is still read`() throws {
        let valid = try SchemaCodec.encode(ProviderDiagnostics(state: .stopped, policy: .none, lastError: nil, startedAt: nil))
        let atBound = padded(valid, to: ProviderChannel.maximumReplySize)
        
        #expect(ProviderChannel.decodeReply(atBound)?.state == .stopped)
    }
    
    @Test(arguments: [SchemaLimits.maximumDocumentSize + 1, 1_000_000])
    func `A very large reply is refused without being parsed`(size: Int) {
        #expect(ProviderChannel.decodeReply(Data(repeating: 0x7B, count: size)) == nil)
    }
    
    @Test(arguments: [
        "not json",
        "[]",
        "null",
        "{}",
        "\"text\"",
        "{\"schema\":\"wardaxis.provider-diagnostics\"}",
        "{\"schema\":\"wardaxis.provider-diagnostics\",\"schemaVersion\":1}",
        "{\"schema\":\"wardaxis.provider-diagnostics\",\"schemaVersion\":1,\"body\":null}"
    ])
    func `A malformed reply is refused`(text: String) {
        #expect(ProviderChannel.decodeReply(Data(text.utf8)) == nil)
    }
    
    @Test
    func `Binary garbage is refused`() {
        let garbage = Data((0..<512).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) })
        
        #expect(ProviderChannel.decodeReply(garbage) == nil)
    }
    
    @Test
    func `A truncated reply is refused`() throws {
        let valid = try SchemaCodec.encode(ProviderDiagnostics(state: .stopped, policy: .none, lastError: nil, startedAt: nil))
        
        for length in [1, valid.count / 2, valid.count - 1] {
            #expect(ProviderChannel.decodeReply(valid.prefix(length)) == nil)
        }
    }
    
    @Test(arguments: [
        "wardaxis.security-policy",
        "wardaxis.security-event",
        "wardaxis.application-identity",
        "wardaxis.unknown",
        ""
    ])
    func `A document of another schema kind is refused`(kind: String) {
        #expect(ProviderChannel.decodeReply(document(schema: kind, body: runningBody)) == nil)
    }
    
    @Test(arguments: [0, 2, 3, -1, 1000])
    func `A schema version that this build does not read is refused`(version: Int) {
        #expect(ProviderChannel.decodeReply(document(version: version, body: runningBody)) == nil)
    }
    
    @Test(arguments: [
        #"{"policy":"baseline","startedAt":"2027-01-15T08:00:00Z","state":"paused"}"#,
        #"{"policy":"audit","startedAt":"2027-01-15T08:00:00Z","state":"running"}"#,
        #"{"lastError":{"kind":"diskFull","occurredAt":"2027-01-15T08:00:00Z"},"policy":"none","state":"stopped"}"#,
        #"{"policy":"vendor","policyRevision":0,"startedAt":"2027-01-15T08:00:00Z","state":"running"}"#,
        #"{"policy":"vendor","policyRevision":-1,"startedAt":"2027-01-15T08:00:00Z","state":"running"}"#,
        #"{"policy":"vendor","startedAt":"2027-01-15T08:00:00Z","state":"running"}"#,
        #"{"policy":"baseline","policyRevision":2,"startedAt":"2027-01-15T08:00:00Z","state":"running"}"#,
        #"{"policy":"baseline","state":"running"}"#,
        #"{"policy":"none","startedAt":"2027-01-15T08:00:00Z","state":"stopped"}"#,
        #"{"policy":"baseline","state":"stopped"}"#,
        #"{"policy":"baseline","policyName":"x","startedAt":"2027-01-15T08:00:00Z","state":"running"}"#
    ])
    func `A body that breaks a schema rule is refused, so it never reads as healthy`(body: String) {
        #expect(ProviderChannel.decodeReply(document(body: body)) == nil)
    }
    
    @Test
    func `A repeated key is refused`() {
        let body = #"{"policy":"baseline","startedAt":"2027-01-15T08:00:00Z","state":"running","state":"stopped"}"#
        
        #expect(ProviderChannel.decodeReply(document(body: body)) == nil)
    }
    
    @Test
    func `A reply with hostile text in a state field is refused`() {
        let hostile = document(body: #"{"policy":"baseline","state":"running\u0000<script>"}"#)
        
        #expect(ProviderChannel.decodeReply(hostile) == nil)
    }
}
