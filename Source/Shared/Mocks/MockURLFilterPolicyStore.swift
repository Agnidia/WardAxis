//
//  MockURLFilterPolicyStore.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Foundation
import Synchronization

/// An ordered record of the store and manager calls of one test, so a test can pin that the
/// document is stored before the cache is reset.
final class MockURLFilterEventLog: Sendable {
    private let recorded = Mutex<[String]>([])
    
    var events: [String] {
        recorded.withLock { $0 }
    }
    
    func record(_ event: String) {
        recorded.withLock { $0.append(event) }
    }
}

/// Keeps the stored document and the withdrawal marker in memory; never touches the disk.
final class MockURLFilterPolicyStore: URLFilterPolicyStoreProtocol, Sendable {
    private struct State {
        var stored: Data?
        var isWithdrawn = false
        var writes: [Data] = []
        var removeCount = 0
        var error: URLFilterPolicyStoreError?
    }
    
    private let log: MockURLFilterEventLog?
    private let state: Mutex<State>
    
    init(log: MockURLFilterEventLog? = nil, stored: Data? = nil, error: URLFilterPolicyStoreError? = nil) {
        self.log = log
        state = Mutex(State(stored: stored, error: error))
    }
    
    /// What the extension would read.
    var stored: Data? {
        state.withLock { $0.stored }
    }
    
    /// `true` after a removal, until the next write.
    var isWithdrawn: Bool {
        state.withLock { $0.isWithdrawn }
    }
    
    /// Each document handed to ``write(_:)``, in order.
    var writes: [Data] {
        state.withLock { $0.writes }
    }
    
    /// The number of calls to ``remove()``.
    var removeCount: Int {
        state.withLock { $0.removeCount }
    }
    
    /// Thrown by the next calls instead of acting.
    var error: URLFilterPolicyStoreError? {
        get { state.withLock { $0.error } }
        set { state.withLock { $0.error = newValue } }
    }
    
    @discardableResult
    func write(_ document: Data) throws(URLFilterPolicyStoreError) -> Bool {
        log?.record("store.write")
        let result: Result<Bool, URLFilterPolicyStoreError> = state.withLock { state in
            state.writes.append(document)
            if let error = state.error {
                return .failure(error)
            }
            let changed = state.stored != document
            state.stored = document
            state.isWithdrawn = false
            return .success(changed)
        }
        return try result.get()
    }
    
    @discardableResult
    func remove() throws(URLFilterPolicyStoreError) -> Bool {
        log?.record("store.remove")
        let result: Result<Bool, URLFilterPolicyStoreError> = state.withLock { state in
            state.removeCount += 1
            if let error = state.error {
                return .failure(error)
            }
            let removed = state.stored != nil
            state.stored = nil
            state.isWithdrawn = true
            return .success(removed)
        }
        return try result.get()
    }
}
#endif
