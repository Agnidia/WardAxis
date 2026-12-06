//
//  ProviderDiagnosticsChannelTests.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
@testable import WardAxisFilter
#if os(macOS)
import Security
#endif

private let host = "com.agnidia.wardaxis"
private let team = "ABCDE12345"
private let service = "\(team).\(host).networkfilter"

/// A name that is valid except for one thing, so a test fails for that one reason only.
private func repeated(_ character: Character, _ count: Int) -> String {
    String(repeating: character, count: count)
}

@Suite("Provider diagnostics channel")
struct ProviderDiagnosticsChannelTests {
    // MARK: - Requirement
    
    @Test
    func `A valid identifier and team build the exact requirement`() {
        let requirement = ProviderDiagnosticsChannel.requirement(signingIdentifier: host, teamIdentifier: team)
        
        #expect(requirement == #"identifier "com.agnidia.wardaxis" and anchor apple generic and (certificate leaf[field.1.2.840.113635.100.6.1.9] or certificate leaf[subject.OU] = "ABCDE12345")"#)
    }
    
    @Test
    func `The requirement pins both the identifier and the team`() throws {
        let requirement = try #require(ProviderDiagnosticsChannel.requirement(signingIdentifier: host, teamIdentifier: team))
        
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
        #expect(ProviderDiagnosticsChannel.requirement(signingIdentifier: identifier, teamIdentifier: team) != nil)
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
        #expect(ProviderDiagnosticsChannel.requirement(signingIdentifier: identifier, teamIdentifier: team) == nil)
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
        #expect(ProviderDiagnosticsChannel.requirement(signingIdentifier: host, teamIdentifier: teamIdentifier) == nil)
    }
    
    @Test
    func `The requirement compiles as a code requirement`() throws {
#if os(macOS)
        let requirement = try #require(ProviderDiagnosticsChannel.requirement(signingIdentifier: host, teamIdentifier: team))
        var compiled: SecRequirement?
        
        #expect(SecRequirementCreateWithString(requirement as CFString, [], &compiled) == errSecSuccess)
        #expect(compiled != nil)
#endif
    }
    
    // MARK: - Service name
    
    @Test
    func `The service name of this host and team is accepted`() {
        #expect(ProviderDiagnosticsChannel.validatedServiceName(service, hostBundleID: host, teamIdentifier: team) == service)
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
        #expect(ProviderDiagnosticsChannel.validatedServiceName(rawValue, hostBundleID: host, teamIdentifier: team) == nil)
    }
    
    @Test
    func `A service name over the length bound is refused even when it names the host`() {
        let longHost = "com." + repeated("a", 240)
        let name = "\(team).\(longHost).networkfilter"
        
        #expect(name.utf8.count > ProviderDiagnosticsChannel.maximumNameLength)
        #expect(ProviderDiagnosticsChannel.validatedServiceName(name, hostBundleID: longHost, teamIdentifier: team) == nil)
    }
    
    @Test
    func `A service name at the length bound is accepted`() {
        let fixed = "\(team)..networkfilter".utf8.count
        let longHost = repeated("a", ProviderDiagnosticsChannel.maximumNameLength - fixed)
        let name = "\(team).\(longHost).networkfilter"
        
        #expect(name.utf8.count == ProviderDiagnosticsChannel.maximumNameLength)
        #expect(ProviderDiagnosticsChannel.validatedServiceName(name, hostBundleID: longHost, teamIdentifier: team) == name)
    }
    
    @Test(arguments: [nil, "", "ABCDE1234", "abcde12345", "ABCDE12345X", "ABCDE1234\""] as [String?])
    func `A missing or malformed own team refuses every name`(teamIdentifier: String?) {
        #expect(ProviderDiagnosticsChannel.validatedServiceName(service, hostBundleID: host, teamIdentifier: teamIdentifier) == nil)
    }
    
    @Test(arguments: [nil, "", "com.agnidia.wardaxis ", "com.agnidia.\"x", "com.agnidia.wardaxis\n", ".com"] as [String?])
    func `A missing or malformed host refuses every name`(hostBundleID: String?) {
        #expect(ProviderDiagnosticsChannel.validatedServiceName(service, hostBundleID: hostBundleID, teamIdentifier: team) == nil)
    }
    
    @Test
    func `A name of another team is refused even for the right host`() {
        let foreign = "ZZZZZ99999.\(host).networkfilter"
        
        #expect(ProviderDiagnosticsChannel.validatedServiceName(foreign, hostBundleID: host, teamIdentifier: team) == nil)
        #expect(ProviderDiagnosticsChannel.validatedServiceName(foreign, hostBundleID: host, teamIdentifier: "ZZZZZ99999") == foreign)
    }
    
    // MARK: - Host bundle ID
    
    @Test(arguments: [
        ("com.agnidia.wardaxis.networkfilter", "com.agnidia.wardaxis"),
        ("a.networkfilter", "a"),
        ("com.agnidia.wardaxis.lab.networkfilter", "com.agnidia.wardaxis.lab"),
        ("A1-b.networkfilter", "A1-b")
    ])
    func `The host is the extension ID without its suffix`(extensionID: String, expectedHost: String) {
        #expect(ProviderDiagnosticsChannel.hostBundleID(ofExtension: extensionID) == expectedHost)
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
        #expect(ProviderDiagnosticsChannel.hostBundleID(ofExtension: extensionID) == nil)
    }
    
