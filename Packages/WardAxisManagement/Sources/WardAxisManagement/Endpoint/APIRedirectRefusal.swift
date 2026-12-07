//
//  APIRedirectRefusal.swift
//
//  Created on 11.10.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Session delegate that refuses every HTTP redirect for the API session.
///
/// A 307 or 308 would replay the request body and the TLS client identity to whatever host `Location`
/// names. The contract lists no 3xx, so the response is handed back unfollowed and fails closed. It
/// applies only to tasks without their own delegate, so the transport runs buffered data tasks.
public final class APIRedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
