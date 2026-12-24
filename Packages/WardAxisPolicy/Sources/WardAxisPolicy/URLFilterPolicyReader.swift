//
//  URLFilterPolicyReader.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore

/// Where the app writes the policy document and the URL filter extension reads it, relative to the
/// App Group container. One value for both ends (ADR 0038 D3).
public enum URLFilterPolicyLocation {
    /// Info.plist key of the App Group identifier, which the xcconfig sets per platform. The app
    /// and the extension read the same key, so both resolve the same container.
    public static let appGroupInfoKey = "WardAxisAppGroupIdentifier"
    public static let directoryName = "URLFilter"
    public static let fileName = "policy.json"
    /// An empty file that says the app withdrew the policy (ADR 0043 D3).
    public static let withdrawalFileName = "withdrawn"
    /// What the Safari extension reports to the app (``SafariRulesStatus``).
    public static let safariStatusFileName = "safari-status.json"
    
    /// The document inside the App Group `container`.
    public static func fileURL(inContainer container: URL) -> URL {
        url(named: fileName, inContainer: container)
    }
    
    /// The withdrawal marker inside the App Group `container`.
    public static func withdrawalURL(inContainer container: URL) -> URL {
        url(named: withdrawalFileName, inContainer: container)
    }
    
    /// The Safari extension's report inside the App Group `container`.
    public static func safariStatusURL(inContainer container: URL) -> URL {
        url(named: safariStatusFileName, inContainer: container)
    }
    
    private static func url(named name: String, inContainer container: URL) -> URL {
        container
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(name, isDirectory: false)
    }
    
    /// `true` only for an empty regular file at `url`. An accepted policy document wins over it, so a
    /// leftover marker never lifts a block (``SafariRulesReply``).
    public static func isWithdrawn(at url: URL) -> Bool {
        BoundedFileReader.read(at: url, maximum: 0) == .data(Data())
    }
    
    /// The App Group that `bundle` names under ``appGroupInfoKey``, or `nil` when it names none or the
    /// build left the setting unexpanded.
    public static func appGroupIdentifier(in bundle: Bundle) -> String? {
        appGroupIdentifier(fromInfoValue: bundle.object(forInfoDictionaryKey: appGroupInfoKey))
    }
    
    static func appGroupIdentifier(fromInfoValue value: Any?) -> String? {
        guard let identifier = value as? String,
              !identifier.isEmpty,
              !identifier.isUnexpandedBuildSetting
        else {
            return nil
        }
        return identifier
    }

#if canImport(Darwin)
    /// `nil` when `bundle` names no group, and on iOS when the entitlement does not grant it. macOS
    /// returns a URL for a group that is not granted, and a read or write there then fails.
    public static func appGroupContainer(in bundle: Bundle) -> URL? {
        appGroupIdentifier(in: bundle).flatMap {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
        }
    }
#endif
}

/// Reads the policy document the URL filter extension runs on and decides what the system gets
/// (ADR 0038 D3).
///
/// Trust boundary: TB2. The file sits in the App Group container, which any member of the group can
/// write, so it is untrusted bytes: bounded before and during the read by ``BoundedFileReader``, then
/// decoded and validated by ``SchemaCodec`` like every other policy document. A member can also write
/// an old but valid document, or delete the file, so the extension weighs each outcome against the
/// highest policy it accepted (``URLFilterAcceptedPolicy``, kept in its own private container).
///
/// A document that is not adopted never stops the filter. The system treats a throw from the
/// provider as a plugin failure, ends the session and deletes the prefilter it holds, so a throw
/// would let any group member switch the filter off. ``decide(for:accepted:existingTag:recordStorable:)``
/// therefore answers with the policy the extension already runs, rebuilt from its own copy, or with
/// no prefilter when the system holds one, and reports the refusal for the log.
public enum URLFilterPolicyReader {
    /// Holds schema paths and fixed names only, so it is safe to log with `privacy: .public`.
    public enum Refusal: Error, Sendable, Equatable {
        /// The bundle names no App Group, or the system grants it no container.
        case noContainer
        /// Not a regular file, a link, not readable, or removed during the read.
        case unreadable
        /// Over ``SchemaLimits/maximumDocumentSize``, by its attributes or by the bytes read.
        case tooLarge
        /// The bounded decode or the policy validation refused the document.
        case invalid(SchemaError)
        /// The policy compiles to more keywords than one prefilter may hold.
        case tooManyKeywords
        /// The revision is below the highest one accepted: a replay or a downgrade.
        case staleRevision
        /// The revision equals the highest one accepted, and the keywords differ.
        case conflictingRevision
        /// No file, after a policy was accepted: a deletion is not a policy.
        case missingAfterAccepted
        /// The record of the highest accepted policy exists and cannot be used.
        case acceptedRecordUnreadable
        /// A document was accepted and its record could not be stored, so it is not adopted.
        case acceptedRecordNotStored
        /// The record cannot serve a policy and the document is not acceptable, and the system holds
        /// no prefilter: the extension has nothing to serve and cannot tell that none was accepted.
        case noUsablePolicy
        /// The system could not serve the read of the record now. Nothing is adopted until it can.
        case acceptedRecordUnavailable
        
