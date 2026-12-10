// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Security

/// A TLS identity for HTTPS `FixtureServer`s: a self-signed certificate for localhost, 127.0.0.1 and any
/// further `names`, made
/// for this run and held in memory only, never added to a keychain or trusted by the system. A client
/// trusts it only by naming `certificate` as an anchor.
struct FixtureCertificate: @unchecked Sendable {
    let identity: SecIdentity
    let certificate: SecCertificate

    /// Made by the system's openssl in a temporary folder that is removed before returning.
    init(names: [String] = []) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "loon-fixture-certificate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = folder.appending(path: "key.pem").path, cert = folder.appending(path: "cert.pem").path
        let bundle = folder.appending(path: "identity.p12"), config = folder.appending(path: "openssl.cnf")
        try """
        [req]
        distinguished_name = name
        x509_extensions = ext
        prompt = no
        [name]
        CN = localhost
        [ext]
        subjectAltName = DNS:localhost,IP:127.0.0.1\(names.map { ",DNS:\($0)" }.joined())
        basicConstraints = critical,CA:TRUE
        keyUsage = critical,digitalSignature,keyCertSign
        extendedKeyUsage = serverAuth
        """.write(to: config, atomically: true, encoding: .utf8)
        try Self.openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-config", config.path,
                          "-keyout", key, "-out", cert])
        // Apple's PKCS#12 reader wants a password.
        try Self.openssl(["pkcs12", "-export", "-inkey", key, "-in", cert, "-out", bundle.path, "-passout", "pass:fixture"])
        var items: CFArray?
        let options = [kSecImportExportPassphrase: "fixture", kSecImportToMemoryOnly: true] as CFDictionary
        let status = SecPKCS12Import(try Data(contentsOf: bundle) as CFData, options, &items)
        guard status == errSecSuccess, let first = (items as? [[CFString: Any]])?.first,
              let value = first[kSecImportItemIdentity], CFGetTypeID(value as CFTypeRef) == SecIdentityGetTypeID() else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        identity = value as! SecIdentity
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else {
            throw URLError(.clientCertificateRejected)
        }
        self.certificate = certificate
    }

    private static func openssl(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/openssl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
    }
}
