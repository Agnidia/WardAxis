//
//  MockProviderDiagnosticsService.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Foundation
import WardAxisFilter

/// Answers with a scripted record or error; never opens a connection.
final class MockProviderDiagnosticsService: ProviderDiagnosticsServiceProtocol, @unchecked Sendable {
    /// A healthy provider that runs the audit baseline.
    static let healthy = ProviderDiagnostics(
        state: .running,
        policy: .baseline,
        lastError: nil,
        startedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
    
    private let lock = NSLock()
    private var _result: Result<ProviderDiagnostics, ProviderDiagnosticsError>
    private var _fetchCount = 0
    
    init(result: Result<ProviderDiagnostics, ProviderDiagnosticsError> = .success(MockProviderDiagnosticsService.healthy)) {
        _result = result
    }
    
    var fetchCount: Int {
        lock.withLock { _fetchCount }
    }
    
    /// What ``fetch()`` answers from now on.
    func setResult(_ result: Result<ProviderDiagnostics, ProviderDiagnosticsError>) {
        lock.withLock { _result = result }
    }
    
    func fetch() async throws(ProviderDiagnosticsError) -> ProviderDiagnostics {
        let result = lock.withLock {
            _fetchCount += 1
            return _result
        }
        return try result.get()
    }
}
#endif
