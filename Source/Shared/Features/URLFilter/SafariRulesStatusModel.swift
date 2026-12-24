//
//  SafariRulesStatusModel.swift
//
//  Created on 23.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SwiftUI
import WardAxisPolicy

/// Shows what the Safari extension last reported about its block rules (ADR 0044).
///
/// Trust boundary: TB2. Any App Group member can write the report, so it is only shown: no action or
/// decision follows from it. The screen shows a revision, a count, fixed texts and times, never a host.
@Observable @MainActor
final class SafariRulesStatusModel {
    enum DisplayState: Equatable {
        case serving
        case withdrawn
        case noPolicy
        case kept
        case notReported
        case unreadable
    }
    
    static let defaultInterval: Duration = .seconds(30)
    
    /// `nil` before the first read.
    private(set) var reading: SafariRulesStatusReading?
    
    /// Only a clear "off" from the system. An unknown state shows no warning.
    private(set) var isExtensionOff = false
    
    private let service: any SafariRulesStatusServiceProtocol
    private let interval: Duration
    
    init(service: any SafariRulesStatusServiceProtocol, interval: Duration = SafariRulesStatusModel.defaultInterval) {
        self.service = service
        self.interval = interval
    }
    
    // MARK: - State
    
    /// `nil` before the first read.
    var state: DisplayState? {
        switch reading {
        case nil: nil
        case .notReported: .notReported
        case .unreadable: .unreadable
        case .reported(let status):
            switch status.state {
            case .serving: .serving
            case .withdrawn: .withdrawn
            case .noPolicy: .noPolicy
            case .kept: .kept
            }
        }
    }
    
    var stateText: LocalizedStringKey? {
        state.map(L.URLFilter.safariState)
    }
    
    /// Set only while the extension serves a policy, as is ``ruleCount``.
    var revision: Int64? {
        report?.revision
    }
    
    var ruleCount: Int? {
        report?.ruleCount
    }
    
    var installation: SafariRulesStatus.Installation? {
        report?.installation
    }
    
    var installationText: LocalizedStringKey? {
        installation.map { L.URLFilter.safariInstallation($0, isWithdrawn: state == .withdrawn) }
    }
    
    var issue: SafariRulesStatus.Issue? {
        report?.issue
    }
    
    var issueText: LocalizedStringKey? {
        issue.map(L.URLFilter.safariIssue)
    }
    
    /// When the state with the issue began; `nil` without an issue.
    var issueSince: Date? {
        issue == nil ? nil : report?.since
    }
    
    /// Always shown with a report: a turned-off extension leaves its last one behind.
    var checkedAt: Date? {
        report?.checkedAt
    }
    
    private var report: SafariRulesStatus? {
        if case .reported(let status) = reading {
            status
        } else {
            nil
        }
    }
    
    // MARK: - Actions
    
    func refresh() async {
        reading = await service.read()
    }
    
    func refreshExtensionState() async {
        isExtensionOff = await service.isExtensionEnabled() == false
    }
    
    /// Reads at once and then once per interval, until the calling task is cancelled.
    func monitor() async {
        await repeatedly { await refresh() }
    }
    
    /// Apart from ``monitor()``, so a system call that hangs cannot hold back the report.
    func monitorExtensionState() async {
        await repeatedly { await refreshExtensionState() }
    }
    
    private func repeatedly(_ action: () async -> Void) async {
        while !Task.isCancelled {
            await action()
            try? await Task.sleep(for: interval)
        }
    }
}
