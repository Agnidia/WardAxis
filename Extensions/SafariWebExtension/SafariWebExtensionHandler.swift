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
/// the saved policy and takes its install report (ADR 0042 D3, ADR 0043, ADR 0044).
///
/// Trust boundary: TB6. Every message is untrusted, so only the two exact messages of
/// ``SafariRulesRequest`` are taken and anything else is cancelled. A report changes only the status
/// file, never the policy, the record or the rules. The policy crosses TB2, so ``SafariRulesReply``
/// weighs it against the extension's private record of the accepted one: an older or deleted document
/// lifts no block. The status file is for display, and a failed write never changes a reply. The log
/// holds fixed reasons and counts, never a host or a document byte.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    /// Safari profiles can ask at the same time, and each message reads and replaces the accepted record
    /// or the status file. It covers this process only. Should a second host run its own, the next check repairs the record.
    private static let recordLock = Mutex<Void>(())
    
    /// The fault last logged at `error`. The script asks every minute, so a lasting one is written once.
    private static let lastFault = Mutex<String?>(nil)
    
    /// Apart from ``lastFault``, which each rules request would reset.
    private static let lastInstallFault = Mutex<String?>(nil)
    private static let lastStatusFault = Mutex<String?>(nil)
    
    func beginRequest(with context: NSExtensionContext) {
        // On whatever the build's logging preset sets, so a refused policy is written.
        Log.enable(.filter)
        let log = Log(category: .filter)
        guard let request = Self.request(in: context.inputItems) else {
            log.error("Safari request refused", privacy: .public)
            context.cancelRequest(withError: CocoaError(.featureUnsupported))
            return
        }
        switch request {
        case .rules:
            Self.answerRules(context, log: log)
        case .report(let installation, let policy):
            Self.recordReport(installation, of: policy, log: log)
            Self.complete(context, with: SafariRulesRequest.reportAcknowledgement)
        }
    }
    
    private static func request(in items: [Any]) -> SafariRulesRequest? {
        guard items.count == 1, let item = items.first as? NSExtensionItem else {
            return nil
        }
        return SafariRulesRequest(message: item.userInfo?[SFExtensionMessageKey])
    }
    
    private static func answerRules(_ context: NSExtensionContext, log: Log) {
        let reply = recordLock.withLock { _ in
            let reply = SafariRulesReply.current(for: .main)
            updateStatus(log: log) { SafariRulesStatus(reply: reply, previous: $0, now: Date()) }
            return reply
        }
        record(reply, log: log)
        do {
            try complete(context, with: reply.jsonString())
        } catch {
            log.error("Safari reply not encoded: \(Log.safeName(of: error))", privacy: .public)
            context.cancelRequest(withError: CocoaError(.coderInvalidValue))
        }
    }
    
    private static func complete(_ context: NSExtensionContext, with json: String) {
        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: json]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }
    
    /// The log follows the script's report, not the status file, which any App Group member can write.
    private static func recordReport(_ installation: SafariRulesStatus.Installation, of policy: SafariServedPolicy, log: Log) {
        recordLock.withLock { _ in
            updateStatus(log: log) { $0?.recording(installation, of: policy) }
        }
        let isInstalled = installation == .installed
        write(fault: isInstalled ? nil : "Safari install check failed", in: lastInstallFault, to: log)
        if isInstalled {
            log.debug("Safari install check passed", privacy: .public)
        }
    }
    
    /// The caller holds ``recordLock``. Without a container there is nowhere to report to, and the reply
    /// already says so.
    private static func updateStatus(log: Log, _ change: (SafariRulesStatus?) -> SafariRulesStatus?) {
        guard let container = URLFilterPolicyLocation.appGroupContainer(in: .main) else {
            return
        }
        do {
            // A call with nothing to write proves no recovery, so it does not end the last fault.
            if try SafariRulesStatus.update(at: URLFilterPolicyLocation.safariStatusURL(inContainer: container), change) {
                write(fault: nil, in: lastStatusFault, to: log)
            }
        } catch {
            write(fault: "Safari status not stored: \(Log.safeName(of: error))", in: lastStatusFault, to: log)
        }
    }
    
    /// `fault` is fixed text and counts, written at `error` only when it is new in `slot`. `nil` ends the
    /// last one, so the same fault counts as new when it returns.
    private static func write(fault: String?, in slot: borrowing Mutex<String?>, to log: Log) {
        let isNew = slot.withLock { last in
            defer { last = fault }
            return last != fault
        }
        guard let fault else { return }
        if isNew {
            log.error("\(fault)", privacy: .public)
        } else {
            log.debug("\(fault)", privacy: .public)
        }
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
    
    private static func report(fault: String?, log: Log) {
        write(fault: fault.map { "Safari rules \($0)" }, in: lastFault, to: log)
    }
    
    private static func counts(of compiled: SafariBlockingRules) -> String {
        let counts = "\(compiled.rules.count) rules, \(compiled.skippedRuleCount) policy rules without a host"
        return compiled.defaultDenyNotExpressible ? counts + ", default deny not expressed" : counts
    }
}
