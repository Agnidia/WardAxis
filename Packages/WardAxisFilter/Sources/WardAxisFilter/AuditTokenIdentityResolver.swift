//
//  AuditTokenIdentityResolver.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import WardAxisCore
import WardAxisPolicy

/// What a lookup learned about the process an audit token names.
public struct ResolvedCode: Sendable {
    /// `nil` when the process has exited or its signature cannot be read, is invalid,
    /// or makes a claim that fails ``SignatureClaims``.
    public let identity: ApplicationIdentity?
    /// Whether the running code is still validly signed; called on every cache hit, so
    /// it must be cheap and must not read the code from disk.
    public let isStillValid: @Sendable () -> Bool
    
    public init(identity: ApplicationIdentity?, isStillValid: @escaping @Sendable () -> Bool) {
        self.identity = identity
        self.isStillValid = isStillValid
    }
    
    public static let unresolved = ResolvedCode(identity: nil, isStillValid: { false })
}

/// Resolves the application of a flow from its audit token, synchronously (ADR 0027 D4).
///
/// Never from a PID alone: a PID is reused, and the audit token also carries the
/// PID version. The cache is keyed by the whole token, so a reused PID is a miss.
/// A failed lookup is cached as unknown. A resolved identity is kept only while the
/// process stays validly signed: each hit re-checks it, and code that loaded unsigned
/// pages since becomes unknown for good. The cache is bounded and drops the oldest
/// entry first.
public final class AuditTokenIdentityResolver: Sendable {
    public typealias Lookup = @Sendable (Data) -> ResolvedCode
    
    /// The size of `audit_token_t`: eight 32-bit words.
    public static let auditTokenSize = 32
    /// Room for the processes of a busy Mac, at a bounded memory cost.
    public static let defaultCapacity = 256
    
    private struct Cache: ~Copyable {
        var entries: [Data: ResolvedCode] = [:]
        /// Insertion order; `next` is the oldest slot once the ring is full.
        var order: [Data?]
        var next = 0
    }
    
    /// The most tokens the cache holds; at least 1.
    public let capacity: Int
    private let lookup: Lookup
    private let cache: Mutex<Cache>
    
    /// The capacity is clamped to at least 1.
    public init(capacity: Int = defaultCapacity, lookup: @escaping Lookup) {
        self.capacity = max(1, capacity)
        self.lookup = lookup
        cache = Mutex(Cache(order: [Data?](repeating: nil, count: self.capacity)))
    }
    
    /// A token that is missing or not exactly ``auditTokenSize`` bytes is an
    /// unknown application, never a match (ADR 0016 D3).
    public func application(auditToken: Data?) -> FlowApplication {
        guard let auditToken, auditToken.count == Self.auditTokenSize else {
            return .unknown
        }
        // A fresh copy, so the key never shares storage with the caller's buffer.
        let key = Data(auditToken)
        if let cached = cache.withLock({ $0.entries[key] }) {
            return revalidated(cached, key: key)
        }
        // Outside the lock: a signature read must not stall other flows.
        let resolved = lookup(key)
        cache.withLock { cache in
            guard cache.entries[key] == nil else {
                return
            }
            if let oldest = cache.order[cache.next] {
                cache.entries[oldest] = nil
            }
            cache.order[cache.next] = key
            cache.entries[key] = resolved
            cache.next = (cache.next + 1) % cache.order.count
        }
        return FlowApplication(resolved: resolved.identity)
    }
    
    /// The number of cached tokens; for tests and diagnostics.
    public var count: Int {
        cache.withLock { $0.entries.count }
    }
    
    /// The validity check runs outside the lock. A process that lost its valid signature
    /// never regains trust under the same token, so its entry is replaced by unknown.
    private func revalidated(_ cached: ResolvedCode, key: Data) -> FlowApplication {
        guard let identity = cached.identity else {
            return .unknown
        }
        guard cached.isStillValid() else {
            cache.withLock { cache in
                if cache.entries[key] != nil {
                    cache.entries[key] = .unresolved
                }
            }
            return .unknown
        }
        return FlowApplication(identity)
    }
}

#if os(macOS)
import Security

public extension AuditTokenIdentityResolver {
    /// The resolver over the Security framework lookup.
    static func live(capacity: Int = defaultCapacity) -> AuditTokenIdentityResolver {
        AuditTokenIdentityResolver(capacity: capacity, lookup: CodeSignatureLookup.identity(auditToken:))
    }
}

