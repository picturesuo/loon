// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import XCTest

/// Runs `scripts/make-signing-certificate.sh`, which makes the self-made certificate Loon's releases are signed with
/// so that people's permissions survive updates, with the real LibreSSL `openssl` and a `security`
/// stand-in on a scratch PATH that records each call and answers for a scratch keychain file, so no real keychain
/// is read or changed.
final class SigningCertificateScriptTests: XCTestCase {
    private static let passphrase = "correct horse battery staple"

    /// The certificate is for code signing only, valid for 30 years, its key goes to the keychain for codesign
    /// alone, the backup opens with the passphrase and holds that same key and certificate, and the passphrase is
    /// on no command line.
    func testItMakesALongLivedCodeSigningCertificateAndAnEncryptedBackup() throws {
        let fixture = try Fixture(test: self)
        let result = try fixture.make(["--backup", fixture.backup.path])
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(result.output.contains("SHA-256 fingerprint"), result.output)

        let unpacked = fixture.scratch.appending(path: "unpacked.pem")
        let open = try run("/usr/bin/openssl", ["pkcs12", "-in", fixture.backup.path, "-passin", "env:BACKUP", "-nodes", "-out", unpacked.path],
                           environment: ["BACKUP": Self.passphrase])
        XCTAssertEqual(open.status, 0, open.output)
        let wrong = try run("/usr/bin/openssl", ["pkcs12", "-in", fixture.backup.path, "-passin", "env:BACKUP", "-nodes", "-out", "/dev/null"],
                            environment: ["BACKUP": "another passphrase"])
        XCTAssertNotEqual(wrong.status, 0, "the backup is encrypted")

        let text = try run("/usr/bin/openssl", ["x509", "-in", unpacked.path, "-noout", "-text"]).output
        XCTAssertTrue(text.contains("Subject: CN=Loon Release Signing"), text)
        XCTAssertTrue(text.contains("X509v3 Extended Key Usage: critical\n                Code Signing"), text)
        XCTAssertTrue(text.contains("CA:FALSE"), text)
        let dates = try run("/usr/bin/openssl", ["x509", "-in", unpacked.path, "-noout", "-startdate", "-enddate"]).output
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "MMM d HH:mm:ss yyyy 'GMT'"
        let parsed = dates.split(separator: "\n").compactMap { line -> Date? in
            line.split(separator: "=", maxSplits: 1).last.map { formatter.date(from: $0.replacingOccurrences(of: "  ", with: " ")) } ?? nil
        }
        XCTAssertEqual(parsed.count, 2, dates)
        if parsed.count == 2 {
            XCTAssertGreaterThanOrEqual(parsed[1].timeIntervalSince(parsed[0]), 30 * 365 * 86_400, dates)
        }

        let imports = try fixture.calls().filter { $0.first == "import" }
        XCTAssertEqual(imports.count, 2, "\(imports)")
        let keyImport = try XCTUnwrap(imports.first { $0.contains("priv") })
        XCTAssertEqual(keyImport.firstIndex(of: "-T").map { keyImport[$0 + 1] }, "/usr/bin/codesign", "\(keyImport)")
        XCTAssertEqual(keyImport.firstIndex(of: "-k").map { keyImport[$0 + 1] }, fixture.keychain.path, "\(keyImport)")
        let importedKey = try XCTUnwrap(fixture.imported.first { $0.contains("PRIVATE KEY") })
        let backupKey = try run("/usr/bin/openssl", ["pkey", "-in", unpacked.path, "-pubout"]).output
        let keychainKey = try fixture.publicKey(ofPEM: importedKey)
        XCTAssertFalse(backupKey.isEmpty)
        XCTAssertEqual(keychainKey, backupKey, "the backup holds the key the keychain got")

        let calls = try fixture.calls()
        XCTAssertFalse(calls.joined().joined().contains(Self.passphrase), "the passphrase is on no command line")
        XCTAssertEqual(Set(calls.compactMap(\.first)), ["default-keychain", "find-certificate", "import", "find-identity"],
                       "no trust setting or other keychain change")
    }

