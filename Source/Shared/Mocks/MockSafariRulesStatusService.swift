//
//  MockSafariRulesStatusService.swift
//
//  Created on 23.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Synchronization

/// Answers with a set reading and counts the reads; never touches the disk.
final class MockSafariRulesStatusService: SafariRulesStatusServiceProtocol, Sendable {
    private struct State {
        var result: SafariRulesStatusReading
        var readCount = 0
        var isExtensionEnabled: Bool?
    }
    
    private let state: Mutex<State>
    
    init(result: SafariRulesStatusReading = .notReported, isExtensionEnabled: Bool? = nil) {
        state = Mutex(State(result: result, isExtensionEnabled: isExtensionEnabled))
    }
    
    /// What the next calls to ``read()`` return.
    var result: SafariRulesStatusReading {
        get { state.withLock { $0.result } }
        set { state.withLock { $0.result = newValue } }
    }
    
    /// What the next calls to ``isExtensionEnabled()`` return.
    var extensionEnabled: Bool? {
        get { state.withLock { $0.isExtensionEnabled } }
        set { state.withLock { $0.isExtensionEnabled = newValue } }
    }
    
    /// The number of calls to ``read()``.
    var readCount: Int {
        state.withLock { $0.readCount }
    }
    
    func read() async -> SafariRulesStatusReading {
        state.withLock { state in
            state.readCount += 1
            return state.result
        }
    }
    
    func isExtensionEnabled() async -> Bool? {
        extensionEnabled
    }
}
#endif
