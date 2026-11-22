// SPDX-License-Identifier: MIT
// SovaGrid — Copyright (C) 2026 Jigokuraku01

import Foundation

@main
enum PanelEndpointTests {
    static func main() {
        let target = SSHServer(id: UUID(), name: "target", host: "127.0.0.1", port: 2200,
                               username: "target-user", auth: .ed25519,
                               jump: SSHJumpHost(id: UUID(), host: "gateway.example", port: 22,
                                                 username: "gateway-user", auth: .password))
        precondition(PanelEndpoint.entry.address(for: target) == "gateway-user@gateway.example:22")
        precondition(PanelEndpoint.target.address(for: target) == "target-user@127.0.0.1:2200")
        precondition(!PanelEndpoint.entry.usesNestedSSH(for: target))
        precondition(PanelEndpoint.target.usesNestedSSH(for: target))

        var direct = target
        direct.jump = nil
        precondition(PanelEndpoint.entry.address(for: direct) == direct.address)
        precondition(PanelEndpoint.target.address(for: direct) == direct.address)
        precondition(!PanelEndpoint.entry.usesNestedSSH(for: direct))
        precondition(!PanelEndpoint.target.usesNestedSSH(for: direct))

        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let legacy = try! encoder.encode(target)
        let restored = try! decoder.decode(SSHServer.self, from: legacy)
        precondition(restored.hops == nil && restored.jump == target.jump)
        precondition(try! restored.route().map(\.id) == [target.jump!.id, target.id])

        let relay = SSHJumpHost(id: UUID(), host: "relay.local", port: 2222,
                                username: "relay-user", auth: .ed25519)
        var chain = direct
        chain.hops = [target.jump!, relay]
        let roundTrip = try! decoder.decode(SSHServer.self, from: encoder.encode(chain))
        precondition(roundTrip == chain)
        precondition(try! chain.route().map(\.id) == [target.jump!.id, relay.id, target.id])
        precondition(try! chain.route(to: .entry).map(\.id) == [target.jump!.id])
        precondition(PanelEndpoint.target.address(for: chain) == target.address)
        precondition(PanelEndpoint.entry.address(for: chain) == target.jump!.address)
        precondition(PanelEndpoint.target.usesNestedSSH(for: chain))

        var invalid = chain
        invalid.jump = target.jump
        precondition((try? invalid.route()) == nil)
        invalid.jump = nil
        invalid.hops = [relay, relay]
        precondition((try? invalid.route()) == nil)
        invalid.hops = (0...SSHServer.maximumHops).map { _ in
            SSHJumpHost(id: UUID(), host: relay.host, port: relay.port, username: relay.username, auth: relay.auth)
        }
        precondition((try? invalid.route(to: .entry)) == nil)
        print("SSH routes: direct, legacy jump, ordered chain and rejection cases passed")
    }
}
