//
//  ConsentGateModel.swift
//
//  Created on 16.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisTelemetry

/// The one place that decides whether a protection may be turned on (ADR 0041 D3).
///
/// Contract: ``perform(_:)`` runs its action only when the store holds consent for ``component``, or
/// after ``accept()`` has recorded it. Declining, or a record that could not be saved, runs nothing.
/// Turning a protection off never goes through the gate.
@Observable @MainActor
final class ConsentGateModel {
    let component: ConsentComponent
    
    /// Drives the consent sheet; setting it to `false` is a decline.
    var isPresented: Bool {
        get { presented }
        set {
            if !newValue {
                decline()
            }
        }
    }
    
    /// The last answer the store gave; `nil` until ``refresh()`` or ``perform(_:)`` asked it.
    private(set) var hasConsent: Bool?
    
    /// The choice could not be saved, so nothing was turned on; the sheet stays open to try again.
    private(set) var recordFailed = false
    
    private(set) var isRecording = false
    
    private var presented = false
    private var pendingAction: (@MainActor () async -> Void)?
    private let consent: any ConsentServiceProtocol
    private static let logger = Log(category: .ui)
    
    init(component: ConsentComponent, consent: any ConsentServiceProtocol) {
        self.component = component
        self.consent = consent
    }
    
    func refresh() async {
        hasConsent = await consent.hasConsent(for: component)
    }
    
    /// Re-reads the store on every change to any component's consent, until the calling task is cancelled.
    /// Subscribes before it reads, so a change between a caller's first read and this call is not missed.
    func monitorChanges() async {
        let changes = await consent.changes()
        await refresh()
        for await _ in changes {
            await refresh()
        }
    }
    
    /// `true` when a protection is on and the store holds no consent for it: the tab shows the review.
    func needsReview(whileOn isOn: Bool) -> Bool {
        isOn && hasConsent == false
    }
    
    /// Runs `action` at once when consent exists; otherwise shows the consent screen and keeps `action`
    /// for ``accept()``. The store is asked each time, so a withdrawal elsewhere takes effect here.
    func perform(_ action: @escaping @MainActor () async -> Void) async {
        let granted = await consent.hasConsent(for: component)
        hasConsent = granted
        if granted {
            await action()
        } else {
            pendingAction = action
            show()
        }
    }
    
    /// Shows the consent screen with nothing to run after it: the protection is already on.
    func review() {
        pendingAction = nil
        show()
    }
    
    func accept() async {
        guard presented, !isRecording else {
            return
        }
        isRecording = true
        do {
            try await consent.grant(component)
        } catch {
            isRecording = false
            Self.logger.error("Consent not recorded: \(error.logName)", privacy: .public)
            recordFailed = true
            return
        }
        // Once saved, the user's Allow wins: Not Now no longer cancels the action that follows.
        isRecording = false
        hasConsent = true
        presented = false
        recordFailed = false
        let action = pendingAction
        pendingAction = nil
        await action?()
    }
    
    /// Ignored while a save is in flight: the record may already be written, and then Allow wins.
    func decline() {
        guard !isRecording else {
            return
        }
        pendingAction = nil
        presented = false
        recordFailed = false
    }
    
    private func show() {
        recordFailed = false
        presented = true
    }
}
