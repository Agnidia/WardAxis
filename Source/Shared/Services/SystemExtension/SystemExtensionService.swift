//
//  SystemExtensionService.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisTelemetry
#if os(macOS)
import ServiceManagement
import SystemExtensions
#endif

/// Submits `OSSystemExtensionRequest`s for one embedded system extension.
///
/// Off macOS every request fails with ``SystemExtensionError/unsupportedPlatform``.
final class SystemExtensionService: SystemExtensionServiceProtocol {
    private let identifier: Result<String, SystemExtensionError>
    private let component: SystemExtensionComponent
    
    init(bundle: Bundle, component: SystemExtensionComponent) {
        self.component = component
        do throws(SystemExtensionError) {
            identifier = try .success(SystemExtensionIdentifier.resolve(in: bundle, component: component))
        } catch {
            identifier = .failure(error)
        }
    }
    
    func activate() -> AsyncThrowingStream<SystemExtensionEvent, any Error> {
        submit(.activate)
    }
    
    func deactivate() -> AsyncThrowingStream<SystemExtensionEvent, any Error> {
        submit(.deactivate)
    }
    
    func installState() async throws(SystemExtensionError) -> SystemExtensionInstallState {
        let stream = queryInstallState()
        do {
            for try await state in stream {
                return state
            }
        } catch {
            throw SystemExtensionError(error)
        }
        throw .endedWithoutResult
    }
    
    /// The public ServiceManagement call, not an `x-apple.systempreferences` URL: a
    /// private URL scheme can change between releases and sends the user nowhere
    /// when it does. Off macOS there is no pane to open.
    @MainActor
    func openApprovalSettings() {
#if os(macOS)
        SMAppService.openSystemSettingsLoginItems()
#endif
    }
    
    private enum Kind {
        case activate
        case deactivate
    }

#if os(macOS)
    private static let queue = DispatchQueue(label: "SystemExtensionService.requests")
    
