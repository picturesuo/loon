// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation
import LocalAuthentication
import XCTest
@testable import LoonBrowser

/// The key behind each passkey, and the file that keeps it.
@MainActor
final class PasskeyKeyTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "loon-passkeys-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Intent, from the approved plan: "A test confirms the key refuses to sign with no finger. No test raises a Touch ID
    /// box." The key is made exactly as the app makes one; its context may show nothing, so macOS can only refuse.
    func testAKeyRefusesToSignWithoutAPerson() async throws {
        try XCTSkipUnless(PasskeyKey.isAvailable, "this Mac has no Secure Enclave")
        var key = PasskeyKey()
        key.confirm = { context, _, _ in context.interactionNotAllowed = true }
        let made = try await key.make(context: LAContext(), reason: "")
        do {
            _ = try await key.sign(Data("message".utf8), with: made.sealed, context: LAContext(), reason: "")
            XCTFail("it signed without a person")
        } catch {
            XCTAssertEqual((error as NSError).domain, LAError.errorDomain, "\(error)")
            XCTAssertEqual((error as NSError).code, LAError.notInteractive.rawValue, "macOS wanted to ask: \(error)")
        }

        // The same steps with a key that needs nobody do sign, so the refusal above is the person's part.
        key.needsPerson = false
        let open = try await key.make(context: LAContext(), reason: "")
        let signature = try await key.sign(Data("message".utf8), with: open.sealed, context: LAContext(), reason: "")
        XCTAssertTrue(open.publicKey.isValidSignature(try .init(derRepresentation: signature), for: Data("message".utf8)))
    }

    private func passkey(_ site: String, _ account: String) -> Passkey {
        Passkey(id: Data(account.utf8), site: site, userID: Data("id-\(account)".utf8), account: account,
                created: Date(timeIntervalSince1970: 1_780_000_000), key: Data([1, 2, 3]))
    }

    /// Intent, from the approved plan: each profile keeps its passkeys in its own folder, for the person's own account
    /// only (mode 0600).
    func testTheFileKeepsPasskeysForThePersonsAccountOnly() throws {
        let store = PasskeyStore(folder: folder)
        XCTAssertEqual(try store.passkeys(), [], "none before the first")
        let first = passkey("example.com", "sam"), second = passkey("example.com", "alex"), third = passkey("example.org", "sam")
        for passkey in [first, second, third] { try store.add(passkey) }
        XCTAssertEqual(try PasskeyStore(folder: folder).passkeys(), [first, second, third])
        let mode = try FileManager.default.attributesOfItem(atPath: store.file.path(percentEncoded: false))[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)

        // As WebAuthn asks, a new passkey replaces the one for the same account on the same site, and no other.
        let again = Passkey(id: Data("new".utf8), site: first.site, userID: first.userID, account: "sam", created: first.created, key: Data([4]))
        try store.add(again)
        XCTAssertEqual(try store.passkeys(), [second, third, again])
        try store.remove(second.id)
        XCTAssertEqual(try store.passkeys(), [third, again])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)), ["Passkeys.json"],
                       "nothing half-written stays")
    }

    /// Losing the file loses every passkey in it, so one Loon cannot read (a newer Loon's, or a damaged one) is never
    /// written over.
    func testAFileLoonCannotReadIsLeftAlone() throws {
        let store = PasskeyStore(folder: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for text in ["not JSON", #"{"version": 2, "passkeys": []}"#] {
            try Data(text.utf8).write(to: store.file)
            XCTAssertThrowsError(try store.passkeys())
            XCTAssertThrowsError(try store.add(passkey("example.com", "sam")))
            XCTAssertThrowsError(try store.remove(Data("sam".utf8)))
            XCTAssertEqual(try String(contentsOf: store.file, encoding: .utf8), text)
        }
    }

    /// The site chooses the account's name, which Loon shows in its own prompt and Settings: it cannot reorder or hide
    /// text there, or fill the prompt.
    func testAnAccountsNameIsTidiedForShowing() {
        XCTAssertEqual(PasskeyStore.shownName(" sam@example.com\n"), "sam@example.com")
        XCTAssertEqual(PasskeyStore.shownName("sam\u{202E}moc.knab\u{2066}\u{200B}\r\nOK"), "sammoc.knabOK")
        XCTAssertEqual(PasskeyStore.shownName("Zoë 山田"), "Zoë 山田")
        XCTAssertEqual(PasskeyStore.shownName(String(repeating: "a", count: 65)), String(repeating: "a", count: 63) + "…")
    }
}
