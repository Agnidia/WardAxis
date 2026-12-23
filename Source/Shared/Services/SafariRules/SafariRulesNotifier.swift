//
//  SafariRulesNotifier.swift
//
//  Created on 22.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisTelemetry
#if os(macOS)
import AppKit
import SafariServices
#endif

/// Sends the check request to the Safari extension. Does nothing off macOS, where an app has no way to
/// message its extension.
struct SafariRulesNotifier: SafariRulesNotifierProtocol {
    /// Info.plist key that the build fills from `SAFARI_EXTENSION_BUNDLE_ID`.
    static let extensionInfoKey = "WASafariExtensionBundleIdentifier"
    static let messageName = "checkRules"
    
    private static let logger = Log(category: .filter)
    
    private let bundle: Bundle
    private let isSafariRunning: @Sendable () -> Bool
    private let dispatch: @Sendable (_ messageName: String, _ extensionIdentifier: String) async throws -> Void
    
    init(
        bundle: Bundle,
        isSafariRunning: @escaping @Sendable () -> Bool = { SafariRulesNotifier.isSystemSafariRunning() },
        dispatch: @escaping @Sendable (String, String) async throws -> Void = { try await SafariRulesNotifier.dispatchToSafari($0, $1) }
    ) {
        self.bundle = bundle
        self.isSafariRunning = isSafariRunning
        self.dispatch = dispatch
    }
    
    func requestRulesCheck() async {
#if os(macOS)
        // The system launches Safari to deliver a message, so none is sent while it is closed. A Safari
        // that quits between this check and the send is launched again.
        guard isSafariRunning() else { return }
        do {
            let identifier = try SystemExtensionIdentifier.resolve(in: bundle, infoKey: Self.extensionInfoKey)
            try await dispatch(Self.messageName, identifier)
        } catch {
            Self.logger.warning("Safari rules check not requested: \(Log.safeName(of: error))", privacy: .public)
        }
#endif
    }
    
    static func isSystemSafariRunning() -> Bool {
#if os(macOS)
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty
#else
        false
#endif
    }
    
    static func dispatchToSafari(_ messageName: String, _ extensionIdentifier: String) async throws {
#if os(macOS)
        try await SFSafariApplication.dispatchMessage(withName: messageName, toExtensionWithIdentifier: extensionIdentifier, userInfo: nil)
#endif
    }
}
