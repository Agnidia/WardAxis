//
//  SafariWebExtensionHandler.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SafariServices
import WardAxisPolicy
import WardAxisTelemetry

/// The native handler of the Safari Web Extension: it gives the background script the block rules of
/// the saved policy and takes nothing from it (ADR 0042 D3).
///
/// Trust boundary: TB6. Every message is untrusted, so only the exact request `{"request":"rules"}`
/// is answered and anything else is cancelled. The policy file crosses TB2 and is read through
/// ``URLFilterPolicyReader``. The log holds fixed reasons and counts, never a host or a document byte.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        // On whatever the build's logging preset sets, so a refused policy is written.
        Log.enable(.filter)
        let log = Log(category: .filter)
        guard Self.isRulesRequest(context.inputItems) else {
            log.error("Safari request refused", privacy: .public)
            context.cancelRequest(withError: CocoaError(.featureUnsupported))
            return
        }
        let reply = SafariRulesReply(URLFilterPolicyReader.readAppGroup(of: .main))
        Self.record(reply, log: log)
        do {
            let response = NSExtensionItem()
            response.userInfo = try [SFExtensionMessageKey: reply.jsonString()]
            context.completeRequest(returningItems: [response], completionHandler: nil)
        } catch {
            log.error("Safari reply not encoded: \(Log.safeName(of: error))", privacy: .public)
            context.cancelRequest(withError: CocoaError(.coderInvalidValue))
        }
    }
    
    private static func isRulesRequest(_ items: [Any]) -> Bool {
        guard items.count == 1, let item = items.first as? NSExtensionItem else {
            return false
        }
        return SafariRulesRequest.matches(item.userInfo?[SFExtensionMessageKey])
    }
    
    private static func record(_ reply: SafariRulesReply, log: Log) {
        switch reply {
        case .rules(let compiled):
            log.info("Safari rules built: \(compiled.rules.count) rules, \(compiled.skippedRuleCount) policy rules without a host", privacy: .public)
            if compiled.defaultDenyNotExpressible {
                log.info("Safari rules do not express the default deny", privacy: .public)
            }
        case .unchanged(.noPolicyFile):
            log.info("Safari rules unchanged: \(SafariRulesReply.Reason.noPolicyFile.logDescription)", privacy: .public)
        case .unchanged(let reason):
            log.error("Safari rules unchanged: \(reason.logDescription)", privacy: .public)
        }
    }
}
