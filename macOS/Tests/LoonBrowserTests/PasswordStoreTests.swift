// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation
import Security
import XCTest
@testable import LoonBrowser

/// Intent, from the approved plan for Loon's own password manager: "one AES-256-GCM file per profile beside
/// Passkeys.json, written as PasskeyStore writes", and "hidden tests never touch the real Keychain", so these keep
/// their keys in memory.
final class PasswordStoreTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "loon-passwords-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private static let origin = PasswordOrigin(text: "https://accounts.example.com")!

    func testWhatIsSavedReadsBackAndTheFileHoldsNoneOfItInTheClear() throws {
        let keys = PasswordKeys.memory(), profile = UUID()
        let store = PasswordStore(folder: folder, profile: profile, keys: keys)
        XCTAssertEqual(try store.contents(), PasswordStore.Contents(), "no file reads as nothing")
        XCTAssertNil(try keys.key(profile, false), "and asks for no key")

        try store.save(user: "sam@example.com", password: "correct horse battery", for: Self.origin)
        try store.save(user: "sam@example.com", password: "a newer one", for: Self.origin)
        try store.save(user: "alex", password: "another", for: Self.origin)
        try store.setNever("example.org")
        let logins = try store.contents().logins
        XCTAssertEqual(logins.map(\.user), ["sam@example.com", "alex"], "one login for each name on an origin")
        XCTAssertEqual(logins.map(\.password), ["a newer one", "another"])
        XCTAssertEqual(logins.map(\.origin), ["https://accounts.example.com", "https://accounts.example.com"])
        XCTAssertEqual(try store.contents().never, ["example.org"])

        let bytes = try Data(contentsOf: store.file)
        for secret in ["sam@example.com", "a newer one", "another", "accounts.example.com", "example.org"] {
            XCTAssertNil(bytes.range(of: Data(secret.utf8)), "“\(secret)” is not in the file")
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: store.file.path(percentEncoded: false))
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(store.file.lastPathComponent, "Passwords.sealed")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)), ["Passwords.sealed"],
                       "nothing left beside it")

        // AES-256-GCM: a 12-byte nonce, the sealed text and a 16-byte tag, under the profile's 32-byte key.
        let key = try XCTUnwrap(try keys.key(profile, false))
        XCTAssertEqual(key.bitCount, 256)
        let box = try AES.GCM.SealedBox(combined: bytes)
        let plain = try AES.GCM.open(box, using: key, authenticating: Data("Loon Passwords 1".utf8))
        XCTAssertNotNil(plain.range(of: Data("a newer one".utf8)))
    }

    func testAFileItsKeyCannotOpenIsNeverWrittenOver() throws {
        let profile = UUID()
        try PasswordStore(folder: folder, profile: profile, keys: .memory()).save(user: "sam", password: "one", for: Self.origin)
        let before = try Data(contentsOf: folder.appending(path: PasswordStore.fileName))
        // The key is gone, as when its Keychain item was deleted, or another one stands in its place.
        for keys in [PasswordKeys.memory(), PasswordKeys(key: { _, _ in SymmetricKey(size: .bits256) }, delete: { _ in })] {
            let store = PasswordStore(folder: folder, profile: profile, keys: keys)
            XCTAssertThrowsError(try store.contents())
            XCTAssertThrowsError(try store.save(user: "sam", password: "two", for: Self.origin))
            XCTAssertThrowsError(try store.setNever("example.com"))
        }
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: PasswordStore.fileName)), before)
    }

    /// Review finding: an edit gave two logins of one origin the same name, two rows in Loon's list nobody could tell
    /// apart. Saving that name is refused and nothing changes.
    func testAnEditCannotGiveTwoLoginsOfAnOriginOneName() throws {
        let store = PasswordStore(folder: folder, profile: UUID(), keys: .memory())
        try store.save(user: "sam@example.com", password: "one", for: Self.origin)
        try store.save(user: "alex", password: "two", for: Self.origin)
        try store.save(user: "alex", password: "three", for: XCTUnwrap(PasswordOrigin(text: "https://shop.example.com")))
        var alex = try XCTUnwrap(try store.contents().logins.first { $0.user == "alex" && $0.origin == Self.origin.text })
        alex.user = "sam@example.com"
        XCTAssertThrowsError(try store.update(alex)) { XCTAssertEqual($0.localizedDescription, "That account is already saved for this site.") }
        XCTAssertEqual(try store.contents().logins.map(\.user).sorted(), ["alex", "alex", "sam@example.com"])
        alex.user = "alex@example.com"
        XCTAssertNoThrow(try store.update(alex), "a name no other login of the origin has")
    }

    /// Review finding: one refused Keychain read became a macOS box on every page. A refusal is kept for the run, and
    /// Try Again in Settings asks once more.
    func testARefusedKeyIsAskedForOnceUntilTryAgain() throws {
        final class Asks: @unchecked Sendable { var count = 0; var refuses = true }
        let asks = Asks(), profile = UUID()
        let keys = PasswordKeys.cached(PasswordKeys(key: { _, _ in
            asks.count += 1
            if asks.refuses { throw PasswordKeyError(status: errSecAuthFailed) }
            return SymmetricKey(size: .bits256)
        }, delete: { _ in }))
        for _ in 0..<3 { XCTAssertThrowsError(try keys.key(profile, false)) }
        XCTAssertEqual(asks.count, 1, "asked once, however many pages want it")
        asks.refuses = false
        keys.retry()
        XCTAssertNotNil(try keys.key(profile, false))
        XCTAssertNotNil(try keys.key(profile, false))
        XCTAssertEqual(asks.count, 2, "Try Again asked once more, and the key it gave is kept")
    }
}

