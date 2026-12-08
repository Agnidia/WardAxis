//
//  ProviderDiagnosticsRecorderTests.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import Testing
import WardAxisCore
import WardAxisPolicy
import WardAxisPolicyTestSupport
@testable import WardAxisFilter

/// A clock that only the test moves, so no test sleeps or reads the wall clock.
final class DiagnosticsTestClock: Sendable {
    static let origin = Date(timeIntervalSince1970: 1_800_000_000)
    
    private let now = Mutex(DiagnosticsTestClock.origin)
    
    var current: Date {
        now.withLock { $0 }
    }
    
    func set(_ date: Date) {
        now.withLock { $0 = date }
    }
    
    func advance(by seconds: TimeInterval) {
        now.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

private func makeRecorder(_ clock: DiagnosticsTestClock) -> ProviderDiagnosticsRecorder {
    ProviderDiagnosticsRecorder(clock: { clock.current })
}

private func snapshot(of policy: SecurityPolicy) throws -> PolicySnapshot {
    try PolicySnapshot(compiling: policy)
}

private func vendorSnapshot(revision: Int64 = 5) throws -> PolicySnapshot {
    try snapshot(of: SecurityPolicy.denyingCurl(.enforce, revision: revision))
}

private func baselineSnapshot() throws -> PolicySnapshot {
    try snapshot(of: ProviderPolicyLoader.baseline)
}

@Suite("Provider diagnostics recorder")
struct ProviderDiagnosticsRecorderTests {
    private let clock = DiagnosticsTestClock()
    
    // MARK: - Start
    
    @Test
    func `A recorder that never ran reports a stopped provider`() {
        let recorder = makeRecorder(clock)
        
        #expect(recorder.diagnostics == ProviderDiagnostics(state: .stopped, policy: .none, lastError: nil, startedAt: nil))
    }
    
    @Test
    func `A start on a vendor policy reports running with its revision`() throws {
        let recorder = makeRecorder(clock)
        
        try recorder.recordStart(.saved(identifier: "test-app-deny", revision: 5), snapshot: vendorSnapshot(revision: 5))
        
        #expect(recorder.diagnostics == ProviderDiagnostics(
            state: .running,
            policy: .vendor(revision: 5),
            lastError: nil,
            startedAt: clock.current
        ))
    }
    
    @Test
    func `A start on the baseline reports the baseline and no error`() throws {
        let recorder = makeRecorder(clock)
        
        try recorder.recordStart(.baseline, snapshot: baselineSnapshot())
        
        #expect(recorder.diagnostics.activePolicy == .baseline)
        #expect(recorder.diagnostics.policyRevision == nil)
        #expect(recorder.diagnostics.lastError == nil)
    }
    
    @Test
    func `A start whose policy is not data reports no policy and an error`() {
        let recorder = makeRecorder(clock)
        
        recorder.recordStart(.refused(.notData), snapshot: nil)
        
        let record = recorder.diagnostics
        #expect(record.state == .running)
        #expect(record.activePolicy == .none)
        #expect(record.lastError == .init(kind: .policyNotData, occurredAt: clock.current))
    }
    
    @Test
    func `A start whose policy is invalid reports no policy and an error`() {
        let recorder = makeRecorder(clock)
        
        recorder.recordStart(.refused(.invalid(.invalid(.malformed))), snapshot: nil)
        
        let record = recorder.diagnostics
        #expect(record.state == .running)
        #expect(record.activePolicy == .none)
        #expect(record.lastError?.kind == .policyInvalid)
    }
    
    @Test
    func `A start that kept an active snapshot records no error`() throws {
        let recorder = makeRecorder(clock)
        
        try recorder.recordStart(.unchanged(.stale(activeRevision: 1, offeredRevision: 1)), snapshot: baselineSnapshot())
        
        #expect(recorder.diagnostics.lastError == nil)
        #expect(recorder.diagnostics.activePolicy == .baseline)
    }
    
    @Test
    func `The start time is the clock at the start, not at the read`() {
        let recorder = makeRecorder(clock)
        recorder.recordStart(.baseline, snapshot: nil)
        
        clock.advance(by: 3600)
        
        #expect(recorder.diagnostics.startedAt == DiagnosticsTestClock.origin)
    }
    
    // MARK: - Update
    
    @Test
    func `A newer vendor policy replaces the revision and records no error`() throws {
        let recorder = makeRecorder(clock)
        try recorder.recordStart(.baseline, snapshot: baselineSnapshot())
        
        try recorder.recordUpdate(.saved(identifier: "test-app-deny", revision: 6), snapshot: vendorSnapshot(revision: 6))
        
        #expect(recorder.diagnostics.activePolicy == .vendor(revision: 6))
        #expect(recorder.diagnostics.lastError == nil)
        #expect(recorder.diagnostics.state == .running)
    }
    
