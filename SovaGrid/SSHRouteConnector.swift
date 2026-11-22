// SPDX-License-Identifier: MIT
// SovaGrid — Copyright (C) 2026 Jigokuraku01

import Crypto
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

typealias SSHHostReview = (String, String, @escaping (Bool) -> Void) -> Void

struct SSHRouteConnection {
    let transport: Channel
    let ssh: NIOSSHHandler
    let origin: SocketAddress
    let peer: SSHJumpHost
}

enum SSHRouteConnector {
    private struct Login {
        let peer: SSHJumpHost
        let credentials: ClientAuthDelegate
        let pin: HostKeyDelegate
    }

    /// The entry TCP channel owns the forwarded channels and their nested SSH
    /// clients. Closing the entry closes the entire path, including during setup.
    static func connect(
        _ peers: [SSHJumpHost], group: MultiThreadedEventLoopGroup,
        review: @escaping SSHHostReview, started: @escaping (Channel) -> Void,
        failure: @escaping (Error) -> Void
    ) throws -> EventLoopFuture<SSHRouteConnection> {
        guard !peers.isEmpty, peers.count <= SSHServer.maximumHops + 1,
              Set(peers.map(\.id)).count == peers.count, peers.allSatisfy({
            !$0.host.isEmpty && !$0.username.isEmpty && (1...65535).contains($0.port)
        }) else { throw SSHRouteError.invalidRoute }

        let logins = try peers.map { peer in
            Login(peer: peer, credentials: try credentials(for: peer),
                  pin: HostKeyDelegate(id: peer.id, address: peer.address, challenge: review))
        }
        let entry = logins[0]
        let bootstrap = ClientBootstrap(group: group)
            .channelInitializer { channel in
                configure(channel, login: entry, forwarded: false, failure: failure)
            }
            .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
        return bootstrap.connect(host: entry.peer.host, port: entry.peer.port).flatMap { root in
            started(root)
            guard let origin = root.localAddress else {
                root.close(promise: nil)
                return root.eventLoop.makeFailedFuture(SSHRouteError.addressUnavailable)
            }
            return root.pipeline.handler(type: NIOSSHHandler.self).flatMap { handler in
                let connection = SSHRouteConnection(transport: root, ssh: handler, origin: origin, peer: entry.peer)
                return openNext(logins.dropFirst(), from: connection, failure: failure)
            }.flatMapError { error in
                // Preserve the pin or authentication error before the close event.
                failure(error)
                root.close(promise: nil)
                return root.eventLoop.makeFailedFuture(error)
            }
        }
    }

    private static func openNext(
        _ remaining: ArraySlice<Login>, from connection: SSHRouteConnection,
        failure: @escaping (Error) -> Void
    ) -> EventLoopFuture<SSHRouteConnection> {
        let loop = connection.transport.eventLoop
        guard connection.transport.isActive else { return loop.makeFailedFuture(SSHRouteError.disconnected) }
        guard let next = remaining.first else { return loop.makeSucceededFuture(connection) }
        let endpoint = SSHChannelType.DirectTCPIP(targetHost: next.peer.host, targetPort: next.peer.port,
                                                  originatorAddress: connection.origin)
        let child = loop.makePromise(of: Channel.self)
        connection.ssh.createChannel(child, channelType: .directTCPIP(endpoint)) { channel, type in
            guard case .directTCPIP = type else { return loop.makeFailedFuture(SSHRouteError.invalidRoute) }
            return configure(channel, login: next, forwarded: true, failure: failure)
        }
        return child.futureResult.flatMapErrorThrowing { error in
            if let response = error as? NIOSSHError, response.type == .channelSetupRejected {
                throw SSHRouteError.forwardingRejected(via: connection.peer.address, destination: next.peer.address)
            }
            throw error
        }.flatMap { channel in
            channel.pipeline.handler(type: NIOSSHHandler.self).flatMap { handler in
                let nested = SSHRouteConnection(transport: channel, ssh: handler, origin: connection.origin,
                                                peer: next.peer)
                return openNext(remaining.dropFirst(), from: nested, failure: failure)
            }
        }
    }

    private static func configure(
        _ channel: Channel, login: Login, forwarded: Bool, failure: @escaping (Error) -> Void
    ) -> EventLoopFuture<Void> {
        channel.eventLoop.makeCompletedFuture {
            let ssh = NIOSSHHandler(
                role: .client(.init(userAuthDelegate: login.credentials, serverAuthDelegate: login.pin)),
                allocator: channel.allocator, inboundChildChannelInitializer: nil)
            if forwarded { try channel.pipeline.syncOperations.addHandler(SSHStreamWrapper()) }
            try channel.pipeline.syncOperations.addHandler(ssh)
            try channel.pipeline.syncOperations.addHandler(SSHRouteErrors(failure: failure))
        }
    }

    private static func credentials(for peer: SSHJumpHost) throws -> ClientAuthDelegate {
        switch peer.auth {
        case .password:
            guard let password = KeychainStore.string(for: KeychainStore.passwordAccount(peer.id)) else {
                throw SSHSessionError.missingSecret(address: peer.address)
            }
            return ClientAuthDelegate(username: peer.username, password: password, privateKey: nil)
        case .ed25519:
            guard let raw = KeychainStore.data(for: KeychainStore.keyAccount(peer.id)),
                  let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
                throw SSHSessionError.missingSecret(address: peer.address)
            }
            return ClientAuthDelegate(username: peer.username, password: nil,
                                      privateKey: NIOSSHPrivateKey(ed25519Key: key))
        }
    }
}

private final class SSHRouteErrors: ChannelInboundHandler {
    typealias InboundIn = Any
    let failure: (Error) -> Void

    init(failure: @escaping (Error) -> Void) { self.failure = failure }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        failure(error)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        failure(SSHRouteError.disconnected)
        context.fireChannelInactive()
    }
}
