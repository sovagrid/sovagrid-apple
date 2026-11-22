// SPDX-License-Identifier: MIT
// SovaGrid — Copyright (C) 2026 Jigokuraku01

import Crypto
import Foundation
import NIOSSH
import SwiftUI

struct SSHHopInput {
    let host: String
    let port: Int
    let username: String
    let auth: SSHAuthKind
    let password: String
    let privateKey: Data?
}

@MainActor
final class ServerStore: ObservableObject {
    @Published private(set) var servers: [SSHServer] = []
    private let defaultsKey = "sovagrid.ssh.servers.v1"
    // Older clients see their existing profiles and cannot open a saved chain
    // as a direct connection when this app is downgraded.
    private let routesKey = "sovagrid.ssh.routes.v1"

    init() {
        servers = load(defaultsKey).filter { $0.hops == nil }
            + load(routesKey).filter { $0.hops != nil && $0.jump == nil }
    }

    func add(name: String, host: String, port: Int, username: String, auth: SSHAuthKind, password: String,
             jumpHost: String = "", jumpPort: Int = 22, jumpUsername: String = "",
             jumpAuth: SSHAuthKind = .password, jumpPassword: String = "",
             targetPrivateKey: Data? = nil, jumpPrivateKey: Data? = nil,
             additionalHops: [SSHHopInput] = []) throws {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, !trimmedUser.isEmpty, (1...65535).contains(port) else {
            throw ServerStoreError.invalidAddress
        }
        guard auth != .password || !password.isEmpty else { throw ServerStoreError.emptyPassword }
        let first = SSHHopInput(host: jumpHost, port: jumpPort, username: jumpUsername, auth: jumpAuth,
                                password: jumpPassword, privateKey: jumpPrivateKey)
        let hasJump = !jumpHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard (hasJump || additionalHops.isEmpty), additionalHops.count < SSHServer.maximumHops
        else { throw SSHRouteError.invalidRoute }
        let inputs = hasJump ? [first] + additionalHops : []
        let hops = try inputs.map { try hop(from: $0) }
        let server = SSHServer(id: UUID(), name: name.isEmpty ? trimmedHost : name, host: trimmedHost,
                               port: port, username: trimmedUser, auth: auth,
                               jump: hops.count == 1 ? hops[0] : nil, hops: hops.count > 1 ? hops : nil)
        do {
            try saveCredentials(for: server.id, auth: auth, password: password, privateKey: targetPrivateKey)
            for (hop, input) in zip(hops, inputs) {
                try saveCredentials(for: hop.id, auth: hop.auth, password: input.password, privateKey: input.privateKey)
            }
            servers.append(server)
            persist()
        } catch {
            removeCredentials(for: server)
            throw error
        }
    }

    func remove(at offsets: IndexSet) {
        for index in offsets {
            removeCredentials(for: servers[index])
        }
        servers.remove(atOffsets: offsets)
        persist()
    }

    func publicKey(for server: SSHServer) -> String? {
        guard server.auth == .ed25519,
              let raw = KeychainStore.data(for: KeychainStore.keyAccount(server.id)),
              let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { return nil }
        return String(openSSHPublicKey: NIOSSHPrivateKey(ed25519Key: key).publicKey)
    }

    func jumpPublicKey(for server: SSHServer) -> String? {
        guard let jump = server.intermediates.first, jump.auth == .ed25519,
              let raw = KeychainStore.data(for: KeychainStore.keyAccount(jump.id)),
              let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { return nil }
        return String(openSSHPublicKey: NIOSSHPrivateKey(ed25519Key: key).publicKey)
    }

    private func persist() {
        let encoder = JSONEncoder()
        guard let legacy = try? encoder.encode(servers.filter { $0.hops == nil }),
              let routed = try? encoder.encode(servers.filter { $0.hops != nil }) else { return }
        UserDefaults.standard.set(legacy, forKey: defaultsKey)
        UserDefaults.standard.set(routed, forKey: routesKey)
    }

    private func load(_ key: String) -> [SSHServer] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([SSHServer].self, from: data)) ?? []
    }

    private func hop(from input: SSHHopInput) throws -> SSHJumpHost {
        let host = input.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let username = input.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !username.isEmpty, (1...65535).contains(input.port) else {
            throw ServerStoreError.invalidJumpAddress
        }
        guard input.auth != .password || !input.password.isEmpty else { throw ServerStoreError.emptyJumpPassword }
        return SSHJumpHost(id: UUID(), host: host, port: input.port, username: username, auth: input.auth)
    }

    private func saveCredentials(for id: UUID, auth: SSHAuthKind, password: String, privateKey: Data?) throws {
        switch auth {
        case .password:
            try KeychainStore.set(password, for: KeychainStore.passwordAccount(id))
        case .ed25519:
            try KeychainStore.set(try privateKeyData(privateKey), for: KeychainStore.keyAccount(id))
        }
    }

    private func removeCredentials(for profile: SSHServer) {
        for id in [profile.id] + profile.intermediates.map(\.id) {
            KeychainStore.remove(KeychainStore.passwordAccount(id))
            KeychainStore.remove(KeychainStore.keyAccount(id))
            KeychainStore.remove(KeychainStore.pinAccount(id))
        }
    }

    private func privateKeyData(_ imported: Data?) throws -> Data {
        guard let imported else { throw ServerStoreError.missingPrivateKey }
        guard imported.count == 32,
              (try? Curve25519.Signing.PrivateKey(rawRepresentation: imported)) != nil else {
            throw ServerStoreError.invalidPrivateKey
        }
        return imported
    }
}

enum ServerStoreError: LocalizedError {
    case invalidAddress
    case emptyPassword
    case invalidJumpAddress
    case emptyJumpPassword
    case missingPrivateKey
    case invalidPrivateKey

    var errorDescription: String? {
        switch self {
        case .invalidAddress: return "Укажите адрес, пользователя и порт от 1 до 65535."
        case .emptyPassword: return "Введите SSH-пароль."
        case .invalidJumpAddress: return "Для промежуточного SSH-сервера укажите адрес, пользователя и порт от 1 до 65535."
        case .emptyJumpPassword: return "Введите SSH-пароль промежуточного сервера."
        case .missingPrivateKey: return "Создайте или выберите SSH-ключ до сохранения профиля."
        case .invalidPrivateKey: return "Импортированный ключ Ed25519 повреждён. Выберите файл снова."
        }
    }
}