    @Test
    func `A refused replay keeps the old revision and records the error`() throws {
        let recorder = makeRecorder(clock)
        try recorder.recordStart(.saved(identifier: "test-app-deny", revision: 5), snapshot: vendorSnapshot(revision: 5))
        clock.advance(by: 30)
        
        try recorder.recordUpdate(.replayRefused(activeRevision: 5, offeredRevision: 4), snapshot: vendorSnapshot(revision: 5))
        
        let record = recorder.diagnostics
        #expect(record.activePolicy == .vendor(revision: 5))
        #expect(record.lastError == .init(kind: .policyReplayRefused, occurredAt: clock.current))
        #expect(record.startedAt == DiagnosticsTestClock.origin)
    }
    
    @Test
    func `A refused update reports no policy because the filter denies every flow`() throws {
        let recorder = makeRecorder(clock)
        try recorder.recordStart(.saved(identifier: "test-app-deny", revision: 5), snapshot: vendorSnapshot())
        
        recorder.recordUpdate(.refused(.notData), snapshot: nil)
        
        #expect(recorder.diagnostics.activePolicy == .none)
        #expect(recorder.diagnostics.state == .running)
        #expect(recorder.diagnostics.lastError?.kind == .policyNotData)
    }
    
    @Test
    func `An invalid update is told apart from one that is not data`() {
        let recorder = makeRecorder(clock)
        recorder.recordStart(.baseline, snapshot: nil)
        
        recorder.recordUpdate(.refused(.invalid(.invalid(.outOfBounds))), snapshot: nil)
        
        #expect(recorder.diagnostics.lastError?.kind == .policyInvalid)
    }
    
    @Test
    func `A reset to the baseline records no error and keeps the earlier one`() throws {
        let recorder = makeRecorder(clock)
        recorder.recordStart(.refused(.notData), snapshot: nil)
        let earlier = recorder.diagnostics.lastError
        clock.advance(by: 60)
        
        try recorder.recordUpdate(.resetToBaseline, snapshot: baselineSnapshot())
        
        #expect(recorder.diagnostics.activePolicy == .baseline)
        #expect(recorder.diagnostics.lastError == earlier)
    }
    
    @Test
    func `An unchanged update records no error and does not move the error date`() throws {
        let recorder = makeRecorder(clock)
        try recorder.recordStart(.saved(identifier: "test-app-deny", revision: 5), snapshot: vendorSnapshot())
        try recorder.recordUpdate(.replayRefused(activeRevision: 5, offeredRevision: 3), snapshot: vendorSnapshot())
        let before = recorder.diagnostics
        clock.advance(by: 120)
        
        try recorder.recordUpdate(.unchanged, snapshot: vendorSnapshot())
        
        #expect(recorder.diagnostics == before)
    }
    
    @Test
    func `A later error replaces the earlier one`() {
        let recorder = makeRecorder(clock)
        recorder.recordStart(.refused(.notData), snapshot: nil)
        clock.advance(by: 10)
        
        recorder.recordUpdate(.refused(.invalid(.invalid(.malformed))), snapshot: nil)
        
        #expect(recorder.diagnostics.lastError == .init(kind: .policyInvalid, occurredAt: clock.current))
    }
    
    // MARK: - Stop
    
    @Test
    func `A stop reports a stopped provider with no policy and no start time`() throws {
        let recorder = makeRecorder(clock)
        try recorder.recordStart(.saved(identifier: "test-app-deny", revision: 5), snapshot: vendorSnapshot())
        
        recorder.recordStop()
        
        #expect(recorder.diagnostics == ProviderDiagnostics(state: .stopped, policy: .none, lastError: nil, startedAt: nil))
    }
    
    @Test
    func `A stop keeps the last error, so a stop does not explain a failure away`() {
        let recorder = makeRecorder(clock)
        recorder.recordStart(.refused(.notData), snapshot: nil)
        let error = recorder.diagnostics.lastError
        clock.advance(by: 5)
        
        recorder.recordStop()
        
        #expect(recorder.diagnostics.state == .stopped)
        #expect(recorder.diagnostics.lastError == error)
    }
    
