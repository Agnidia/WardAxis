//
//  SafariRulesStatusService.swift
//
//  Created on 23.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisPolicy
import WardAxisTelemetry
#if os(macOS) || os(iOS)
import SafariServices
#endif

/// Reads the report from the App Group container, bounded and validated by
/// ``SafariRulesStatus/load(from:)``. tvOS has no Safari, so it has no report there.
///
/// Trust boundary: TB2. An unreachable container reads as unreadable, never as "no report".
struct SafariRulesStatusService: SafariRulesStatusServiceProtocol {
    private static let logger = Log(category: .filter)
    
    private let resolveContainer: @Sendable () -> URL?
    private let queryExtension: @Sendable () async throws -> Bool?
    
    init(containerURL: URL?) {
        self.init(resolveContainer: { containerURL })
    }
    
    /// Both closures run at each call, never at construction.
    init(
        resolveContainer: @escaping @Sendable () -> URL?,
        queryExtension: @escaping @Sendable () async throws -> Bool? = { nil }
    ) {
        self.resolveContainer = resolveContainer
        self.queryExtension = queryExtension
    }
    
    static func appGroup(in bundle: Bundle) -> SafariRulesStatusService {
        SafariRulesStatusService(
            resolveContainer: { URLFilterPolicyLocation.appGroupContainer(in: bundle) },
            queryExtension: {
                try await systemExtensionState(
                    of: SystemExtensionIdentifier.resolve(in: bundle, infoKey: SafariRulesNotifier.extensionInfoKey)
                )
            }
        )
    }
    
    func read() async -> SafariRulesStatusReading {
#if os(tvOS)
        .notReported
#else
        await Self.load(resolveContainer)
#endif
    }
    
    func isExtensionEnabled() async -> Bool? {
        do {
            return try await queryExtension()
        } catch {
            Self.logger.debug("Safari extension state not known: \(Log.safeName(of: error))", privacy: .public)
            return nil
        }
    }
    
    private static func systemExtensionState(of identifier: String) async throws -> Bool? {
#if os(macOS)
        try await SFSafariExtensionManager.stateOfSafariExtension(withIdentifier: identifier).isEnabled
#elseif os(iOS)
        if #available(iOS 26.2, *) {
            try await SFSafariExtensionManager.stateOfExtension(withIdentifier: identifier).isEnabled
        } else {
            nil
        }
#else
        nil
#endif
    }
    
    @concurrent
    private static func load(_ resolveContainer: @Sendable () -> URL?) async -> SafariRulesStatusReading {
        guard let container = resolveContainer() else {
            return .unreadable
        }
        return switch SafariRulesStatus.load(from: URLFilterPolicyLocation.safariStatusURL(inContainer: container)) {
        case .absent: .notReported
        case .unreadable: .unreadable
        case .status(let status): .reported(status)
        }
    }
}
