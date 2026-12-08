//
//  DNSPolicyApplyOutcome.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// What the DNS proxy provider did with a policy document the app sent (ADR 0033 D6b).
///
/// Trust boundary: TB2. The raw value is the reply the provider sends over XPC, so it is a closed
/// set of fixed codes and carries no detail of the document. Zero is unused: a reply that was never
/// filled in reads as unknown on the app side, never as a success.
public enum DNSPolicyApplyOutcome: Int, Sendable, CaseIterable {
    /// A newer document, or the removal of the saved one, is now in force and stored.
    case applied = 1
    /// The document has the revision already in force, so nothing changed.
    case unchanged = 2
    /// The document failed the bounded decode or validation.
    case refused = 3
    /// The document is older than the one in force, which stays.
    case replayRefused = 4
    /// No provider session was running to take it.
    case notRunning = 5
    /// The document was over the schema's document size bound and was not read.
    case tooLarge = 6
    /// Too many calls were already waiting; the call was not read.
    case busy = 7
    /// The document is in force, but the provider could not store it, so a restart returns to an older policy.
    case notPersisted = 8
    
    /// A fixed name per case for `.public` logs.
    public var logName: String {
        switch self {
        case .applied: "applied"
        case .unchanged: "unchanged"
        case .refused: "refused"
        case .replayRefused: "replayRefused"
        case .notRunning: "notRunning"
        case .tooLarge: "tooLarge"
        case .busy: "busy"
        case .notPersisted: "notPersisted"
        }
    }
    
    /// What the loader's update outcome means for the sender. A reset to the baseline is an apply.
    public init(_ outcome: ProviderPolicyLoader.UpdateOutcome) {
        switch outcome {
        case .saved, .resetToBaseline: self = .applied
        case .unchanged: self = .unchanged
        case .replayRefused: self = .replayRefused
        case .refused: self = .refused
        }
    }
}
