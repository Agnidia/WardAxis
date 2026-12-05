//
//  ProviderDiagnosticsChannel.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore

#if os(macOS)
import Security
#endif

/// The read-only channel between the app and the NetworkFilter system extension (TB2).
///
/// The extension runs as root and serves one XPC method over its Mach service. Each side
/// accepts a peer only when its code satisfies a requirement built here from the bundle
/// IDs and the team of its own signature, so no identifier is written into the build
/// twice and no peer is trusted by name alone.
public enum ProviderDiagnosticsChannel {
    /// The most bytes a reply may hold. The provider checks before it sends and the app
    /// before it decodes, so neither side relies on the other to bound the record.
    public static let maximumReplySize = 4096

    /// The Mach service is `<team>.<host bundle ID>.networkfilter`, the macOS App Group (ADR 0002 D3).
    public static let serviceNameSuffix = "networkfilter"

    /// Longest bundle ID or service name, in bytes.
    public static let maximumNameLength = 255

    /// The Mach service name of `hostBundleID` under `teamIdentifier`, or `nil` when either value
    /// is not in its fixed form or the name is over the length bound.
    public static func serviceName(hostBundleID: String?, teamIdentifier: String?) -> String? {
        guard let hostBundleID, let teamIdentifier,
              isBundleIdentifier(hostBundleID),
              isTeamIdentifier(teamIdentifier)
        else {
            return nil
        }
        let name = "\(teamIdentifier).\(hostBundleID).\(serviceNameSuffix)"
        return name.utf8.count <= maximumNameLength ? name : nil
    }

    /// The service name when it is exactly ``serviceName(hostBundleID:teamIdentifier:)``, else `nil`.
    ///
    /// Refuses a missing, oversize or unexpanded (`$(…)`) value, a name outside
    /// `[A-Za-z0-9.-]`, another host, and a team prefix that is not `teamIdentifier`. A
    /// service that another team could register must never be dialled.
    public static func validatedServiceName(_ rawValue: String?, hostBundleID: String?, teamIdentifier: String?) -> String? {
        guard let rawValue, let expected = serviceName(hostBundleID: hostBundleID, teamIdentifier: teamIdentifier), rawValue == expected else {
            return nil
        }
        return rawValue
    }

    /// The host app's bundle ID when `extensionBundleID` is the NetworkFilter extension's, else `nil`.
    public static func hostBundleID(ofExtension extensionBundleID: String?) -> String? {
        let suffix = ".\(serviceNameSuffix)"
        guard let extensionBundleID, extensionBundleID.hasSuffix(suffix), isBundleIdentifier(extensionBundleID) else {
            return nil
        }
        let host = String(extensionBundleID.dropLast(suffix.count))
        return isBundleIdentifier(host) ? host : nil
    }

    /// The code requirement for a peer that is signed with `signingIdentifier` by `teamIdentifier`.
    ///
    /// The identifier alone is chosen by whoever signs, so the team is pinned: an Apple
    /// certificate leaf of this team, or the Mac App Store leaf, which Apple issues only
    /// for an app of the unique identifier (see ``SignatureClaims``). `nil` when either
    /// value is not in its fixed form, or when Security does not compile the text. A caller
    /// that passes the result to a connection therefore never raises on a bad requirement.
    public static func requirement(signingIdentifier: String, teamIdentifier: String) -> String? {
        guard isBundleIdentifier(signingIdentifier),
              let team = SignatureClaims.Requirement.team(teamIdentifier).text
        else {
            return nil
        }
        let text = "identifier \"\(signingIdentifier)\" and \(team)"
#if os(macOS)
        var compiled: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &compiled) == errSecSuccess, compiled != nil else {
            return nil
        }
#endif
        return text
    }

    /// The record of a reply, or `nil` when the reply is empty, over ``maximumReplySize``, or
    /// refused by the `SchemaCodec` decode. Every refusal reads as `nil`, so no detail of a
    /// hostile reply reaches the caller.
    public static func decodeReply(_ data: Data) -> ProviderDiagnostics? {
        guard !data.isEmpty, data.count <= maximumReplySize else {
            return nil
        }
        return try? SchemaCodec.decode(ProviderDiagnostics.self, from: data)
    }

    /// Only ASCII `[A-Za-z0-9.-]`, so no quote, space or operator can enter a requirement.
    static func isBundleIdentifier(_ value: String) -> Bool {
        guard (1...maximumNameLength).contains(value.utf8.count), let first = value.utf8.first, isAlphanumeric(first) else {
            return false
        }
        return value.utf8.allSatisfy { isAlphanumeric($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "-") }
    }

    static func isTeamIdentifier(_ value: String) -> Bool {
        value.utf8.count == 10 && value.utf8.allSatisfy { ASCII.digits.contains($0) || ASCII.uppercaseLetters.contains($0) }
    }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        ASCII.digits.contains(byte) || ASCII.lowercaseLetters.contains(byte) || ASCII.uppercaseLetters.contains(byte)
    }
}