    /// A keychain that already holds a certificate of that name is refused before anything is made, so a second
    /// certificate never splits the releases' signer.
    func testAKeychainThatHoldsTheCertificateIsRefused() throws {
        let fixture = try Fixture(test: self)
        let result = try fixture.make(["--backup", fixture.backup.path], existing: true)
        XCTAssertEqual(result.status, 73, result.output)
        XCTAssertTrue(result.output.contains("already holds a certificate named 'Loon Release Signing'"), result.output)
        XCTAssertFalse(try fixture.calls().contains { $0.first == "import" })
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.backup.path))
    }

    /// Without a backup file, or without a passphrase of 12 characters or more, nothing is made.
    func testItNeedsABackupFileAndAPassphrase() throws {
        let fixture = try Fixture(test: self)
        let noBackup = try fixture.make([])
        XCTAssertEqual(noBackup.status, 64, noBackup.output)
        XCTAssertTrue(noBackup.output.contains("--backup FILE.p12 is required"), noBackup.output)

        let short = try fixture.make(["--backup", fixture.backup.path], passphrase: "short")
        XCTAssertEqual(short.status, 64, short.output)
        XCTAssertTrue(short.output.contains("LOON_SIGNING_BACKUP_PASSPHRASE"), short.output)

        try Data("kept".utf8).write(to: fixture.backup)
        let existing = try fixture.make(["--backup", fixture.backup.path])
        XCTAssertEqual(existing.status, 73, existing.output)
        XCTAssertEqual(try String(contentsOf: fixture.backup, encoding: .utf8), "kept", "an existing backup is never replaced")
        XCTAssertEqual(try fixture.calls(), [], "nothing reached the keychain")
    }

    fileprivate func run(_ tool: String, _ arguments: [String], environment: [String: String]? = nil) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        if let environment { process.environment = environment }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// A scratch folder with the script, a scratch keychain file and a `security` stand-in that records its calls
    /// to `calls.log` and keeps a copy of each file it is asked to import.
    private struct Fixture {
        let test: SigningCertificateScriptTests
        let scratch: URL
        let bin: URL
        var keychain: URL { scratch.appending(path: "scratch.keychain-db") }
        var backup: URL { scratch.appending(path: "Loon Release Signing.p12") }
        private var callLog: URL { scratch.appending(path: "calls.log") }
        private var importedFolder: URL { scratch.appending(path: "imported") }
        private var script: URL { scratch.appending(path: "make-signing-certificate.sh") }

        init(test: SigningCertificateScriptTests) throws {
            self.test = test
            let fm = FileManager.default
            scratch = fm.temporaryDirectory.appending(path: "loon-signing-\(UUID().uuidString)", directoryHint: .isDirectory)
            bin = scratch.appending(path: "bin")
            try fm.createDirectory(at: bin, withIntermediateDirectories: true)
            let scratch = scratch
            test.addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }
            try fm.createDirectory(at: importedFolder, withIntermediateDirectories: true)
            try Data().write(to: keychain)

            let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
            try fm.copyItem(at: source.appending(path: "scripts/make-signing-certificate.sh"), to: script)
            let security = bin.appending(path: "security")
            try Data("""
                #!/bin/bash
                command="$1"; shift
                printf '%s' "$command" >> '\(callLog.path)'; printf '\\t%s' "$@" >> '\(callLog.path)'; echo >> '\(callLog.path)'
                case "$command" in
                  default-keychain) echo '    "\(keychain.path)"' ;;
                  find-certificate) [ -n "${STANDIN_EXISTING:-}" ] ;;
                  import) cp "$1" '\(importedFolder.path)'/"$(ls '\(importedFolder.path)' | wc -l | tr -d ' ')" ;;
                  find-identity) echo '  1) 0123456789ABCDEF0123456789ABCDEF01234567 "Loon Release Signing" (CSSMERR_TP_NOT_TRUSTED)'
                    echo '     1 identities found' ;;
                  *) echo "stand-in security: not expected: $command" >&2; exit 1 ;;
                esac
                """.utf8).write(to: security)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: security.path)
        }

        func make(_ arguments: [String], passphrase: String = SigningCertificateScriptTests.passphrase,
                  existing: Bool = false) throws -> (status: Int32, output: String) {
            var environment = ["PATH": "\(bin.path):/usr/bin:/bin", "TMPDIR": scratch.path, "LOON_SIGNING_BACKUP_PASSPHRASE": passphrase]
            if existing { environment["STANDIN_EXISTING"] = "1" }
            return try test.run("/bin/bash", [script.path] + arguments, environment: environment)
        }

        func calls() throws -> [[String]] {
            guard FileManager.default.fileExists(atPath: callLog.path) else { return [] }
            return try String(contentsOf: callLog, encoding: .utf8).split(separator: "\n").map {
                $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            }
        }

        /// The text of each file the stand-in was asked to import.
        var imported: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: importedFolder.path)) ?? []).compactMap {
                try? String(contentsOf: importedFolder.appending(path: $0), encoding: .utf8)
            }
        }

        func publicKey(ofPEM pem: String) throws -> String {
            let file = scratch.appending(path: "imported-key.pem")
            try Data(pem.utf8).write(to: file)
            return try test.run("/usr/bin/openssl", ["pkey", "-in", file.path, "-pubout"]).output
        }
    }
}
