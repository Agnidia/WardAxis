//
//  MockSafariRulesNotifier.swift
//
//  Created on 22.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Synchronization

/// Counts the check requests; never reaches Safari.
final class MockSafariRulesNotifier: SafariRulesNotifierProtocol, Sendable {
    private let count = Mutex(0)
    
    /// The number of calls to ``requestRulesCheck()``.
    var requestCount: Int {
        count.withLock { $0 }
    }
    
    func requestRulesCheck() async {
        count.withLock { $0 += 1 }
    }
}
#endif