        public var logDescription: String {
            switch self {
            case .noContainer: "no App Group container"
            case .unreadable: "policy file unreadable"
            case .tooLarge: "policy file too large"
            case .invalid(let error): "policy refused: \(Self.describe(error))"
            case .tooManyKeywords: "policy has too many keywords"
            case .staleRevision: "policy revision is older than the accepted one"
            case .conflictingRevision: "policy revision equals the accepted one with other content"
            case .missingAfterAccepted: "policy file missing after a policy was accepted"
            case .acceptedRecordUnreadable: "accepted policy record unreadable"
            case .acceptedRecordNotStored: "accepted policy record not stored"
            case .noUsablePolicy: "no accepted policy to serve and policy file not acceptable"
            case .acceptedRecordUnavailable: "accepted policy record temporarily unavailable"
            }
        }
        
        /// A key name of the document can appear in the path of `unknownField` and `wrongShape`, and the
        /// log must not carry bytes of the document.
        private static func describe(_ error: SchemaError) -> String {
            switch error {
            case .unknownField: "unknownField"
            case .wrongShape: "wrongShape"
            case .outOfBounds, .duplicateField, .malformed, .wrongKind, .unsupportedVersion, .invalid: "\(error)"
            }
        }
    }
    
    public enum Outcome: Sendable, Equatable {
        /// No file.
        case absent
        case refused(Refusal)
        case accepted(SecurityPolicy)
    }
    
    /// What the extension does with the outcome of ``decide(for:accepted:existingTag:recordStorable:)``.
    public struct Decision: Sendable, Equatable {
        /// Which policy the system gets.
        public enum Source: Sendable, Equatable {
            /// The document of the App Group, newly accepted.
            case appGroup
            /// The extension's own copy of the highest policy it accepted.
            case acceptedCopy
            /// The empty prefilter, which blocks nothing: no policy was ever accepted.
            case empty
            /// No prefilter: the one the system holds stays. Only this extension gave it that one.
            case held
            
            public var logDescription: String {
                switch self {
                case .appGroup: "policy file"
                case .acceptedCopy: "accepted policy copy"
                case .empty: "empty prefilter"
                case .held: "prefilter the system holds"
                }
            }
        }
        
        public let source: Source
        
        /// The prefilter to hand the system, or `nil` when its tag equals the one the system holds.
        public let prefilter: URLFilterPrefilter?
        
        /// The record to store before the prefilter is handed over, or `nil` when the stored one
        /// already holds the served policy. When storing it fails, ask again with
        /// `recordStorable: false`.
        public let record: URLFilterAcceptedPolicy?
        
        /// Why the document was not adopted, or the fault of the record that the decision recovered
        /// from. Fixed text, safe to log. `nil` for a clean accept, and for no file with no policy
        /// ever accepted.
        public let reason: Refusal?
    }

#if canImport(Darwin)
    /// The document in the App Group `bundle` names. A bundle that names none is a refusal, not an
    /// absent file, so a caller never takes a wrong build for "no policy".
    public static func readAppGroup(of bundle: Bundle) -> Outcome {
        guard let container = URLFilterPolicyLocation.appGroupContainer(in: bundle) else {
            return .refused(.noContainer)
        }
        return read(at: URLFilterPolicyLocation.fileURL(inContainer: container))
    }
#endif

    /// Never throws and never returns the bytes it read.
    public static func read(at url: URL) -> Outcome {
        let maximum = SchemaLimits.maximumDocumentSize
        switch BoundedFileReader.read(at: url, maximum: maximum) {
        case .absent:
            return .absent
        case .unreadable, .transient:
            return .refused(.unreadable)
        case .tooLarge:
            return .refused(.tooLarge)
        case .data(let data):
            do {
                return try .accepted(SchemaCodec.decode(SecurityPolicy.self, from: data))
            } catch {
                return .refused(.invalid(error))
            }
        }
    }
    
