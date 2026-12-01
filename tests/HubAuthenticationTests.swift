// SPDX-License-Identifier: MIT
// SovaGrid — Copyright (C) 2026 Jigokuraku01

import Foundation

@main
enum HubAuthenticationTests {
    static func main() throws {
        let decoder = JSONDecoder()
        let challengeID = String(repeating: "a", count: 43)
        let challenge = #"{"challenge":{"id":"\#(challengeID)","expires_at":1800000000,"methods":["totp","recovery_code"]}}"#
        guard case .challenge(let value) = try decoder.decode(HubAuthenticationReply.self, from: Data(challenge.utf8)) else {
            preconditionFailure("A protected account did not require a second factor")
        }
        precondition(value.id == challengeID)
        precondition(value.methods == [.totp, .recoveryCode])
        for reply in [
            #"{"token":"fixture-session"}"#,
            #"{"token":"fixture-session","user":{"id":"fixture-user","username":"reader","role":"viewer","enabled":true}}"#,
        ] {
            guard case .session(let session) = try decoder.decode(HubAuthenticationReply.self, from: Data(reply.utf8)) else {
                preconditionFailure("A normal session became an MFA challenge")
            }
            precondition(session.token == "fixture-session")
        }
        for invalid in [
            #"{"challenge":null}"#,
            #"{"challenge":{"id":"short","expires_at":1800000000,"methods":["totp","recovery_code"]}}"#,
            challenge.replacingOccurrences(of: "1800000000", with: "0"),
            challenge.replacingOccurrences(of: #"["totp","recovery_code"]"#, with: #"["totp","totp"]"#),
            challenge.replacingOccurrences(of: #"["totp","recovery_code"]"#, with: #"["totp","future_method"]"#),
            challenge.replacingOccurrences(of: #"{"challenge""#, with: #"{"token":"bypass","challenge""#),
            #"{"token":""}"#,
            #"{"user":{"id":"fixture-user","username":"reader","role":"viewer","enabled":true}}"#,
        ] {
            do {
                _ = try decoder.decode(HubAuthenticationReply.self, from: Data(invalid.utf8))
                preconditionFailure("Malformed login reply was accepted")
            } catch is DecodingError {}
        }
        precondition(HubMfaMethod.totp.accepts("123456"))
        for code in ["12345", "1234567", "１２３４５６", "123 56", " 123456"] {
            precondition(!HubMfaMethod.totp.accepts(code))
        }
        precondition(HubMfaMethod.recoveryCode.accepts(String(repeating: "a", count: 32)))
        precondition(HubMfaMethod.recoveryCode.accepts("A1B2C3D4-A1B2C3D4-A1B2C3D4-A1B2C3D4"))
        precondition(!HubMfaMethod.recoveryCode.accepts("123456"))
        print("Hub authentication: protected accounts, ordinary sessions, code formats and malformed reply rejection passed.")
    }
}
