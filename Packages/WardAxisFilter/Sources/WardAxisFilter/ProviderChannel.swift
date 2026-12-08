//
//  ProviderChannel.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
import WardAxisPolicy

#if os(macOS)
import Security
#endif

/// The system extension a channel connects the app to. The raw value is the last segment of
/// the extension's bundle ID and of its Mach service name.
public enum ProviderChannelComponent: String, Sendable, CaseIterable {
    case networkFilter = "networkfilter"
    case dnsProxy = "dnsproxy"
}

/// The naming, validation and peer rules of the app-to-extension channels (TB2): the read-only
/// diagnostics of the NetworkFilter extension and the policy delivery to the DNSProxy extension.
///
/// Each side accepts a peer only when its code satisfies a requirement built from the bundle IDs and
/// team of its own signature, so no identifier is written twice and no peer is trusted by name alone.
/// The component is a required argument: a caller that forgot it would dial another extension's service.
public enum ProviderChannel {
    /// Longest service name, in bytes; a bundle ID has the same bound (`FieldRules.isBundleIdentifier`).
    public static let maximumNameLength = SchemaLimits.maximumSigningIdentifierLength
    
    /// The Mach service name `<team>.<host bundle ID>.<component>` of `hostBundleID` under
    /// `teamIdentifier`, the macOS App Group (ADR 0002 D3); `nil` when either value is not in its
    /// fixed form or the name is over the length bound.
    public static func serviceName(hostBundleID: String?, teamIdentifier: String?, component: ProviderChannelComponent) -> String? {
        guard let hostBundleID, let teamIdentifier,
              FieldRules.isBundleIdentifier(hostBundleID),
              FieldRules.isTeamIdentifier(teamIdentifier)
        else {
            return nil
        }
        let name = "\(teamIdentifier).\(hostBundleID).\(component.rawValue)"
        return name.utf8.count <= maximumNameLength ? name : nil
    }
    
    /// The service name when it is exactly ``serviceName(hostBundleID:teamIdentifier:component:)``, else `nil`.
    ///
    /// Refuses a missing, oversize or unexpanded (`$(…)`) value, a name outside
    /// `[A-Za-z0-9.-]`, another host, and a team prefix that is not `teamIdentifier`. A
    /// service that another team could register must never be dialled.
    public static func validatedServiceName(
        _ rawValue: String?,
        hostBundleID: String?,
        teamIdentifier: String?,
        component: ProviderChannelComponent
    ) -> String? {
        guard let rawValue,
              let expected = serviceName(hostBundleID: hostBundleID, teamIdentifier: teamIdentifier, component: component),
              rawValue == expected
        else {
            return nil
        }
        return rawValue
    }
    
    /// The host app's bundle ID when `extensionBundleID` is the bundle ID of `component`'s extension, else `nil`.
    public static func hostBundleID(ofExtension extensionBundleID: String?, component: ProviderChannelComponent) -> String? {
        let suffix = ".\(component.rawValue)"
        guard let extensionBundleID, extensionBundleID.hasSuffix(suffix), FieldRules.isBundleIdentifier(extensionBundleID) else {
            return nil
        }
        let host = String(extensionBundleID.dropLast(suffix.count))
        return FieldRules.isBundleIdentifier(host) ? host : nil
    }
    
    /// The code requirement for a peer signed with `signingIdentifier` by `teamIdentifier`.
    ///
    /// The identifier alone is chosen by the signer, so the team is pinned, through an Apple-issued leaf
    /// of this team or the Mac App Store leaf (``SignatureClaims``). `nil` for a value outside its fixed
    /// form or text Security cannot compile, so a caller never raises on a bad requirement.
    public static func requirement(signingIdentifier: String, teamIdentifier: String) -> String? {
        guard FieldRules.isBundleIdentifier(signingIdentifier),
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
}

/// What only the diagnostics channel carries: a bounded reply document.
public extension ProviderChannel {
    /// The most bytes a diagnostics reply may hold. The provider checks before it sends and the app
    /// before it decodes, so neither side relies on the other to bound the record.
    static let maximumReplySize = 4096
    
    /// The record of a reply, or `nil` when the reply is empty, over ``maximumReplySize``, or
    /// refused by the `SchemaCodec` decode. Every refusal reads as `nil`, so no detail of a
    /// hostile reply reaches the caller.
    static func decodeReply(_ data: Data) -> ProviderDiagnostics? {
        guard !data.isEmpty, data.count <= maximumReplySize else {
            return nil
        }
        return try? SchemaCodec.decode(ProviderDiagnostics.self, from: data)
    }
}

#if os(macOS)
public extension ProviderChannel {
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
              FieldRules.isTeamIdentifier(team)
        else {
            return nil
        }
        return team
    }
}

/// The one method the extension serves. It reads and never changes: the app can send no command.
@objc
public protocol NetworkFilterDiagnosticsXPC {
    /// Replies with a `SchemaCodec` document of at most ``ProviderChannel/maximumReplySize``
    /// bytes, or empty data when the record cannot be encoded.
    func diagnostics(reply: @escaping @Sendable (Data) -> Void)
}

/// The one method the DNSProxy extension serves: it takes the policy document the app sends.
@objc
public protocol DNSProxyChannelXPC {
    /// `document` is a policy document as `SchemaCodec` encodes it, or empty data for "no policy".
    /// Replies exactly once with the raw value of a ``DNSPolicyApplyOutcome``, and never with
    /// anything about the document.
    func apply(document: Data, reply: @escaping @Sendable (Int) -> Void)
}