    /// Pure: all I/O is the caller's. It throws only when the extension has nothing to serve and the
    /// system holds no prefilter either: ``Refusal/noUsablePolicy`` and ``Refusal/acceptedRecordUnavailable``.
    ///
    /// A document the extension does not adopt is a refusal to adopt, not a failure to serve: the
    /// policy it already runs stays in force, and `existingTag` says whether the system holds a
    /// prefilter. Where there is no policy to rebuild but the system holds one, no prefilter is
    /// returned (``Decision/Source/held``): only this extension ever gave it that prefilter.
    ///
    /// | Outcome | Record: none | Record: usable | Record: floor only | Record: unreadable | Record: unavailable |
    /// |---|---|---|---|---|---|
    /// | No file, or refused document | empty prefilter, the refusal (none for no file) | copy, the refusal | held or throws, the refusal | held or throws | held or throws |
    /// | Revision below the record's | adopt | copy, ``Refusal/staleRevision`` | held or throws, ``Refusal/staleRevision`` | adopt | held or throws |
    /// | Equal revision, other keywords | adopt | copy, ``Refusal/conflictingRevision`` | held or throws, ``Refusal/conflictingRevision`` | adopt | held or throws |
    /// | Equal revision and keywords, or higher | adopt | adopt; record kept if the revision is equal | adopt, record rewritten | adopt | held or throws |
    ///
    /// "Adopt" is `source: .appGroup` with a record to store. Adopting over an unreadable record is a
    /// fault of the extension's own private file, not an attacker's, so a document that passes every
    /// check replaces it (``Refusal/acceptedRecordUnreadable``). An unavailable record is never
    /// replaced and never believed absent: nothing is adopted until the read works.
    ///
    /// A floor-only record keeps its revision as the lowest a document may have, and its tag as the
    /// one an equal revision must compile to, so a record from before documents were kept, or one the
    /// current build no longer accepts, still stops a downgrade.
    ///
    /// When the record cannot be stored (`recordStorable: false`, or the policy cannot be written as
    /// one), a usable copy keeps serving and the document is not adopted
    /// (``Refusal/acceptedRecordNotStored``). Without a usable copy the document is adopted with no
    /// record, because nothing earlier is lost and the filter must run on something.
    public static func decide(
        for outcome: Outcome,
        accepted: URLFilterAcceptedPolicy.Loaded,
        existingTag: String?,
        recordStorable: Bool = true
    ) throws(Refusal) -> Decision {
        let weighed = weigh(outcome)
        switch accepted {
        case .unavailable:
            return try hold(existingTag: existingTag, reason: .acceptedRecordUnavailable, thrown: .acceptedRecordUnavailable)
        case .none:
            switch weighed {
            case .refused(let refusal):
                return try empty(because: refusal, existingTag: existingTag)
            case .candidate(let policy, let prefilter):
                return adopt(policy, prefilter, earlier: accepted, reason: nil, existingTag: existingTag, recordStorable: recordStorable)
            }
        case .accepted(let record, let rebuilt):
            switch weighed {
            case .refused(let refusal):
                return copy(rebuilt, because: refusal, existingTag: existingTag)
            case .candidate(let policy, let prefilter):
                if policy.revision < record.revision {
                    return copy(rebuilt, because: .staleRevision, existingTag: existingTag)
                }
                if policy.revision == record.revision, prefilter.tag != record.tag {
                    return copy(rebuilt, because: .conflictingRevision, existingTag: existingTag)
                }
                return adopt(policy, prefilter, earlier: accepted, reason: nil, existingTag: existingTag, recordStorable: recordStorable)
            }
        case .floor(let revision, let tag):
            switch weighed {
            case .refused(let refusal):
                return try hold(existingTag: existingTag, reason: refusal, thrown: .noUsablePolicy)
            case .candidate(let policy, let prefilter):
                if policy.revision < revision {
                    return try hold(existingTag: existingTag, reason: .staleRevision, thrown: .noUsablePolicy)
                }
                if policy.revision == revision, prefilter.tag != tag {
                    return try hold(existingTag: existingTag, reason: .conflictingRevision, thrown: .noUsablePolicy)
                }
                return adopt(policy, prefilter, earlier: accepted, reason: nil, existingTag: existingTag, recordStorable: recordStorable)
            }
        case .unreadable:
            switch weighed {
            case .refused:
                return try hold(existingTag: existingTag, reason: .noUsablePolicy, thrown: .noUsablePolicy)
            case .candidate(let policy, let prefilter):
                return adopt(policy, prefilter, earlier: accepted, reason: .acceptedRecordUnreadable, existingTag: existingTag, recordStorable: recordStorable)
            }
        }
    }
    