    private func submit(_ kind: Kind) -> AsyncThrowingStream<SystemExtensionEvent, any Error> {
        AsyncThrowingStream { continuation in
            guard let extensionID = resolvedIdentifier(or: continuation) else {
                component.logger.error("System extension request refused: invalid identifier", privacy: .public)
                return
            }
            
            let request = switch kind {
            case .activate:
                OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: extensionID, queue: Self.queue)
            case .deactivate:
                OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: extensionID, queue: Self.queue)
            }
            Self.submit(request, delegate: RequestDelegate(continuation: continuation, logger: component.logger), keptAliveBy: continuation)
        }
    }
    
    /// Not logged: the Network Filter tab polls it at `SystemExtensionLifecycleModel.installPollInterval`.
    private func queryInstallState() -> AsyncThrowingStream<SystemExtensionInstallState, any Error> {
        AsyncThrowingStream { continuation in
            guard let extensionID = resolvedIdentifier(or: continuation) else {
                return
            }
            let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: extensionID, queue: Self.queue)
            Self.submit(request, delegate: PropertiesDelegate(continuation: continuation), keptAliveBy: continuation)
        }
    }
    
    /// The validated identifier, or `nil` after ending `continuation` with the
    /// validation error, so no request is built for a refused identifier.
    private func resolvedIdentifier<Element>(or continuation: AsyncThrowingStream<Element, any Error>.Continuation) -> String? {
        switch identifier {
        case .success(let value):
            return value
        case .failure(let error):
            continuation.finish(throwing: error)
            return nil
        }
    }
    
    private static func submit<Element>(
        _ request: OSSystemExtensionRequest,
        delegate: some OSSystemExtensionRequestDelegate & Sendable,
        keptAliveBy continuation: AsyncThrowingStream<Element, any Error>.Continuation
    ) {
        request.delegate = delegate
        // The request holds its delegate weakly; the stream keeps it alive until it ends.
        continuation.onTermination = { _ in withExtendedLifetime(delegate) {} }
        OSSystemExtensionManager.shared.submitRequest(request)
    }
    
    /// Maps an `OSSystemExtensionError` to ``SystemExtensionError``; any other error is `.unknown`.
    static func map(_ error: any Error) -> SystemExtensionError {
        let nsError = error as NSError
        guard nsError.domain == OSSystemExtensionErrorDomain,
              let code = OSSystemExtensionError.Code(rawValue: nsError.code)
        else {
            return .unknown(code: nsError.code)
        }
        return switch code {
        case .missingEntitlement: .missingEntitlement
        case .unsupportedParentBundleLocation: .unsupportedParentBundleLocation
        case .extensionNotFound: .extensionNotFound
        case .codeSignatureInvalid: .codeSignatureInvalid
        case .validationFailed: .validationFailed
        case .forbiddenBySystemPolicy: .forbiddenBySystemPolicy
        case .requestCanceled: .requestCanceled
        case .requestSuperseded: .requestSuperseded
        case .authorizationRequired: .authorizationRequired
        case .unknown, .extensionMissingIdentifier, .duplicateExtensionIdentifer, .unknownExtensionCategory:
            .unknown(code: code.rawValue)
        @unknown default:
            .unknown(code: code.rawValue)
        }
    }
    
    /// Called only on ``queue``; holds nothing but the Sendable continuation.
    private final class RequestDelegate: NSObject, OSSystemExtensionRequestDelegate, Sendable {
        private let continuation: AsyncThrowingStream<SystemExtensionEvent, any Error>.Continuation
        private let logger: Log
        
        init(continuation: AsyncThrowingStream<SystemExtensionEvent, any Error>.Continuation, logger: Log) {
            self.continuation = continuation
            self.logger = logger
        }
        
        /// The OS offers a replacement only for the extension embedded in this signed
        /// app, so an app update replaces the installed extension (ADR 0025 D4).
        func request(
            _ request: OSSystemExtensionRequest,
            actionForReplacingExtension existing: OSSystemExtensionProperties,
            withExtension ext: OSSystemExtensionProperties
        ) -> OSSystemExtensionRequest.ReplacementAction {
            .replace
        }
        
        func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
            continuation.yield(.needsUserApproval)
        }
        
        func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
            switch result {
            case .completed:
                continuation.yield(.completed)
            case .willCompleteAfterReboot:
                continuation.yield(.willCompleteAfterReboot)
            @unknown default:
                continuation.finish(throwing: SystemExtensionError.unknown(code: result.rawValue))
                return
            }
            continuation.finish()
        }
        
        func request(_ request: OSSystemExtensionRequest, didFailWithError error: any Error) {
            let mapped = SystemExtensionService.map(error)
            logger.error("System extension request failed: \(mapped)", privacy: .public)
            continuation.finish(throwing: mapped)
        }
    }
    
    /// Called only on ``queue``. A properties request installs nothing, so it never
    /// asks for approval and refuses any replacement.
    private final class PropertiesDelegate: NSObject, OSSystemExtensionRequestDelegate, Sendable {
        private let continuation: AsyncThrowingStream<SystemExtensionInstallState, any Error>.Continuation
        
        init(continuation: AsyncThrowingStream<SystemExtensionInstallState, any Error>.Continuation) {
            self.continuation = continuation
        }
        
        func request(
            _ request: OSSystemExtensionRequest,
            actionForReplacingExtension existing: OSSystemExtensionProperties,
            withExtension ext: OSSystemExtensionProperties
        ) -> OSSystemExtensionRequest.ReplacementAction {
            .cancel
        }
        
        func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {}
        
        func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
            let records = properties.map {
                SystemExtensionRecord(
                    isEnabled: $0.isEnabled,
                    isAwaitingUserApproval: $0.isAwaitingUserApproval,
                    isUninstalling: $0.isUninstalling
                )
            }
            continuation.yield(SystemExtensionInstallState(records: records))
            continuation.finish()
        }
        
        func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
            continuation.finish()
        }
        
        func request(_ request: OSSystemExtensionRequest, didFailWithError error: any Error) {
            continuation.finish(throwing: SystemExtensionService.map(error))
        }
    }
#else
    private func submit(_ kind: Kind) -> AsyncThrowingStream<SystemExtensionEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: SystemExtensionError.unsupportedPlatform) }
    }
    
    private func queryInstallState() -> AsyncThrowingStream<SystemExtensionInstallState, any Error> {
        AsyncThrowingStream { $0.finish(throwing: SystemExtensionError.unsupportedPlatform) }
    }
#endif
}