#if os(macOS)
public extension ProviderDiagnosticsChannel {
    /// The team in this process's own signature; `nil` for an unsigned or ad hoc process, so
    /// such a build opens no listener and dials no service.
    static func ownTeamIdentifier() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let team = (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              isTeamIdentifier(team)
        else {
            return nil
        }
        return team
    }
}

/// The one method the extension serves. It reads and never changes: the app can send no command.
@objc
public protocol NetworkFilterDiagnosticsXPC {
    /// Replies with a `SchemaCodec` document of at most ``ProviderDiagnosticsChannel/maximumReplySize``
    /// bytes, or empty data when the record cannot be encoded.
    func diagnostics(reply: @escaping @Sendable (Data) -> Void)
}

/// Serves ``NetworkFilterDiagnosticsXPC`` in the extension, to the host app only.
///
/// Trust boundary: TB2. The system checks the requirement before the delegate runs, so
/// a process that fails it never reaches the exported object. The listener is created
/// once per process and never invalidated: the system checks the Mach service in once,
/// and the process keeps it for its life (ADR 0030 D2). ``invalidate()`` runs only in `deinit`.
/// The listener is never mutated after `init`, and `NSXPCListener` is safe to resume and invalidate from any thread.
public final class ProviderDiagnosticsListener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let service: ProviderDiagnosticsXPCService
    private let listener: NSXPCListener

    /// `peerRequirement` must come from ``ProviderDiagnosticsChannel/requirement(signingIdentifier:teamIdentifier:)``,
    /// which Security has compiled: a connection raises on any other text.
    init(machServiceName: String, peerRequirement: String, recorder: ProviderDiagnosticsRecorder) {
        service = ProviderDiagnosticsXPCService(recorder: recorder)
        listener = NSXPCListener(machServiceName: machServiceName)
        super.init()
        listener.setConnectionCodeSigningRequirement(peerRequirement)
        listener.delegate = self
    }

    deinit {
        listener.invalidate()
    }

    public func resume() {
        listener.resume()
    }

    public func invalidate() {
        listener.invalidate()
    }

    public func listener(_: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: (any NetworkFilterDiagnosticsXPC).self)
        connection.exportedObject = service
        connection.resume()
        return true
    }
}

public extension ProviderDiagnosticsListener {
    /// The listener for the extension `bundle`, or `nil` unless its own `NEMachServiceName`, bundle ID
    /// and signing team agree. The peer is the host app: its identifier and the same team.
    static func make(for bundle: Bundle, recorder: ProviderDiagnosticsRecorder) -> ProviderDiagnosticsListener? {
        let settings = bundle.object(forInfoDictionaryKey: "NetworkExtension") as? [String: Any]
        guard let host = ProviderDiagnosticsChannel.hostBundleID(ofExtension: bundle.bundleIdentifier),
              let team = ProviderDiagnosticsChannel.ownTeamIdentifier(),
              let name = ProviderDiagnosticsChannel.validatedServiceName(
                  settings?["NEMachServiceName"] as? String,
                  hostBundleID: host,
                  teamIdentifier: team
              ),
              let requirement = ProviderDiagnosticsChannel.requirement(signingIdentifier: host, teamIdentifier: team)
        else {
            return nil
        }
        return ProviderDiagnosticsListener(machServiceName: name, peerRequirement: requirement, recorder: recorder)
    }
}

final class ProviderDiagnosticsXPCService: NSObject, NetworkFilterDiagnosticsXPC, Sendable {
    private let recorder: ProviderDiagnosticsRecorder

    init(recorder: ProviderDiagnosticsRecorder) {
        self.recorder = recorder
    }

    func diagnostics(reply: @escaping @Sendable (Data) -> Void) {
        reply(Self.encoded(recorder.diagnostics))
    }

    /// Empty on a failed or oversize encode; the app reads empty data as an invalid reply.
    static func encoded(_ diagnostics: ProviderDiagnostics) -> Data {
        guard let data = try? SchemaCodec.encode(diagnostics), data.count <= ProviderDiagnosticsChannel.maximumReplySize else {
            return Data()
        }
        return data
    }
}
#endif
