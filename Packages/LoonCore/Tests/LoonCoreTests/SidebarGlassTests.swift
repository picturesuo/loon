// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// One Neutral or Tinted Glass setting for every space, and spaces saved with the old 0.12 default tint opening
/// as Neutral Glass with their hue kept while any other saved strength survives (the sidebar choices for the
/// quiet glass sidebar). Checks read the raw rows where the model alone cannot tell what the file holds.
@MainActor
@Suite struct SidebarGlassTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    /// The default accent and tint hue, and two of the shell's accent presets.
    static let indigo = RGBAColor(red: 0.36, green: 0.42, blue: 0.95, alpha: 0.12)
    static let teal = RGBAColor(red: 0.17, green: 0.62, blue: 0.56, alpha: 0.24)
    static let orange = RGBAColor(red: 0.89, green: 0.45, blue: 0.2, alpha: 0.12)

    struct Spaces {
        var oldDefault: SpaceID
        var chosen: SpaceID
        var none: SpaceID
        var otherProfile: SpaceID
    }

    /// A library as a build from before the setting saved it: two spaces at the old default strength (one in a
    /// second profile), one at a strength chosen on the slider, one with none. The file keeps this build's schema;
    /// only the missing `sidebar_glass` and `sidebar_tint` rows mark it as saved before the setting.
    func earlierLibrary() throws -> Spaces {
        let store = try LoonStore(url: dir.database)
        let chosen = SpaceID(), none = SpaceID(), profile = ProfileID(), otherProfile = SpaceID()
        try store.perform([
            .createSpace(id: chosen, profileID: store.profile, name: "Fieldwork", icon: nil,
                         settings: SpaceSettings(accent: Self.teal, tint: Self.teal)),
            .createSpace(id: none, profileID: store.profile, name: "Reading", icon: nil, settings: SpaceSettings()),
            .createProfile(id: profile, name: "Work", firstSpaceID: otherProfile),
        ])
        let oldDefault = store.space
        try store.perform([
            .updateSpaceSettings(oldDefault, SpaceSettings(tint: Self.indigo)),
            .updateSpaceSettings(otherProfile, SpaceSettings(accent: Self.orange, tint: Self.orange)),
        ])
        store.close()
        #expect(try RawDatabase(dir.database).execute(
            "DELETE FROM meta WHERE key IN ('sidebar_glass', 'sidebar_tint')") == SQLITE_OK)
        return Spaces(oldDefault: oldDefault, chosen: chosen, none: none, otherProfile: otherProfile)
    }

    func storedTint(_ space: SpaceID) throws -> String? {
        try RawDatabase(dir.database).text("SELECT tint FROM spaces WHERE id = '\(space)'")
    }

    func storedGlass() throws -> String? {
        try RawDatabase(dir.database).text("SELECT value FROM meta WHERE key = 'sidebar_glass'")
    }

    @Test func anEarlierLibraryOpensNeutralWithOnlyTheOldDefaultStrengthRetired() throws {
        let spaces = try earlierLibrary()
        #expect(try storedTint(spaces.oldDefault) == "0.36 0.42 0.95 0.12")
        let schema = try RawDatabase(dir.database).scalar("PRAGMA user_version")

        let store = try LoonStore(url: dir.database)
        #expect(store.sidebarGlass == .neutral)
        let tint = { (id: SpaceID) in store.state.spaces[id]?.settings.tint }
        #expect(tint(spaces.oldDefault) == RGBAColor(red: 0.36, green: 0.42, blue: 0.95, alpha: 0), "hue kept, strength retired")
        #expect(tint(spaces.otherProfile) == RGBAColor(red: 0.89, green: 0.45, blue: 0.2, alpha: 0), "in every profile")
        #expect(tint(spaces.chosen) == Self.teal, "a chosen strength survives")
        #expect(tint(spaces.none) == SpaceSettings().tint, "a space with no strength keeps none")
        store.close()

        #expect(try storedTint(spaces.oldDefault) == "0.36 0.42 0.95 0.0")
        #expect(try storedTint(spaces.otherProfile) == "0.89 0.45 0.2 0.0")
        #expect(try storedTint(spaces.chosen) == "0.17 0.62 0.56 0.24")
        #expect(try storedGlass() == "neutral")
        #expect(try RawDatabase(dir.database).scalar("PRAGMA user_version") == schema, "adopting the setting changes no schema")
    }

    @Test func theOldDefaultIsRetiredOnlyOnce() throws {
        let spaces = try earlierLibrary()
        let store = try LoonStore(url: dir.database)
        // A person picks 0.12 on the slider after the library was adopted: it is theirs now.
        try store.perform(.updateSpaceSettings(spaces.oldDefault, SpaceSettings(tint: Self.indigo)))
        store.close()
        let watcher = try RawDatabase(dir.database)
        let version = watcher.scalar("PRAGMA data_version")

        let reopened = try LoonStore(url: dir.database)
        #expect(watcher.scalar("PRAGMA data_version") == version, "the second open commits nothing")
        #expect(reopened.state.spaces[spaces.oldDefault]?.settings.tint == Self.indigo)
        reopened.close()
        #expect(try storedTint(spaces.oldDefault) == "0.36 0.42 0.95 0.12")
    }

    @Test func oneSettingDrawsEverySpaceAndKeepsEachSpacesStrength() throws {
        let spaces = try earlierLibrary()
        let store = try LoonStore(url: dir.database)
        let rowsBefore = try RawDatabase(dir.database).rows("SELECT * FROM spaces ORDER BY id")
        try store.setSidebarGlass(.tinted)
        #expect(store.sidebarGlass == .tinted)
        let shown = { (id: SpaceID, glass: SidebarGlass) in store.state.spaces[id]?.settings.shownTint(under: glass) }
        #expect(shown(spaces.chosen, .tinted) == Self.teal, "its own strength")
        #expect(shown(spaces.oldDefault, .tinted) == RGBAColor(red: 0.36, green: 0.42, blue: 0.95, alpha: 0.18),
                "no strength of its own shows the default one")
        #expect(shown(spaces.otherProfile, .tinted) == RGBAColor(red: 0.89, green: 0.45, blue: 0.2, alpha: 0.18))
        try store.setSidebarGlass(.neutral)
        for id in [spaces.chosen, spaces.oldDefault, spaces.none, spaces.otherProfile] {
            #expect(shown(id, .neutral)?.alpha == 0)
        }
        try store.setSidebarGlass(.tinted)
        store.close()
        #expect(try RawDatabase(dir.database).rows("SELECT * FROM spaces ORDER BY id") == rowsBefore,
                "switching the glass rewrites no space")
        #expect(try storedGlass() == "tinted")

        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.sidebarGlass == .tinted)
        reopened.close()
    }

    /// A new library has the look accepted for the sidebar look editor: Neutral Glass, and under Tinted Glass hue
    /// 232 at 18 %.
    @Test func aNewLibraryStartsNeutralWithTheAcceptedHueAndStrength() throws {
        let store = try LoonStore(url: dir.database)
        #expect(store.sidebarGlass == .neutral)
        #expect(store.state.selectedSpace.settings.tint.alpha == 0)
        let tinted = store.state.selectedSpace.settings.shownTint(under: .tinted, shared: store.sidebarTint)
        #expect(abs(tinted.hueDegrees - 232) < 1, "hue \(tinted.hueDegrees)")
        #expect(tinted.alpha == 0.18)
        // Saved as the library's look, so a space made before a tint is chosen never becomes it.
        #expect(store.sidebarTint == tinted)
        store.close()
        #expect(try storedGlass() == "neutral")
        #expect(try RawDatabase(dir.database).text("SELECT value FROM meta WHERE key = 'sidebar_tint'") == "0.361 0.44 0.95 0.18")
    }

    /// A library a build with the glass setting but before the shared look saved under Tinted Glass reopens Tinted,
    /// clears no strength, not even 0.12, and draws each space's own tint until a look is chosen.
    @Test func aTintedLibraryWithoutASharedLookKeepsItsGlassAndSpaces() throws {
        let spaces = try earlierLibrary()
        #expect(try RawDatabase(dir.database).execute(
            "INSERT INTO meta (key, value) VALUES ('sidebar_glass', 'tinted')") == SQLITE_OK)
        let ids = [spaces.oldDefault, spaces.chosen, spaces.none, spaces.otherProfile]
        let rows = try ids.map(storedTint)

        let store = try LoonStore(url: dir.database)
        #expect(store.sidebarGlass == .tinted)
        #expect(store.sidebarTint == nil)
        let shown = { (id: SpaceID) in store.state.spaces[id]?.settings.shownTint(under: .tinted, shared: store.sidebarTint) }
        #expect(shown(spaces.oldDefault) == Self.indigo, "0.12 is kept")
        #expect(shown(spaces.chosen) == Self.teal)
        #expect(shown(spaces.otherProfile) == Self.orange)
        store.close()
        #expect(try ids.map(storedTint) == rows)
        #expect(try storedGlass() == "tinted")
    }

    /// The accepted look is saved in the transaction that creates the library, so
    /// a first launch that stops right after it still opens with Neutral Glass and hue 232 at 18 % saved, never as
    /// an earlier build's library whose first tint a new space could supply.
    @Test func aNewLibrarySavesItsLookWithItsFirstSpace() throws {
        let db = try Database(path: dir.database.path, busyTimeoutMilliseconds: 2000)
        try Persistence.migrate(db, migrations: Schema.migrations)
        // Nothing after the migration runs, as when the first launch stops there.
        let raw = try RawDatabase(dir.database)
        #expect(raw.text("SELECT value FROM meta WHERE key = 'sidebar_glass'") == "neutral")
        #expect(raw.text("SELECT value FROM meta WHERE key = 'sidebar_tint'") == "0.361 0.44 0.95 0.18")
        #expect(raw.scalar("SELECT count(*) FROM spaces") == 1)
    }

    /// The first Tinted Glass choice in an earlier library saves the glass and
    /// the look together, so when the look cannot be saved neither changes, in memory or in the file.
    @Test func aRefusedFirstLookLeavesTheGlassAsItWas() throws {
        _ = try earlierLibrary()
        let store = try LoonStore(url: dir.database)
        #expect(store.sidebarGlass == .neutral && store.sidebarTint == nil)
        let raw = try RawDatabase(dir.database)
        #expect(raw.execute("""
            CREATE TRIGGER refuse_tint BEFORE INSERT ON meta WHEN NEW.key = 'sidebar_tint'
            BEGIN SELECT RAISE(ABORT, 'refused'); END
            """) == SQLITE_OK)
        #expect(throws: CoreError.self) {
            try store.setSidebarGlass(.tinted, tint: RGBAColor(sidebarHue: 24, alpha: 0.3))
        }
        #expect(store.sidebarGlass == .neutral)
        #expect(store.sidebarTint == nil)
        store.close()
        #expect(raw.execute("DROP TRIGGER refuse_tint") == SQLITE_OK)
        #expect(try storedGlass() == "neutral")

        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.sidebarGlass == .neutral)
        #expect(reopened.sidebarTint == nil)
        reopened.close()
    }

    /// The sidebar look editor's one tint (the approved Loon sidebar plan, piece 7: one look for every space) is
    /// kept for the library, drawn by every space under Tinted Glass and none under Neutral, and survives reopening,
    /// while each space's own stored tint stays as it was.
    @Test func oneSavedTintDrawsEverySpaceAndRewritesNone() throws {
        let spaces = try earlierLibrary()
        let store = try LoonStore(url: dir.database)
        #expect(store.sidebarTint == nil)
        let rows = try [spaces.oldDefault, spaces.chosen, spaces.none, spaces.otherProfile].map(storedTint)
        let look = RGBAColor(red: 0.95, green: 0.597, blue: 0.361, alpha: 0.3)
        try store.setSidebarTint(look)
        store.close()
        #expect(try [spaces.oldDefault, spaces.chosen, spaces.none, spaces.otherProfile].map(storedTint) == rows)
        #expect(try RawDatabase(dir.database).text("SELECT value FROM meta WHERE key = 'sidebar_tint'") == "0.95 0.597 0.361 0.3")

        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.sidebarTint == look)
        for space in reopened.state.spaces.values {
            #expect(space.settings.shownTint(under: .tinted, shared: reopened.sidebarTint) == look, "\(space.name)")
            #expect(space.settings.shownTint(under: .neutral, shared: reopened.sidebarTint).alpha == 0, "\(space.name)")
        }
        reopened.close()
    }

    /// A shared tint this build cannot read is ignored, so each space draws its own.
    @Test func anUnreadableSavedTintFallsBackToEachSpacesOwn() throws {
        try LoonStore(url: dir.database).close()
        #expect(try RawDatabase(dir.database).execute(
            "INSERT OR REPLACE INTO meta (key, value) VALUES ('sidebar_tint', '0.5 2 0.1 0.3')") == SQLITE_OK)
        let store = try LoonStore(url: dir.database)
        #expect(store.sidebarTint == nil)
        store.close()
    }

    /// Each hue the look editor offers is drawn as that hue.
    @Test func aSidebarHueIsDrawnAsThatHue() {
        for degrees in [232.0, 175, 24, 330, 268, 110, 205, 38] {
            #expect(abs(RGBAColor(sidebarHue: degrees).hueDegrees - degrees) < 1, "hue \(degrees)")
        }
        #expect(RGBAColor(sidebarHue: 24) == RGBAColor(red: 0.95, green: 0.597, blue: 0.361))
    }

    @Test func aReadOnlyEarlierLibraryOpensAsStoredAndIsAdoptedOnceWritable() throws {
        let spaces = try earlierLibrary()
        // SQLite gives the -wal and -shm files it creates the database file's permissions.
        func setPermissions(_ mode: Int) {
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: dir.database.path + suffix) {
                try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: dir.database.path + suffix)
            }
        }
        setPermissions(0o444)
        defer { setPermissions(0o644) }

        let store = try LoonStore(url: dir.database)
        #expect(store.sidebarGlass == .neutral)
        #expect(store.state.spaces[spaces.oldDefault]?.settings.tint == Self.indigo, "shown as stored")
        store.close()
        #expect(try storedTint(spaces.oldDefault) == "0.36 0.42 0.95 0.12", "a read-only file is not written")
        #expect(try storedGlass() == nil)

        setPermissions(0o644)
        try LoonStore(url: dir.database).close()
        #expect(try storedTint(spaces.oldDefault) == "0.36 0.42 0.95 0.0")
        #expect(try storedGlass() == "neutral")
    }
}