    @Test
    func `The host of the longest extension ID is still bounded`() {
        let suffix = ".networkfilter"
        let atBound = repeated("a", ProviderDiagnosticsChannel.maximumNameLength - suffix.utf8.count) + suffix
        let overBound = "a" + atBound
        
        #expect(ProviderDiagnosticsChannel.hostBundleID(ofExtension: atBound) != nil)
        #expect(ProviderDiagnosticsChannel.hostBundleID(ofExtension: overBound) == nil)
    }
    
    @Test
    func `The host and the service name agree for one extension`() throws {
        let extensionID = "\(host).networkfilter"
        
        let derivedHost = try #require(ProviderDiagnosticsChannel.hostBundleID(ofExtension: extensionID))
        
        #expect(ProviderDiagnosticsChannel.validatedServiceName(service, hostBundleID: derivedHost, teamIdentifier: team) == service)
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
        #expect(data.count <= ProviderDiagnosticsChannel.maximumReplySize)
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
        
        #expect(try ProviderDiagnosticsChannel.decodeReply(SchemaCodec.encode(expected)) == expected)
    }
    
    @Test
    func `The reply of a stopped provider decodes as stopped, with no policy claimed`() throws {
        let stopped = ProviderDiagnostics(
            state: .stopped,
            policy: .none,
            lastError: .init(kind: .startFailed, occurredAt: Self.startedAt),
            startedAt: nil
        )
        
        let decoded = try #require(try ProviderDiagnosticsChannel.decodeReply(SchemaCodec.encode(stopped)))
        
        #expect(decoded.state == .stopped)
        #expect(decoded.startedAt == nil)
        #expect(decoded.lastError?.kind == .startFailed)
    }
    
    @Test
    func `Empty data is refused, which is what a failed encode in the extension sends`() {
        #expect(ProviderDiagnosticsChannel.decodeReply(Data()) == nil)
    }
    
    @Test
    func `A reply over the reply bound is refused although the codec would read it`() throws {
        let valid = try SchemaCodec.encode(ProviderDiagnostics(state: .stopped, policy: .none, lastError: nil, startedAt: nil))
        let oversize = padded(valid, to: ProviderDiagnosticsChannel.maximumReplySize + 1)
        #expect(oversize.count < SchemaLimits.maximumDocumentSize)
        
        #expect(ProviderDiagnosticsChannel.decodeReply(oversize) == nil)
    }
    
    @Test
    func `A reply exactly at the reply bound is still read`() throws {
        let valid = try SchemaCodec.encode(ProviderDiagnostics(state: .stopped, policy: .none, lastError: nil, startedAt: nil))
        let atBound = padded(valid, to: ProviderDiagnosticsChannel.maximumReplySize)
        
        #expect(ProviderDiagnosticsChannel.decodeReply(atBound)?.state == .stopped)
    }
    
    @Test(arguments: [SchemaLimits.maximumDocumentSize + 1, 1_000_000])
    func `A very large reply is refused without being parsed`(size: Int) {
        #expect(ProviderDiagnosticsChannel.decodeReply(Data(repeating: 0x7B, count: size)) == nil)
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
        #expect(ProviderDiagnosticsChannel.decodeReply(Data(text.utf8)) == nil)
    }
    
    @Test
    func `Binary garbage is refused`() {
        let garbage = Data((0..<512).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) })
        
        #expect(ProviderDiagnosticsChannel.decodeReply(garbage) == nil)
    }
    
    @Test
    func `A truncated reply is refused`() throws {
        let valid = try SchemaCodec.encode(ProviderDiagnostics(state: .stopped, policy: .none, lastError: nil, startedAt: nil))
        
        for length in [1, valid.count / 2, valid.count - 1] {
            #expect(ProviderDiagnosticsChannel.decodeReply(valid.prefix(length)) == nil)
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
        #expect(ProviderDiagnosticsChannel.decodeReply(document(schema: kind, body: runningBody)) == nil)
    }
    
    @Test(arguments: [0, 2, 3, -1, 1000])
    func `A schema version that this build does not read is refused`(version: Int) {
        #expect(ProviderDiagnosticsChannel.decodeReply(document(version: version, body: runningBody)) == nil)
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
        #expect(ProviderDiagnosticsChannel.decodeReply(document(body: body)) == nil)
    }
    
    @Test
    func `A repeated key is refused`() {
        let body = #"{"policy":"baseline","startedAt":"2027-01-15T08:00:00Z","state":"running","state":"stopped"}"#
        
        #expect(ProviderDiagnosticsChannel.decodeReply(document(body: body)) == nil)
    }
    
    @Test
    func `A reply with hostile text in a state field is refused`() {
        let hostile = document(body: #"{"policy":"baseline","state":"running\u0000<script>"}"#)
        
        #expect(ProviderDiagnosticsChannel.decodeReply(hostile) == nil)
    }
}
