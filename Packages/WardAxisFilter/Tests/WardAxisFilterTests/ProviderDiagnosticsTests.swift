//
//  ProviderDiagnosticsTests.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisFilter

private let startDate = Date(timeIntervalSince1970: 1_800_000_000)
/// The same instant as ``startDate``, in the one form `SchemaCodec` accepts.
private let startText = "2027-01-15T08:00:00Z"

private func document(
    schema: String = SchemaKind.providerDiagnostics.rawValue,
    version: Int = SchemaVersion.v1,
    body: String
) -> Data {
    Data(#"{"body":\#(body),"schema":"\#(schema)","schemaVersion":\#(version)}"#.utf8)
}

private func refusal(of data: Data) -> SchemaError? {
    do {
        _ = try SchemaCodec.decode(ProviderDiagnostics.self, from: data)
        return nil
    } catch {
        return error
    }
}

private func violation(_ key: String, _ reason: SchemaViolation.Reason) -> SchemaError {
    .invalid(SchemaViolation(path: "$.body.\(key)", reason: reason))
}

struct RefusedBody: CustomTestStringConvertible, Sendable {
    let name: String
    let body: String
    let error: SchemaError
    
    var testDescription: String {
        name
    }
}

private let refusedBodies = [
    RefusedBody(
        name: "revision zero",
        body: #"{"policy":"vendor","policyRevision":0,"startedAt":"\#(startText)","state":"running"}"#,
        error: violation("policyRevision", .outOfRange)
    ),
    RefusedBody(
        name: "negative revision",
        body: #"{"policy":"vendor","policyRevision":-4,"startedAt":"\#(startText)","state":"running"}"#,
        error: violation("policyRevision", .outOfRange)
    ),
    RefusedBody(
        name: "vendor without revision",
        body: #"{"policy":"vendor","startedAt":"\#(startText)","state":"running"}"#,
        error: violation("policyRevision", .missingRequired)
    ),
    RefusedBody(
        name: "revision on the baseline",
        body: #"{"policy":"baseline","policyRevision":3,"startedAt":"\#(startText)","state":"running"}"#,
        error: violation("policyRevision", .contradictory)
    ),
    RefusedBody(
        name: "revision on no policy",
        body: #"{"policy":"none","policyRevision":3,"startedAt":"\#(startText)","state":"running"}"#,
        error: violation("policyRevision", .contradictory)
    ),
    RefusedBody(
        name: "running without a start date",
        body: #"{"policy":"baseline","state":"running"}"#,
        error: violation("startedAt", .missingRequired)
    ),
    RefusedBody(
        name: "stopped with a start date",
        body: #"{"policy":"none","startedAt":"\#(startText)","state":"stopped"}"#,
        error: violation("startedAt", .contradictory)
    ),
    RefusedBody(
        name: "stopped that claims the baseline",
        body: #"{"policy":"baseline","state":"stopped"}"#,
        error: violation("policy", .contradictory)
    ),
    RefusedBody(
        name: "stopped that claims a vendor policy",
        body: #"{"policy":"vendor","policyRevision":2,"state":"stopped"}"#,
        error: violation("policy", .contradictory)
    ),
    RefusedBody(
        name: "unknown state",
        body: #"{"policy":"baseline","startedAt":"\#(startText)","state":"paused"}"#,
        error: .wrongShape(path: "$.body.state")
    ),
    RefusedBody(
        name: "unknown policy kind",
        body: #"{"policy":"audit","startedAt":"\#(startText)","state":"running"}"#,
        error: .wrongShape(path: "$.body.policy")
    ),
    RefusedBody(
        name: "unknown error kind",
        body: #"{"lastError":{"kind":"diskFull","occurredAt":"\#(startText)"},"policy":"none","state":"stopped"}"#,
        error: .wrongShape(path: "$.body.lastError.kind")
    ),
    RefusedBody(
        name: "missing state",
        body: #"{"policy":"baseline","startedAt":"\#(startText)"}"#,
        error: .wrongShape(path: "$.body.state")
    ),
    RefusedBody(
        name: "state of the wrong type",
        body: #"{"policy":"baseline","startedAt":"\#(startText)","state":true}"#,
        error: .wrongShape(path: "$.body.state")
    ),
    RefusedBody(
        name: "a field the schema does not define",
        body: #"{"policy":"baseline","policyName":"x","startedAt":"\#(startText)","state":"running"}"#,
        error: .unknownField(path: "$.body")
    ),
    RefusedBody(
        name: "an explicit null for an optional field",
        body: #"{"lastError":null,"policy":"baseline","startedAt":"\#(startText)","state":"running"}"#,
        error: .unknownField(path: "$.body")
    ),
    RefusedBody(
        name: "a date with a fraction",
        body: #"{"policy":"baseline","startedAt":"2027-01-15T08:00:00.5Z","state":"running"}"#,
        error: .wrongShape(path: "$.body.startedAt")
    ),
    RefusedBody(
        name: "a date with an offset",
        body: #"{"policy":"baseline","startedAt":"2027-01-15T10:00:00+02:00","state":"running"}"#,
        error: .wrongShape(path: "$.body.startedAt")
    )
]

@Suite("Provider diagnostics record")
struct ProviderDiagnosticsTests {
    @Test(arguments: [
        ProviderDiagnostics(state: .running, policy: .baseline, lastError: nil, startedAt: startDate),
        ProviderDiagnostics(state: .running, policy: .vendor(revision: 7), lastError: nil, startedAt: startDate),
        ProviderDiagnostics(state: .running, policy: .vendor(revision: Int64.max), lastError: nil, startedAt: startDate),
        ProviderDiagnostics(
            state: .running,
            policy: .none,
            lastError: .init(kind: .policyInvalid, occurredAt: startDate),
            startedAt: startDate
        ),
        ProviderDiagnostics(state: .stopped, policy: .none, lastError: nil, startedAt: nil),
        ProviderDiagnostics(
            state: .stopped,
            policy: .none,
            lastError: .init(kind: .startFailed, occurredAt: startDate),
            startedAt: nil
        )
    ])
    func `A record survives a round trip through SchemaCodec`(record: ProviderDiagnostics) throws {
        let data = try SchemaCodec.encode(record)
        
        #expect(try SchemaCodec.decode(ProviderDiagnostics.self, from: data) == record)
    }
    
    @Test(arguments: [
        ProviderDiagnostics.ErrorKind.policyNotData,
        .policyInvalid,
        .policyReplayRefused,
        .startFailed
    ])
    func `Every error kind round trips`(kind: ProviderDiagnostics.ErrorKind) throws {
        let record = ProviderDiagnostics(
            state: .running,
            policy: .none,
            lastError: .init(kind: kind, occurredAt: startDate),
            startedAt: startDate
        )
        
        #expect(try SchemaCodec.decode(ProviderDiagnostics.self, from: SchemaCodec.encode(record)) == record)
    }
    
    @Test
    func `The record is written under its own schema kind and version`() throws {
        let data = try SchemaCodec.encode(ProviderDiagnostics(state: .stopped, policy: .none, lastError: nil, startedAt: nil))
        let text = String(decoding: data, as: UTF8.self)
        
        #expect(text.contains(#""schema":"wardaxis.provider-diagnostics""#))
        #expect(text.contains(#""schemaVersion":1"#))
    }
    
    @Test
    func `A date is rounded down to the second the codec accepts`() throws {
        let record = ProviderDiagnostics(
            state: .running,
            policy: .baseline,
            lastError: .init(kind: .policyNotData, occurredAt: Date(timeIntervalSince1970: 1_800_000_001.999)),
            startedAt: Date(timeIntervalSince1970: 1_800_000_000.75)
        )
        
        #expect(record.startedAt == startDate)
        #expect(record.lastError?.occurredAt == Date(timeIntervalSince1970: 1_800_000_001))
        #expect(try SchemaCodec.decode(ProviderDiagnostics.self, from: SchemaCodec.encode(record)) == record)
    }
    
    @Test
    func `The largest record stays well under the reply bound`() throws {
        let record = ProviderDiagnostics(
            state: .running,
            policy: .vendor(revision: Int64.max),
            lastError: .init(kind: .policyReplayRefused, occurredAt: startDate),
            startedAt: startDate
        )
        
        #expect(try SchemaCodec.encode(record).count < ProviderDiagnosticsChannel.maximumReplySize / 4)
    }
    
    @Test
    func `A well-formed running record decodes`() throws {
        let data = document(body: #"{"policy":"vendor","policyRevision":9,"startedAt":"\#(startText)","state":"running"}"#)
        
        let record = try SchemaCodec.decode(ProviderDiagnostics.self, from: data)
        
        #expect(record.state == .running)
        #expect(record.activePolicy == .vendor(revision: 9))
        #expect(record.startedAt == startDate)
        #expect(record.lastError == nil)
    }
    
    @Test
    func `The encoder refuses a combination that the decoder refuses`() {
        let stoppedWithBaseline = ProviderDiagnostics(state: .stopped, policy: .baseline, lastError: nil, startedAt: nil)
        let runningWithoutStart = ProviderDiagnostics(state: .running, policy: .baseline, lastError: nil, startedAt: nil)
        let revisionZero = ProviderDiagnostics(state: .running, policy: .vendor(revision: 0), lastError: nil, startedAt: startDate)
        
        for record in [stoppedWithBaseline, runningWithoutStart, revisionZero] {
            #expect(throws: SchemaError.self) { try SchemaCodec.encode(record) }
        }
    }
    
    // MARK: - Refusals
    
    @Test(arguments: refusedBodies)
    func `A forged or damaged body is refused`(case refused: RefusedBody) {
        #expect(refusal(of: document(body: refused.body)) == refused.error)
    }
    
    @Test
    func `Another schema kind is refused`() {
        let body = #"{"policy":"baseline","startedAt":"\#(startText)","state":"running"}"#
        
        for kind in SchemaKind.allCases where kind != .providerDiagnostics {
            #expect(refusal(of: document(schema: kind.rawValue, body: body)) == .wrongKind(expected: .providerDiagnostics))
        }
        #expect(refusal(of: document(schema: "wardaxis.unknown", body: body)) == .wrongKind(expected: .providerDiagnostics))
    }
    
    @Test(arguments: [0, 2, 99, -1])
    func `A schema version that this build does not read is refused`(version: Int) {
        let body = #"{"policy":"baseline","startedAt":"\#(startText)","state":"running"}"#
        
        #expect(refusal(of: document(version: version, body: body)) == .unsupportedVersion(version, supported: 1...1))
    }
    
    @Test
    func `An oversize document is refused before it is read`() {
        let data = Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize + 1)
        
        #expect(refusal(of: data) == .outOfBounds)
    }
    
    @Test
    func `A document padded past the bound is refused`() {
        let padding = String(repeating: " ", count: SchemaLimits.maximumDocumentSize)
        let valid = document(body: #"{"policy":"baseline","startedAt":"\#(startText)","state":"running"}"#)
        
        #expect(refusal(of: valid + Data(padding.utf8)) == .outOfBounds)
    }
    
    @Test
    func `A repeated key is refused, so the first value cannot hide the second`() {
        let data = document(body: #"{"policy":"baseline","startedAt":"\#(startText)","state":"running","state":"stopped"}"#)
        
        #expect(refusal(of: data) == .duplicateField)
    }
    
    @Test
    func `Nesting past the bound is refused`() {
        let depth = SchemaLimits.maximumNestingDepth + 4
        let nested = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
        
        #expect(refusal(of: document(body: nested)) == .outOfBounds)
    }
    
    @Test(arguments: ["", "not json", "[]", "null", "{}", #"{"schema":"wardaxis.provider-diagnostics"}"#])
    func `Empty and malformed input is refused`(text: String) {
        #expect(refusal(of: Data(text.utf8)) != nil)
    }
    
    @Test
    func `A plain JSON decoder cannot skip the codec`() {
        let body = Data(#"{"policy":"baseline","startedAt":"\#(startText)","state":"running"}"#.utf8)
        
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ProviderDiagnostics.self, from: body)
        }
    }
    
    @Test
    func `A stopped record can carry the error of an earlier run`() throws {
        let data = document(
            body: #"{"lastError":{"kind":"startFailed","occurredAt":"\#(startText)"},"policy":"none","state":"stopped"}"#
        )
        
        let record = try SchemaCodec.decode(ProviderDiagnostics.self, from: data)
        
        #expect(record.lastError == .init(kind: .startFailed, occurredAt: startDate))
        #expect(record.startedAt == nil)
    }
}
