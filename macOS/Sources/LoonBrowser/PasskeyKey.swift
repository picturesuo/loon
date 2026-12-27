// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// A passkey's private key: a P-256 key this Mac's Secure Enclave makes and never gives out. It signs only after
/// macOS has checked the person, by Touch ID or, where that cannot be used, by the Mac's password.
///
/// CryptoKit hands Loon the key sealed for this Secure Enclave, so it needs neither the keychain nor an entitlement.
struct PasskeyKey {
    /// Asks macOS to check the person for a key with this access control, showing its Touch ID box with the reason.
    typealias Confirm = @MainActor (LAContext, SecAccessControl, String) async throws -> Void

    /// Whether keys need the person. Only tests turn it off, so a hidden run can sign with no Touch ID box.
    var needsPerson = true
    var confirm: Confirm = { context, access, reason in
        _ = try await context.evaluateAccessControl(access, operation: .useKeySign, localizedReason: reason)
    }

    static var isAvailable: Bool { SecureEnclave.isAvailable }

    /// Made only on a Mac with a Secure Enclave and usable only while it is unlocked, never on another Mac.
    private func accessControl() throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        let flags: SecAccessControlCreateFlags = needsPerson ? [.privateKeyUsage, .userPresence] : .privateKeyUsage
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, &error) else {
            throw error?.takeRetainedValue() ?? LAError(.notInteractive)
        }
        return access
    }

    /// Checks the person, then makes a key.
    @MainActor
    func make(context: LAContext, reason: String) async throws -> (sealed: Data, publicKey: P256.Signing.PublicKey) {
        let access = try accessControl()
        try await confirm(context, access, reason)
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access, authenticationContext: context)
        return (key.dataRepresentation, key.publicKey)
    }

    /// Checks the person, then signs `message` as ES256 with the key sealed in `sealed`.
    @MainActor
    func sign(_ message: Data, with sealed: Data, context: LAContext, reason: String) async throws -> Data {
        try await confirm(context, try accessControl(), reason)
        // The context carries that check to the key, so signing shows no second box. Off the main thread, which the
        // Secure Enclave would otherwise hold up.
        nonisolated(unsafe) let checked = context
        return try await Task.detached {
            try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: sealed, authenticationContext: checked)
                .signature(for: message).derRepresentation
        }.value
    }
}

/// The bytes WebAuthn has the authenticator and the browser write, for Loon's only kind of passkey: ES256, no
/// attestation, the person always checked.
enum PasskeyData {
    enum Ceremony: String { case create = "webauthn.create", get = "webauthn.get" }

    /// `clientDataJSON`, in the exact order of WebAuthn's own serialization, which some sites compare as text.
    /// Neither value needs escaping: the challenge is base64url and the origin a checked host.
    static func clientData(_ ceremony: Ceremony, challenge: Data, page: PasskeyPage) -> Data {
        Data(#"{"type":"\#(ceremony.rawValue)","challenge":"\#(base64URL(challenge))","origin":"\#(page.origin)","crossOrigin":false}"#.utf8)
    }

    /// The authenticator data for `site`; with `credential`, the new passkey's ID and public key too.
    static func authenticatorData(site: String, credential: (id: Data, publicKey: P256.Signing.PublicKey)? = nil) -> Data {
        // User present and user verified, and attested credential data included when there is some.
        let flags: UInt8 = 0x05 | (credential == nil ? 0 : 0x40)
        // The signature counter stays 0, which tells the site that there is none.
        var data = hash(Data(site.utf8))
        data += [flags, 0, 0, 0, 0]
        if let credential {
            // An all-zero AAGUID: the passkey names no maker.
            data += Data(count: 16)
            data += [UInt8(credential.id.count >> 8), UInt8(credential.id.count & 0xff)]
            data += credential.id
            data += coseKey(credential.publicKey)
        }
        return data
    }

    /// The public key as COSE writes it: a CBOR map {1: 2 (EC2), 3: -7 (ES256), -1: 1 (P-256), -2: x, -3: y}.
    private static func coseKey(_ key: P256.Signing.PublicKey) -> Data {
        let point = key.rawRepresentation
        var data = Data([0xa5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20])
        data += point.prefix(32)
        data += [0x22, 0x58, 0x20]
        data += point.suffix(32)
        return data
    }

    /// CBOR {"fmt": "none", "attStmt": {}, "authData": …}. Its data is always 164 bytes long, so one length byte.
    static func attestationObject(authenticatorData: Data) -> Data {
        precondition((24...255).contains(authenticatorData.count))
        var data = Data([0xa3])
        data += [0x63] + Array("fmt".utf8) + [0x64] + Array("none".utf8)
        data += [0x67] + Array("attStmt".utf8) + [0xa0]
        data += [0x68] + Array("authData".utf8) + [0x58, UInt8(authenticatorData.count)]
        data += authenticatorData
        return data
    }

    static func hash(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func data(base64URL text: String) -> Data? {
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }
}
