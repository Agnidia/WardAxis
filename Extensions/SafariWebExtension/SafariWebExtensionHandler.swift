//
//  SafariWebExtensionHandler.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SafariServices
import Synchronization
import WardAxisPolicy
import WardAxisTelemetry

/// The native handler of the Safari Web Extension: it gives the background script the block rules of
/// the saved policy and takes nothing from it (ADR 0042 D3, ADR 0043).
///
/// Trust boundary: TB6. Every message is untrusted, so only the exact request `{"request":"rules"}`
/// is answered and anything else is cancelled. The policy crosses TB2, so ``SafariRulesReply`` weighs
/// it against the extension's private record of the accepted one: an older or deleted document lifts
/// no block. The log holds fixed reasons and counts, never a host or a document byte.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    /// Safari profiles can ask at the same time, and each reply reads and replaces the accepted record.
    /// It covers this process only. Should a second host run its own, the next check repairs the record.
    private static let recordLock = Mutex<Void>(())
    
    /// The fault last logged at `error`. The script asks every minute, so a lasting one is written once.
    private static let lastFault = Mutex<String?>(nil)
    
    func beginRequest(with context: NSExtensionContext) {
        // On whatever the build's logging preset sets, so a refused policy is written.
        Log.enable(.filter)
        let log = Log(category: .filter)
        guard Self.isRulesRequest(context.inputItems) else {
            log.error("Safari request refused", privacy: .public)
            context.cancelRequest(withError: CocoaError(.featureUnsupported))
            return
        }
        let reply = Self.recordLock.withLock { _ in SafariRulesReply.current(for: .main) }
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
    
    /// The script asks every minute, so only a change is written above `debug`.
    private static func record(_ reply: SafariRulesReply, log: Log) {
        switch reply {
        case .rules(let compiled, .document(let isNew, let fault)):
            report(fault: fault.map { "accepted policy record: \($0.logDescription)" }, log: log)
            if isNew {
                log.info("Safari rules built: \(counts(of: compiled))", privacy: .public)
            } else {
                log.debug("Safari rules built: \(counts(of: compiled))", privacy: .public)
            }
        case .rules(let compiled, .acceptedCopy(let refusal)):
            report(fault: "serve the accepted copy: \(refusal.logDescription), \(counts(of: compiled))", log: log)
        case .withdrawn:
            report(fault: nil, log: log)
            log.debug("Safari rules withdrawn", privacy: .public)
        case .unchanged(.noPolicyFile):
            report(fault: nil, log: log)
            log.debug("Safari rules unchanged: \(SafariRulesReply.Reason.noPolicyFile.logDescription)", privacy: .public)
        case .unchanged(let reason):
            report(fault: "unchanged: \(reason.logDescription)", log: log)
        }
    }
    
    /// `fault` is fixed text and counts. `nil` ends the last one, so the same fault is written again when
    /// it returns.
    private static func report(fault: String?, log: Log) {
        let isNew = lastFault.withLock { last in
            defer { last = fault }
            return last != fault
        }
        guard let fault else { return }
        if isNew {
            log.error("Safari rules \(fault)", privacy: .public)
        } else {
            log.debug("Safari rules \(fault)", privacy: .public)
        }
    }
    
    private static func counts(of compiled: SafariBlockingRules) -> String {
        let counts = "\(compiled.rules.count) rules, \(compiled.skippedRuleCount) policy rules without a host"
        return compiled.defaultDenyNotExpressible ? counts + ", default deny not expressed" : counts
    }
}