    @Test
    func `A start failure stops the provider and keeps the error`() throws {
        let recorder = makeRecorder(clock)
        try recorder.recordStart(.baseline, snapshot: baselineSnapshot())
        clock.advance(by: 2)
        
        recorder.recordStartFailure()
        
        #expect(recorder.diagnostics == ProviderDiagnostics(
            state: .stopped,
            policy: .none,
            lastError: .init(kind: .startFailed, occurredAt: clock.current),
            startedAt: nil
        ))
    }
    
    @Test
    func `A restart after a stop gets a new start time`() {
        let recorder = makeRecorder(clock)
        recorder.recordStart(.baseline, snapshot: nil)
        recorder.recordStop()
        clock.advance(by: 90)
        
        recorder.recordStart(.baseline, snapshot: nil)
        
        #expect(recorder.diagnostics.startedAt == clock.current)
        #expect(recorder.diagnostics.state == .running)
    }
    
    @Test
    func `An update while stopped changes nothing, so the record still encodes`() throws {
        let recorder = makeRecorder(clock)
        
        try recorder.recordUpdate(.saved(identifier: "late", revision: 9), snapshot: vendorSnapshot(revision: 9))
        recorder.recordUpdate(.refused(.notData), snapshot: nil)
        
        #expect(recorder.diagnostics == ProviderDiagnostics(state: .stopped, policy: .none, lastError: nil, startedAt: nil))
        #expect(try SchemaCodec.encode(recorder.diagnostics).isEmpty == false)
    }
    
    // MARK: - Shape of every state
    
    @Test
    func `Every state a recorder reaches passes the schema rules`() throws {
        let recorder = makeRecorder(clock)
        let steps: [@Sendable (ProviderDiagnosticsRecorder) throws -> Void] = [
            { _ in },
            { try $0.recordStart(.baseline, snapshot: baselineSnapshot()) },
            { try $0.recordUpdate(.saved(identifier: "a", revision: 4), snapshot: vendorSnapshot(revision: 4)) },
            { try $0.recordUpdate(.replayRefused(activeRevision: 4, offeredRevision: 2), snapshot: vendorSnapshot(revision: 4)) },
            { $0.recordUpdate(.refused(.notData), snapshot: nil) },
            { try $0.recordUpdate(.resetToBaseline, snapshot: baselineSnapshot()) },
            { $0.recordStop() },
            { $0.recordStart(.refused(.invalid(.invalid(.malformed))), snapshot: nil) },
            { $0.recordStartFailure() }
        ]
        
        for step in steps {
            try step(recorder)
            let data = try SchemaCodec.encode(recorder.diagnostics)
            #expect(try SchemaCodec.decode(ProviderDiagnostics.self, from: data) == recorder.diagnostics)
        }
    }
    
    @Test
    func `A fractional clock is rounded down so the record always encodes`() throws {
        clock.set(Date(timeIntervalSince1970: 1_800_000_000.987))
        let recorder = makeRecorder(clock)
        
        recorder.recordStart(.refused(.notData), snapshot: nil)
        
        let record = recorder.diagnostics
        #expect(record.startedAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(record.lastError?.occurredAt == Date(timeIntervalSince1970: 1_800_000_000))
        _ = try SchemaCodec.encode(record)
    }
    
    @Test
    func `A snapshot with the baseline identifier and revision reads as the baseline`() throws {
        #expect(try ProviderDiagnostics.ActivePolicy(snapshot: baselineSnapshot()) == .baseline)
        #expect(ProviderDiagnostics.ActivePolicy(snapshot: nil) == .none)
        #expect(try ProviderDiagnostics.ActivePolicy(snapshot: vendorSnapshot(revision: 9)) == .vendor(revision: 9))
    }
    
    @Test
    func `A vendor policy at the baseline revision still reads as a vendor policy`() throws {
        let vendorAtRevisionOne = try snapshot(of: SecurityPolicy.denyingCurl(.enforce, revision: 1))
        
        #expect(ProviderDiagnostics.ActivePolicy(snapshot: vendorAtRevisionOne) == .vendor(revision: 1))
    }
    
    @Test
    func `Concurrent writes and reads always see a consistent record`() async throws {
        let recorder = makeRecorder(clock)
        let vendor = try vendorSnapshot(revision: 5)
        let baseline = try baselineSnapshot()
        recorder.recordStart(.baseline, snapshot: baseline)
        
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for _ in 0..<500 {
                    recorder.recordUpdate(.saved(identifier: "a", revision: 5), snapshot: vendor)
                    recorder.recordUpdate(.refused(.notData), snapshot: nil)
                    recorder.recordUpdate(.resetToBaseline, snapshot: baseline)
                }
            }
            for _ in 0..<4 {
                group.addTask {
                    for _ in 0..<500 {
                        let record = recorder.diagnostics
                        #expect(Self.isConsistent(record))
                        #expect(record.state == .running)
                    }
                }
            }
        }
    }
    
    private static func isConsistent(_ record: ProviderDiagnostics) -> Bool {
        do {
            try record.validate()
            return true
        } catch {
            return false
        }
    }
}
