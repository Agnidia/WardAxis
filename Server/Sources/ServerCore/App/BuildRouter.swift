//
//  BuildRouter.swift
//
//  Created on 11.10.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Hummingbird

/// Whether the listener in front of the router verifies TLS client certificates.
package enum ClientCertificateVerification: Sendable, Equatable {
    /// Every connection passed a handshake that verified a client certificate against the
    /// device CA.
    case required
    /// No client certificate is verified: plain HTTP, or TLS without a device CA.
    case off
}

/// Assembles every route and middleware. Production and tests share this one path.
///
/// Middleware is added first, because a router applies it only to routes added after it.
/// Outer to inner: request ID, logger, error renderer, body limit, so every failure is
/// rendered and logged with its ID.
/// Docs mount only in development, a second gate behind `AppConfiguration`.
///
/// - Parameter clientCertificates: The config stream is mounted only with
///   ``ClientCertificateVerification/required``. Without verification the route has no
///   credential, so it answers `404`. The default is the closed one.
/// - Throws: ``APIBasePath/InvalidPath`` for an unusable contract `servers` path.
package func buildRouter(
    dependencies: ServerDependencies,
    clientCertificates: ClientCertificateVerification = .off
) throws -> Router<AppRequestContext> {
    let basePath = try APIBasePath.resolve()
    let router = Router(context: AppRequestContext.self)
    router.add(middleware: RequestIDMiddleware())
    router.add(middleware: RequestLoggingMiddleware())
    router.add(middleware: ErrorHandlingMiddleware())
    // The limit runs before routing and matches the raw request path, prefix included.
    router.add(middleware: RequestBodyLimitMiddleware())
    
    let api = router.group(RouterPath(basePath))
    HealthController(probe: dependencies.databaseProbe).addRoutes(to: api)
    if clientCertificates == .required {
        ConfigStreamController(dependencies: dependencies).addRoutes(to: api)
    }
    if dependencies.environment == .development, let apiDocs = dependencies.apiDocs {
        DocsController(docs: apiDocs, basePath: basePath).addRoutes(to: api)
    }
    return router
}