/// Intent, from the approved plan, which keeps the key in the Mac's Keychain as Arc did: the file's key is "one
/// login-Keychain item per profile that Loon creates", which these check through the real Security calls.
final class PasswordKeychainTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "loon-keychain-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private static let origin = PasswordOrigin(text: "https://accounts.example.com")!

    /// The real Security calls, in a keychain file of the test's own, never the login Keychain.
    func testEachProfileHasOneKeychainItemThatLoonMakesReadsAndDeletes() throws {
        let file = folder.appending(path: "scratch.keychain-db")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var searchList: CFArray?
        XCTAssertEqual(SecKeychainCopySearchList(&searchList), errSecSuccess)
        var keychain: SecKeychain?
        let password = "scratch"
        XCTAssertEqual(SecKeychainCreate(file.path(percentEncoded: false), UInt32(password.utf8.count), password, false, nil, &keychain),
                       errSecSuccess)
        let scratch = try XCTUnwrap(keychain)
        defer { SecKeychainDelete(scratch) }

        let keys = PasswordKeys.keychain(scratch), first = UUID(), second = UUID()
        for profile in [first, second] {
            let store = PasswordStore(folder: folder.appending(path: profile.uuidString), profile: profile, keys: keys)
            for index in 0..<3 { try store.save(user: "sam\(index)", password: "secret \(index)", for: Self.origin) }
            XCTAssertEqual(try store.contents().logins.count, 3, "read back through the item's key")
        }
        XCTAssertEqual(try items(in: scratch).map(\.account).sorted(), [first.uuidString, second.uuidString].sorted(),
                       "one item for each profile, none for a password")
        XCTAssertEqual(Set(try items(in: scratch).map(\.service)), [PasswordKeys.service])
        XCTAssertEqual(try items(in: scratch).map(\.size), [32, 32], "each holds a 256-bit key")

        try keys.delete(first)
        XCTAssertEqual(try items(in: scratch).map(\.account), [second.uuidString])
        XCTAssertNil(try keys.key(first, false))
        XCTAssertNoThrow(try keys.delete(first), "deleting a key that is gone is no error")

        var after: CFArray?
        XCTAssertEqual(SecKeychainCopySearchList(&after), errSecSuccess)
        XCTAssertEqual(after as? [SecKeychain], searchList as? [SecKeychain], "the person's keychain list is as it was")
    }

    private func items(in keychain: SecKeychain) throws -> [(service: String, account: String, size: Int)] {
        // A file keychain returns no data for a search of many items (errSecParam), so each item's is read alone.
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecMatchSearchList: [keychain],
                                      kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true]
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return [] }
        XCTAssertEqual(status, errSecSuccess)
        return try XCTUnwrap(found as? [[CFString: Any]]).map { item in
            let service = item[kSecAttrService] as? String ?? "", account = item[kSecAttrAccount] as? String ?? ""
            let one: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecMatchSearchList: [keychain],
                                        kSecAttrService: service, kSecAttrAccount: account,
                                        kSecMatchLimit: kSecMatchLimitOne, kSecReturnData: true]
            var data: CFTypeRef?
            XCTAssertEqual(SecItemCopyMatching(one as CFDictionary, &data), errSecSuccess)
            return (service, account, (data as? Data)?.count ?? 0)
        }
    }
}
