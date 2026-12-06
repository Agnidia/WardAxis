//
//  NetworkFilterStateText.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI

/// The text for the install state and the saved filter configuration, shared by the Network
/// Filter tab and its provider diagnostics, so both show one wording.
enum NetworkFilterStateText {
    static func install(_ state: SystemExtensionInstallState?) -> LocalizedStringKey {
        switch state {
        case nil: L.NetworkFilter.stateUnknown
        case .notInstalled: L.NetworkFilter.stateNotInstalled
        case .awaitingApproval: L.NetworkFilter.stateAwaitingApproval
        case .enabled: L.NetworkFilter.stateEnabled
        case .disabled: L.NetworkFilter.stateDisabled
        case .uninstalling: L.NetworkFilter.stateUninstalling
        }
    }
    
    static func filtering(_ state: FilterConfigurationState?) -> LocalizedStringKey {
        switch state {
        case nil: L.NetworkFilter.filteringStateUnknown
        case .notConfigured: L.NetworkFilter.filteringStateNotConfigured
        case .saved(let configuration):
            configuration.isEnabled ? L.NetworkFilter.filteringStateOn : L.NetworkFilter.filteringStateOff
        case .foreign: L.NetworkFilter.filteringStateForeign
        }
    }
}
