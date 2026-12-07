//
//  AppError.swift
//
//  Created on 07.05.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// Generic error for cross-cutting failures. Services throw it, or map their own typed errors
/// to it at the service boundary, so presentation never sees transport details.
///
/// Adding a case: add it here, its `L.Errors.*` key in `LocalizedStrings.swift`, the value in
/// `Resources/Localizable.xcstrings`, and the `errorDescription` switch.
enum AppError: Error, Sendable {
    /// The device cannot reach the network.
    case networkUnavailable
    
    /// The server did not accept this device's identity.
    case unauthorized
    
    /// The server rejected the request as malformed or invalid.
    case invalidRequest
    
    /// Too many requests. `retryAfter` is the server's suggested wait in seconds, if it sent one.
    case rateLimited(retryAfter: Int?)
    
    /// The server failed, answered outside its contract, or is not configured.
    case serverError
    
    /// An unexpected error from a lower layer. Kept for logging at the catch site;
    /// never shown to the user.
    case unknown(any Error)
}

// MARK: - LocalizedError

extension AppError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .networkUnavailable:
            String(localized: "errors.networkUnavailable", defaultValue: "Network is unavailable.")
        case .unauthorized:
            String(localized: "errors.unauthorized", defaultValue: "This device is not enrolled or its enrollment was revoked.")
        case .invalidRequest:
            String(localized: "errors.invalidRequest", defaultValue: "The request is not valid. Check the details and try again.")
        case .rateLimited:
            String(localized: "errors.rateLimited", defaultValue: "Too many attempts. Try again later.")
        case .serverError:
            String(localized: "errors.serverError", defaultValue: "Something went wrong on the server. Try again later.")
        case .unknown:
            // A lower layer's text can name paths, hosts or OS codes.
            String(localized: "errors.unknown", defaultValue: "Something went wrong. Try again later.")
        }
    }
}
