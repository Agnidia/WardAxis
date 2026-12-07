//
//  FirstRequestDeadlineChannel.swift
//
//  Created on 12.10.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import HummingbirdCore
import HummingbirdWebSocket
import Logging
import NIOCore
import NIOWebSocket

/// The HTTP/1 and WebSocket upgrade channel, with a deadline for the first request.
///
/// The base channel starts its idle timeout only after a complete first request head, so a
/// silent client would hold a connection slot forever. This channel closes a connection that
/// has not negotiated `timeout` after accept.
///
/// Shutdown closes unnegotiated connections at once, not at their deadline, so one silent
/// client cannot hold the shutdown for the full `timeout`.
struct FirstRequestDeadlineChannel: ServerChildChannel {
    typealias Value = HTTP1WebSocketUpgradeChannel.Value
    
    let base: HTTP1WebSocketUpgradeChannel
    let timeout: TimeAmount
    
    func setup(channel: any Channel, logger: Logger) -> EventLoopFuture<Value> {
        let deadline = channel.eventLoop.scheduleTask(in: timeout) {
            guard !Self.hasNegotiated(channel) else { return }
            logger.debug("Closing a connection that sent no complete request in time")
            channel.close(promise: nil)
        }
        // Releases the channel at close instead of at the deadline.
        channel.closeFuture.whenComplete { _ in deadline.cancel() }
        do {
            // First, so it sees the shutdown event before any handler of the upgrade channel.
            try channel.pipeline.syncOperations.addHandler(CloseUnnegotiatedOnShutdownHandler(logger: logger), position: .first)
        } catch {
            return channel.eventLoop.makeFailedFuture(error)
        }
        return base.setup(channel: channel, logger: logger)
    }
    
    func handle(value: Value, logger: Logger) async {
        await base.handle(value: value, logger: logger)
    }
    
    /// Whether the pipeline holds an HTTP/1 connection handler or a WebSocket frame encoder.
    /// A pipeline with neither still awaits its first request, so an unknown shape closes at
    /// the deadline.
    ///
    /// Call it on the channel's event loop only: the synchronous pipeline view needs it.
    fileprivate static func hasNegotiated(_ channel: any Channel) -> Bool {
        let pipeline = channel.pipeline.syncOperations
        return (try? pipeline.context(handlerType: HTTPConnectionStateHandler.self)) != nil
            || (try? pipeline.context(handlerType: WebSocketFrameEncoder.self)) != nil
    }
}

/// Closes a connection that has not negotiated when graceful shutdown starts; passes other
/// events on.
///
/// A WebSocket handshake in flight is closed too. Its client reconnects elsewhere either way.
private final class CloseUnnegotiatedOnShutdownHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = NIOAny
    
    private let logger: Logger
    
    init(logger: Logger) {
        self.logger = logger
    }
    
    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        guard event is ChannelShouldQuiesceEvent, !FirstRequestDeadlineChannel.hasNegotiated(context.channel) else {
            context.fireUserInboundEventTriggered(event)
            return
        }
        logger.debug("Closing a connection that sent no complete request before shutdown")
        context.close(promise: nil)
    }
}
