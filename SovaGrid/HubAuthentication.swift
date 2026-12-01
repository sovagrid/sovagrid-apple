// SPDX-License-Identifier: MIT
// SovaGrid — Copyright (C) 2026 Jigokuraku01

import Foundation

// Hub API calls carry passwords, challenge codes or bearer tokens. Their
// destination must remain the address entered by the user.
final class HubRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum HubMfaMethod: String, CaseIterable, Identifiable, Decodable {
    case totp
    case recoveryCode = "recovery_code"

    var id: String { rawValue }
    var title: String { self == .totp ? "Приложение-аутентификатор" : "Резервный код" }
    var codeLabel: String { self == .totp ? "Код из приложения" : "Резервный код" }

    func accepts(_ code: String) -> Bool {
        let pattern = self == .totp ? "^[0-9]{6}$" : "^(?:[0-9a-f]{32}|[0-9a-f]{8}(?:-[0-9a-f]{8}){3})$"
        return code.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

struct HubLoginChallenge: Decodable {
    let id: String
    let expiresAt: Int64
    let methods: [HubMfaMethod]

    private enum CodingKeys: String, CodingKey { case id, expiresAt = "expires_at", methods }

    init(from decoder: Decoder) throws {
        let value = try decoder.container(keyedBy: CodingKeys.self)
        id = try value.decode(String.self, forKey: .id)
        expiresAt = try value.decode(Int64.self, forKey: .expiresAt)
        methods = try value.decode([HubMfaMethod].self, forKey: .methods)
        guard id.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil,
              expiresAt > 0, methods.count == 2, Set(methods) == Set(HubMfaMethod.allCases) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Invalid Hub login challenge"))
        }
    }
}

enum HubAuthenticationReply: Decodable {
    case challenge(HubLoginChallenge)
    case session(HubSessionReply)

    private enum CodingKeys: String, CodingKey { case challenge, token, user }

    init(from decoder: Decoder) throws {
        let value = try decoder.container(keyedBy: CodingKeys.self)
        if value.contains(.challenge) {
            guard !value.contains(.token), !value.contains(.user) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "A login challenge must not contain a session"))
            }
            self = .challenge(try value.decode(HubLoginChallenge.self, forKey: .challenge))
        } else {
            let reply = try HubSessionReply(from: decoder)
            guard let token = reply.token, !token.isEmpty else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Missing Hub session token"))
            }
            self = .session(reply)
        }
    }
}