/// The code-signing identity of a running process, from the kernel's view of it.
enum CodeSignatureLookup {
    /// The guest is found by audit token, so the identity belongs to this process
    /// instance and not to whatever now holds its PID. Code whose dynamic signature is
    /// not valid, or whose platform or team claim fails ``SignatureClaims``, is unresolved.
    static func identity(auditToken: Data) -> ResolvedCode {
        guard let (code, identity) = verifiedCode(auditToken: auditToken) else {
            return .unresolved
        }
        let handle = CodeHandle(code)
        return ResolvedCode(identity: identity) { handle.isDynamicallyValid }
    }
    
    /// The identity comes from the signature on disk, and is used only when its cdhash
    /// is the one the kernel holds for the running process, so a file swapped after
    /// launch cannot lend the process another identity. The one validity check then
    /// covers the running code and every claim together. No step may use the network:
    /// this runs inside `handleNewFlow`, and a certificate fetch would be a new flow
    /// waiting behind the one being decided.
    private static func verifiedCode(auditToken: Data) -> (SecCode, ApplicationIdentity)? {
        let attributes = [kSecGuestAttributeAudit: auditToken] as CFDictionary
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else {
            return nil
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              let information = signingInformation(staticCode, flags: kSecCSSigningInformation),
              let signingIdentifier = information[kSecCodeInfoIdentifier as String] as? String,
              let onDisk = information[kSecCodeInfoUnique as String] as? Data,
              let running = runningCDHash(code),
              onDisk == running
        else {
            return nil
        }
        let platform = (information[kSecCodeInfoPlatformIdentifier as String] as? NSNumber)?.intValue ?? 0
        let plist = information[kSecCodeInfoPList as String] as? [String: Any]
        let identity = SignatureClaims.verified(
            signingIdentifier: signingIdentifier,
            claimedTeam: information[kSecCodeInfoTeamIdentifier as String] as? String,
            claimsPlatformBinary: platform != 0,
            bundleIdentifier: plist?["CFBundleIdentifier"] as? String
        ) { requirements in
            isValid(code, satisfying: requirements)
        }
        return identity.map { (code, $0) }
    }
    
    /// A dynamic `SecCode` is accepted where `SecStaticCode` is declared; with
    /// `kSecCSDynamicInformation` the answer is the kernel's, not the file's.
    private static func runningCDHash(_ code: SecCode) -> Data? {
        signingInformation(unsafeBitCast(code, to: SecStaticCode.self), flags: kSecCSDynamicInformation)?[kSecCodeInfoUnique as String] as? Data
    }
    
    private static func signingInformation(_ code: SecStaticCode, flags: UInt32) -> [String: Any]? {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: flags), &information) == errSecSuccess else {
            return nil
        }
        return information as? [String: Any]
    }
    
    private static func isValid(_ code: SecCode, satisfying requirements: [SignatureClaims.Requirement]) -> Bool {
        var compiled: SecRequirement?
        if !requirements.isEmpty {
            guard let text = SignatureClaims.text(of: requirements),
                  SecRequirementCreateWithString(text as CFString, [], &compiled) == errSecSuccess,
                  compiled != nil
            else {
                return false
            }
        }
        return SecCodeCheckValidity(code, [.noNetworkAccess], compiled) == errSecSuccess
    }
}

/// A running code object for later validity checks.
///
/// `@unchecked Sendable`: `SecCode` is an immutable CoreFoundation object, and the
/// Security framework allows its use from any thread; nothing here mutates it.
private final class CodeHandle: @unchecked Sendable {
    private let code: SecCode
    
    init(_ code: SecCode) {
        self.code = code
    }
    
    /// The kernel's current `CS_VALID` bit for the process; it reads no code from disk.
    /// The kernel clears it when the process maps a page that fails its signature.
    var isDynamicallyValid: Bool {
        var information: CFDictionary?
        // A dynamic `SecCode` is accepted where `SecStaticCode` is declared.
        let status = SecCodeCopySigningInformation(
            unsafeBitCast(code, to: SecStaticCode.self),
            SecCSFlags(rawValue: kSecCSDynamicInformation),
            &information
        )
        guard status == errSecSuccess,
              let information = information as? [String: Any],
              let flags = (information[kSecCodeInfoStatus as String] as? NSNumber)?.uint32Value
        else {
            return false
        }
        return SecCodeStatus(rawValue: flags).contains(.valid)
    }
}
#endif