/// Serves one XPC interface of an extension to the host app only.
///
/// Trust boundary: TB2. The system checks the requirement before the delegate runs, so a failing peer
/// never reaches the exported object. The listener is created once per process and invalidated only
/// in `deinit` (ADR 0030 D2); the system allows one check-in of a Mach service per process.
/// `NSXPCListener` is safe to resume and invalidate from any thread.
public final class ProviderChannelListener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    /// What the listener serves. One case per channel, so the interface and the object behind it
    /// are chosen together and can never disagree.
    enum Export {
        case diagnostics(ProviderDiagnosticsRecorder)
        /// Runs once per accepted call that is within the size bound, and returns what the provider did.
        case dnsProxyApply(@Sendable (Data) -> DNSPolicyApplyOutcome)
    }
    
    private let interface: @Sendable () -> NSXPCInterface
    private let exportedObject: any (NSObjectProtocol & Sendable)
    private let listener: NSXPCListener
    
    /// `peerRequirement` must come from ``ProviderChannel/requirement(signingIdentifier:teamIdentifier:)``,
    /// which Security has compiled: a connection raises on any other text.
    private init(machServiceName: String, peerRequirement: String, export: Export) {
        switch export {
        case .diagnostics(let recorder):
            interface = { NSXPCInterface(with: (any NetworkFilterDiagnosticsXPC).self) }
            exportedObject = ProviderDiagnosticsXPCService(recorder: recorder)
        case .dnsProxyApply(let onApply):
            interface = { NSXPCInterface(with: (any DNSProxyChannelXPC).self) }
            exportedObject = DNSProxyApplyXPCService(onApply: onApply)
        }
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
        connection.exportedInterface = interface()
        connection.exportedObject = exportedObject
        connection.resume()
        return true
    }
}

public extension ProviderChannelListener {
    /// The diagnostics listener for the NetworkFilter extension `bundle`, or `nil` unless its own
    /// `NEMachServiceName`, bundle ID and signing team agree (the host app is the only peer).
    static func diagnostics(for bundle: Bundle, recorder: ProviderDiagnosticsRecorder) -> ProviderChannelListener? {
        guard let endpoint = endpoint(for: bundle, component: .networkFilter) else {
            return nil
        }
        return ProviderChannelListener(
            machServiceName: endpoint.serviceName,
            peerRequirement: endpoint.peerRequirement,
            export: .diagnostics(recorder)
        )
    }
    
    /// The policy listener for the DNSProxy extension `bundle`, or `nil` unless its own
    /// `NEMachServiceName`, bundle ID and signing team agree (the host app is the only peer).
    ///
    /// `onApply` runs once per accepted call whose document is within the size bound, and
    /// returns what the provider did with it. It is synchronous and bounded: the service replies
    /// when it returns, so the caller of the channel never waits on an open-ended task.
    static func dnsProxy(for bundle: Bundle, onApply: @escaping @Sendable (Data) -> DNSPolicyApplyOutcome) -> ProviderChannelListener? {
        guard let endpoint = endpoint(for: bundle, component: .dnsProxy) else {
            return nil
        }
        return ProviderChannelListener(
            machServiceName: endpoint.serviceName,
            peerRequirement: endpoint.peerRequirement,
            export: .dnsProxyApply(onApply)
        )
    }
    
    /// The service name and the requirement of the host app, or `nil` unless the extension's own
    /// `NEMachServiceName`, bundle ID and signing team agree. The peer is the host app: its
    /// identifier and the same team.
    internal static func endpoint(for bundle: Bundle, component: ProviderChannelComponent) -> (serviceName: String, peerRequirement: String)? {
        let settings = bundle.object(forInfoDictionaryKey: "NetworkExtension") as? [String: Any]
        guard let host = ProviderChannel.hostBundleID(ofExtension: bundle.bundleIdentifier, component: component),
              let team = ProviderChannel.ownTeamIdentifier(),
              let name = ProviderChannel.validatedServiceName(
                  settings?["NEMachServiceName"] as? String,
                  hostBundleID: host,
                  teamIdentifier: team,
                  component: component
              ),
              let requirement = ProviderChannel.requirement(signingIdentifier: host, teamIdentifier: team)
        else {
            return nil
        }
        return (name, requirement)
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
        guard let data = try? SchemaCodec.encode(diagnostics), data.count <= ProviderChannel.maximumReplySize else {
            return Data()
        }
        return data
    }
}

final class DNSProxyApplyXPCService: NSObject, DNSProxyChannelXPC, Sendable {
    private let onApply: @Sendable (Data) -> DNSPolicyApplyOutcome
    
    init(onApply: @escaping @Sendable (Data) -> DNSPolicyApplyOutcome) {
        self.onApply = onApply
    }
    
    /// The size check comes first: an oversize document reaches neither the handler nor a decoder.
    /// The system has already decoded the `Data` object by then, but only after the peer passed
    /// the code-signing requirement, so only the host app can send one.
    func apply(document: Data, reply: @escaping @Sendable (Int) -> Void) {
        guard document.count <= SchemaLimits.maximumDocumentSize else {
            reply(DNSPolicyApplyOutcome.tooLarge.rawValue)
            return
        }
        reply(onApply(document).rawValue)
    }
}
#endif
