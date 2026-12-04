//
//  SignatureClaims.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore

/// Verifies the identity claims that a signer writes into its own signature (ADR 0027 D4).
///
/// The platform flag and the Team ID in a CodeDirectory are chosen by whoever signed
/// the code, and an ad hoc signature is valid with any of them. Each claim is kept only
/// when the code satisfies a requirement anchored in an Apple certificate; a claim that
/// fails makes the whole identity unknown, as the signer lied about who it is.
enum SignatureClaims {
    enum Requirement: Sendable, Hashable {
        /// Signed by Apple itself.
        case appleAnchor
        /// Signed with an Apple-issued certificate of this team, or re-signed by Apple
        /// for the Mac App Store, whose leaf names no team but whose Team ID Apple wrote.
        case team(String)

        /// `nil` for a Team ID that is not ten of `A–Z 0–9`, so no claimed text ever
        /// reaches the requirement language.
        var text: String? {
            switch self {
            case .appleAnchor:
                return "anchor apple"
            case .team(let team):
                guard team.utf8.count == 10,
                      team.utf8.allSatisfy({ ASCII.digits.contains($0) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) })
                else {
                    return nil
                }
                // 1.2.840.113635.100.6.1.9: Apple's Mac App Store application signing leaf.
                return "anchor apple generic and (certificate leaf[field.1.2.840.113635.100.6.1.9] or certificate leaf[subject.OU] = \"\(team)\")"
            }
        }
    }

    /// The requirement text that holds every requirement in `requirements`, or `nil` for
    /// none. Each clause is parenthesized, so no clause can widen another.
    static func text(of requirements: [Requirement]) -> String? {
        let clauses = requirements.compactMap(\.text)
        guard !clauses.isEmpty, clauses.count == requirements.count else {
            return nil
        }
        return clauses.count == 1 ? clauses[0] : clauses.map { "(\($0))" }.joined(separator: " and ")
    }

    /// `satisfies` is called exactly once, with every requirement the claims need; an
    /// empty list asks only for a valid signature. One call is one signature check on
    /// the decision path, however many claims the code makes.
    static func verified(
        signingIdentifier: String,
        claimedTeam: String?,
        claimsPlatformBinary: Bool,
        bundleIdentifier: String?,
        satisfies: ([Requirement]) -> Bool
    ) -> ApplicationIdentity? {
        var requirements: [Requirement] = []
        if claimsPlatformBinary {
            requirements.append(.appleAnchor)
        }
        if let claimedTeam {
            let requirement = Requirement.team(claimedTeam)
            guard requirement.text != nil else {
                return nil
            }
            requirements.append(requirement)
        }
        guard satisfies(requirements) else {
            return nil
        }
        return ApplicationIdentity(
            signingIdentifier: signingIdentifier,
            teamIdentifier: claimedTeam,
            isPlatformBinary: claimsPlatformBinary,
            bundleIdentifier: bundleIdentifier
        )
    }
}