    /// ``decide(for:accepted:existingTag:recordStorable:)`` with the record stored at `recordURL` before
    /// the caller serves the policy. A record that cannot be stored is decided again without one.
    /// `accepted` is what ``URLFilterAcceptedPolicy/load(from:)`` gave for the same URL; the caller
    /// keeps the load and this call under one lock.
    public static func adopt(
        _ outcome: Outcome,
        accepted: URLFilterAcceptedPolicy.Loaded,
        recordURL: URL,
        existingTag: String?
    ) throws(Refusal) -> Decision {
        let decision = try decide(for: outcome, accepted: accepted, existingTag: existingTag)
        guard let record = decision.record, !record.save(to: recordURL) else {
            return decision
        }
        return try decide(for: outcome, accepted: accepted, existingTag: existingTag, recordStorable: false)
    }
    
    // MARK: - Private
    
    private enum Weighed {
        case refused(Refusal)
        case candidate(SecurityPolicy, URLFilterPrefilter)
    }
    
    private static func weigh(_ outcome: Outcome) -> Weighed {
        switch outcome {
        case .absent:
            return .refused(.missingAfterAccepted)
        case .refused(let refusal):
            return .refused(refusal)
        case .accepted(let policy):
            guard let prefilter = URLFilterPrefilter(policy: policy) else {
                return .refused(.tooManyKeywords)
            }
            return .candidate(policy, prefilter)
        }
    }
    
    /// A record is stored only when the revision or the keywords changed: an equal revision and tag
    /// keeps the stored one. A record that cannot be stored never blocks the policy the extension would
    /// otherwise run on, unless a usable copy is already serving.
    private static func adopt(
        _ policy: SecurityPolicy,
        _ prefilter: URLFilterPrefilter,
        earlier: URLFilterAcceptedPolicy.Loaded,
        reason: Refusal?,
        existingTag: String?,
        recordStorable: Bool
    ) -> Decision {
        var record: URLFilterAcceptedPolicy?
        var reason = reason
        if case .accepted(let kept, _) = earlier, kept.revision == policy.revision {
            record = nil
        } else if recordStorable, let built = URLFilterAcceptedPolicy(policy: policy, prefilter: prefilter) {
            record = built
        } else if case .accepted(_, let rebuilt) = earlier {
            return copy(rebuilt, because: .acceptedRecordNotStored, existingTag: existingTag)
        } else {
            reason = .acceptedRecordNotStored
        }
        return Decision(
            source: .appGroup,
            prefilter: prefilter.tag == existingTag ? nil : prefilter,
            record: record,
            reason: reason
        )
    }
    
    private static func copy(_ prefilter: URLFilterPrefilter, because refusal: Refusal, existingTag: String?) -> Decision {
        Decision(
            source: .acceptedCopy,
            prefilter: prefilter.tag == existingTag ? nil : prefilter,
            record: nil,
            reason: refusal
        )
    }
    
    /// With none ever accepted, the empty prefilter blocks nothing and loses nothing, and a missing
    /// file is then no fault to report.
    private static func empty(because refusal: Refusal, existingTag: String?) throws(Refusal) -> Decision {
        guard let empty = URLFilterPrefilter(keywords: []) else {
            throw .tooManyKeywords
        }
        return Decision(
            source: .empty,
            prefilter: empty.tag == existingTag ? nil : empty,
            record: nil,
            reason: refusal == .missingAfterAccepted ? nil : refusal
        )
    }
    
    /// There is no policy to rebuild. A prefilter the system holds can only be one this extension gave
    /// it, so it stays; with none held there is nothing to serve, and `thrown` is the one fault.
    private static func hold(existingTag: String?, reason: Refusal, thrown: Refusal) throws(Refusal) -> Decision {
        guard existingTag != nil else {
            throw thrown
        }
        return Decision(source: .held, prefilter: nil, record: nil, reason: reason)
    }
}
