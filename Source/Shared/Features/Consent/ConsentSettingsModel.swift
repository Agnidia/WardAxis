//
//  ConsentSettingsModel.swift
//
//  Created on 17.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Observation
import WardAxisTelemetry

/// Drives the consent list in Settings: which protections hold consent, and their withdrawal (ADR 0041 D5).
///
/// Trust boundary: the user to every protection of the app. ``withdraw(_:)`` records the withdrawal before
/// anything is taken down, so no gate passes while the protection goes. A failed step shows one fixed message.
@Observable @MainActor
final class ConsentSettingsModel {
    /// The components of this platform that hold consent, in the order Settings lists them.
    private(set) var grantedComponents: [ConsentComponent] = []
    
    /// The component whose withdrawal is in flight; the list disables its buttons meanwhile.
    private(set) var withdrawingComponent: ConsentComponent?
    
    /// The last withdrawal left something on or kept a record; cleared when the next one starts.
    private(set) var withdrawFailed = false
    
    private let consent: any ConsentServiceProtocol
    private let withdrawal: ProtectionWithdrawal
    private let alertManager: any AlertManagerProtocol
    private let logger = Log(category: .ui)
    
    init(
        consent: any ConsentServiceProtocol,
        withdrawal: ProtectionWithdrawal,
        alertManager: any AlertManagerProtocol
    ) {
        self.consent = consent
        self.withdrawal = withdrawal
        self.alertManager = alertManager
    }
    
    /// Reads the store again and lists the components of this platform that hold consent.
    func refreshConsent() async {
        let granted = await consent.granted()
        grantedComponents = ConsentComponent.availableOnThisPlatform.filter(granted.contains)
    }
    
    /// Withdraws consent for `component`, then turns the protection off. A record that cannot be removed
    /// does not stop the protection from being turned off, and a step that fails does not stop the next one.
    func withdraw(_ component: ConsentComponent) async {
        guard withdrawingComponent == nil else { return }
        withdrawingComponent = component
        withdrawFailed = false
        defer { withdrawingComponent = nil }
        
        var failed = false
        do throws(ConsentError) {
            try await consent.withdraw(component)
        } catch {
            logger.error("Consent withdrawal failed: \(component.rawValue)", privacy: .public)
            failed = true
        }
        if await withdrawal.turnOff(component) == .failed {
            logger.warning("Protection not turned off completely: \(component.rawValue)", privacy: .public)
            failed = true
        }
        await refreshConsent()
        
        if failed {
            withdrawFailed = true
            alertManager.show(.banner(message: L.Consent.withdrawFailedMessage, type: .error))
        }
    }
}
