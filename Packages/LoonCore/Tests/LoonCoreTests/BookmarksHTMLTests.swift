// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

/// Importing the bookmarks file Chrome, Brave, Edge, Vivaldi, Safari or Firefox exports: folders nest, titles and
/// addresses are kept in file order, separators, `javascript:` and `place:` entries are skipped, a repeat import adds
/// nothing, a malformed file is refused whole, and the bookmarks go into their own "Bookmarks" space under IDs of
/// their own, held to Arc import's limits.
///
/// Each fixture is written the way that browser's exporter writes, with invented bookmarks. Chromium's writer
/// (`bookmark_html_writer.cc`, the same strings in the Chrome 159 and Brave 1.52 frameworks: CRLF, four-space
/// indents, `&` left bare in an address, the other bookmarks' entries moved up beside the bar's folder) makes the
/// Chrome, Brave, Edge and Vivaldi files; Edge's and Vivaldi's own builds were not checked, so their folder names are
/// those browsers' names, not read from their exports. Firefox's follows `BookmarkHTMLUtils.sys.mjs` (LF, the two-line
/// security header, `<HR>` with no line break after it). Safari's two follow the strings in macOS's Safari
/// frameworks: the older File > Export > Bookmarks (tabs, `<Title>`, `FOLDED`, no outer list) and the ZIP that
/// File > Export Browsing Data writes; which characters Safari escapes in an address is not in those strings.
@MainActor
@Suite struct BookmarksHTMLTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    static let chromiumHeader = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <!-- This is an automatically generated file.
             It will be read and overwritten.
             DO NOT EDIT! -->
        <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
        <TITLE>Bookmarks</TITLE>
        <H1>Bookmarks</H1>
        <DL><p>

        """

    /// Chromium writes CRLF on every platform.
    static func chromium(_ body: String) -> String {
        (chromiumHeader + body + "</DL><p>\n").replacingOccurrences(of: "\n", with: "\r\n")
    }

    static let chrome = chromium("""
            <DT><H3 ADD_DATE="1765300000" LAST_MODIFIED="1765390000" PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
            <DL><p>
                <DT><A HREF="https://mail.example.test/inbox" ADD_DATE="1765300100" ICON="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAYAAAAf8/9hAAAAEklEQVR4nGNgGAWjYBSMAggAAAQQAAGFP6pyAAAAAElFTkSuQmCC">Inbox</A>
                <DT><H3 ADD_DATE="1765300200" LAST_MODIFIED="1765300300">Recipes &amp; Food</H3>
                <DL><p>
                    <DT><A HREF="https://food.example.test/search?q=soup&page=2" ADD_DATE="1765300250">Soup &lt;quick&gt; &quot;easy&quot; &#39;n&#39; good</A>
                </DL><p>
                <DT><A HREF="https://calendar.example.test/week" ADD_DATE="1765300400">Calendar</A>
                <DT><A HREF="javascript:void(document.body.style.zoom=2)" ADD_DATE="1765300500">Zoom bookmarklet</A>
            </DL><p>
            <DT><A HREF="https://news.example.test/" ADD_DATE="1765300600">News</A>
            <DT><H3 ADD_DATE="1765300700" LAST_MODIFIED="1765300800">Travel</H3>
            <DL><p>
                <DT><A HREF="https://maps.example.test/@48.85,2.35,12z" ADD_DATE="1765300900">Paris map</A>
            </DL><p>

        """)

    static let brave = chromium("""
            <DT><H3 ADD_DATE="1765300000" LAST_MODIFIED="1765390000" PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
            <DL><p>
                <DT><H3 ADD_DATE="1765300100" LAST_MODIFIED="1765300100">One</H3>
                <DL><p>
                    <DT><H3 ADD_DATE="1765300100" LAST_MODIFIED="1765300100">Two</H3>
                    <DL><p>
                        <DT><H3 ADD_DATE="1765300100" LAST_MODIFIED="1765300100">Three</H3>
                        <DL><p>
                            <DT><H3 ADD_DATE="1765300100" LAST_MODIFIED="1765300100">Four</H3>
                            <DL><p>
                                <DT><A HREF="https://deep.example.test/five" ADD_DATE="1765300100">Café ☕ 日本語</A>
                                <DT><A HREF="https://例え.jp/パス?q=日本#frag" ADD_DATE="1765300100">例え</A>
                            </DL><p>
                        </DL><p>
                    </DL><p>
                </DL><p>
                <DT><H3 ADD_DATE="1765300200" LAST_MODIFIED="1765300200">Empty</H3>
                <DL><p>
                </DL><p>
                <DT><H3 ADD_DATE="1765300300" LAST_MODIFIED="1765300300"></H3>
                <DL><p>
                    <DT><A HREF="https://user:secret@intranet.example.test/wiki" ADD_DATE="1765300300">Wiki</A>
                    <DT><A HREF="https://intranet.example.test/wiki" ADD_DATE="1765300300">Wiki</A>
                    <DT><A HREF="https://intranet.example.test/wiki" ADD_DATE="1765300300"></A>
                </DL><p>
            </DL><p>
            <DT><A HREF="chrome://settings/" ADD_DATE="1765300400">Settings</A>

        """)

    static let edge = chromium("""
            <DT><H3 ADD_DATE="1765300000" LAST_MODIFIED="1765390000" PERSONAL_TOOLBAR_FOLDER="true">Favorites bar</H3>
            <DL><p>
                <DT><A HREF="https://portal.example.test/" ADD_DATE="1765300100">Portal</A>
                <DT><H3 ADD_DATE="1765300200" LAST_MODIFIED="1765300200">Work</H3>
                <DL><p>
                    <DT><A HREF="http://build.example.test:8080/job/42/#console" ADD_DATE="1765300250">Build 42</A>
                </DL><p>
            </DL><p>
            <DT><A HREF="https://docs.example.test/?a=1&b=two&amp=3" ADD_DATE="1765300300">Docs</A>

        """)

    static let vivaldi = chromium("""
            <DT><H3 ADD_DATE="1765300000" LAST_MODIFIED="1765390000" PERSONAL_TOOLBAR_FOLDER="true">Bookmarks Bar</H3>
            <DL><p>
                <DT><H3 ADD_DATE="1765300100" LAST_MODIFIED="1765300100">Speed Dial</H3>
                <DL><p>
                    <DT><A HREF="https://community.example.test/" ADD_DATE="1765300100">Community</A>
                    <DT><A HREF="https://themes.example.test/" ADD_DATE="1765300100">Themes</A>
                </DL><p>
                <DT><A HREF="https://forum.example.test/" ADD_DATE="1765300200">Forum</A>
            </DL><p>

        """)

    /// Safari's older File > Export > Bookmarks: `%@<DT><H3 FOLDED%@>%@</H3>%@<DL><p>%@%@</DL><p>` per folder, each
    /// entry on a new line indented by tabs, and no list around the top level.
    static let safari = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        \t<HTML>
        \t<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
        \t<Title>Bookmarks</Title>
        \t<H1>Bookmarks</H1>
        \t<DT><H3 FOLDED>Favorites</H3>
        \t<DL><p>
        \t\t<DT><A HREF="https://www.apple.com/">Apple</A>
        \t\t<DT><H3 FOLDED>Q&amp;A</H3>
        \t\t<DL><p>
        \t\t\t<DT><A HREF="https://forum.example.test/t?id=1&amp;page=2">Thread &lt;1&gt;</A>
        \t\t</DL><p>
        \t\t<DT><A HREF="https://status.example.test/">Status</A>
        \t</DL><p>
        \t<DT><H3 FOLDED>Bookmarks Menu</H3>
        \t<DL><p>
        \t</DL><p>
        \t<DT><H3 FOLDED id="com.apple.ReadingList">Reading List</H3>
        \t<DL><p>
        \t\t<DT><A HREF="https://blog.example.test/post">A post to read later</A>
        \t</DL><p>
        </HTML>
        """

    /// The Bookmarks.html in the ZIP that Safari's File > Export Browsing Data writes: `<TITLE>`, an `id` only on the
    /// Reading List and `LAST_VISIT` on its entries. The strings do not show their order; this places them as the
    /// Netscape format does.
    static let safariBrowsingData = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <HTML>
        <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
        <TITLE>Bookmarks</TITLE>
        <H1>Bookmarks</H1>
        <DL><p>
        \t<DT><H3>Favorites</H3>
        \t<DL><p>
        \t\t<DT><A HREF="https://www.apple.com/">Apple</A>
        \t\t<DT><A HREF="https://quotes.example.test/">&quot;Quoted&quot; &amp; &#39;single&#39;</A>
        \t</DL><p>
        \t<DT><H3 id="com.apple.ReadingList">Reading List</H3>
        \t<DL><p>
        \t\t<DT><A LAST_VISIT="1765300000.000000" HREF="https://blog.example.test/post">A post to read later</A>
        \t</DL><p>
        </DL><p>
        </HTML>

        """

    static let firefox = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <!-- This is an automatically generated file.
             It will be read and overwritten.
             DO NOT EDIT! -->
        <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
        <meta http-equiv="Content-Security-Policy"
              content="default-src 'self'; script-src 'none'; img-src data: *; object-src 'none'"></meta>
        <TITLE>Bookmarks</TITLE>
        <H1>Bookmarks Menu</H1>

        <DL><p>
            <DT><A HREF="place:parent=menu________&queryType=1&sort=12&maxResults=10" ADD_DATE="1765300000" LAST_MODIFIED="1765300000">Recently Bookmarked</A>
            <HR>    <DT><H3 ADD_DATE="1765300000" LAST_MODIFIED="1765300100">Mozilla Firefox</H3>
            <DL><p>
                <DT><A HREF="https://support.mozilla.org/products/firefox" ADD_DATE="1765300000" LAST_MODIFIED="1765300000" ICON_URI="https://support.mozilla.org/favicon.ico" ICON="data:image/png;base64,iVBORw0KGgo=">Get Help</A>
                <DT><A HREF="https://www.mozilla.org/about/" ADD_DATE="1765300000" LAST_MODIFIED="1765300000">About Us</A>
            </DL><p>
            <DT><H3 ADD_DATE="1765300000" LAST_MODIFIED="1765300200" PERSONAL_TOOLBAR_FOLDER="true">Bookmarks Toolbar</H3>
            <DL><p>
                <DT><A HREF="https://shop.example.test/cart?item=1&qty=2" ADD_DATE="1765300300" LAST_MODIFIED="1765300300" SHORTCUTURL="cart" TAGS="shopping,later">Fish &amp; Chips &#39;n&#39; &quot;more&quot;</A>
                <HR>        <DT><A HREF="https://after.example.test/" ADD_DATE="1765300400" LAST_MODIFIED="1765300400">After the separator</A>
                <DT><A HREF="javascript:alert(%22hi%22)" ADD_DATE="1765300450" LAST_MODIFIED="1765300450">Say hi</A>
            </DL><p>
            <DT><H3 ADD_DATE="1765300000" LAST_MODIFIED="1765300500" UNFILED_BOOKMARKS_FOLDER="true">Other Bookmarks</H3>
            <DL><p>
                <DT><A HREF="https://unfiled.example.test/" ADD_DATE="1765300600" LAST_MODIFIED="1765300600">Unfiled</A>
                <DT><A HREF="file:///Users/someone/notes.txt" ADD_DATE="1765300700" LAST_MODIFIED="1765300700">Notes on disk</A>
            </DL><p>
        </DL>

        """

    // MARK: Helpers

    @discardableResult
    func importFile(_ text: String, into store: LoonStore, profile: ProfileID? = nil) throws -> ArcImport.Plan {
        let plan = try ArcImport.plan(BookmarksHTML.parse(Data(text.utf8)), into: profile ?? store.profile, state: store.state,
                                      source: .bookmarks)
        if !plan.isEmpty { try store.perform(plan.commands) }
        return plan
    }

    /// A space's kept tree, depth first, as "depth|title|address" (no address for a folder).
    func outline(_ state: BrowserState, _ space: SpaceID) -> [String] {
        var lines: [String] = []
        func walk(_ parent: NodeID?, _ depth: Int) {
            for node in state.children(of: .kept(space), parent: parent) {
                lines.append("\(depth)|\(node.title)" + (node.url.map { "|\($0.absoluteString)" } ?? ""))
                if node.kind == .folder { walk(node.id, depth + 1) }
            }
        }
        walk(nil, 0)
        return lines
    }

    /// The skipped entries as "line|reason|excerpt".
    func skipped(_ export: ArcImport.Export) -> [String] {
        export.skipped.map { entry in
            let reason = switch entry.reason {
            case .unsupportedScheme(let scheme): scheme
            case .invalidAddress: "invalid"
            case .notALink: "no address"
            case .text: "text"
            }
            return "\(entry.line)|\(reason)|\(entry.excerpt)"
        }
    }

    /// Imports `fixture` into a new library and checks the new space's tree and the skipped entries, typed out from
    /// the fixture by hand.
    @discardableResult
    func expectImport(_ fixture: String, _ expected: [String], skipped expectedSkips: [String],
                      sourceLocation: SourceLocation = #_sourceLocation) throws -> ArcImport.Plan {
        let export = try BookmarksHTML.parse(Data(fixture.utf8))
        #expect(skipped(export) == expectedSkips, sourceLocation: sourceLocation)
        let store = try LoonStore(url: dir.database)
        let plan = try importFile(fixture, into: store)
        #expect(plan.createsSpace, sourceLocation: sourceLocation)
        let space = try #require(store.state.spaces[plan.spaceID], sourceLocation: sourceLocation)
        #expect(space.name == "Bookmarks", sourceLocation: sourceLocation)
        #expect(space.profileID == store.profile, sourceLocation: sourceLocation)
        #expect(outline(store.state, plan.spaceID) == expected, sourceLocation: sourceLocation)
        #expect(plan.linksToAdd == expected.filter { $0.split(separator: "|", omittingEmptySubsequences: false).count == 3 }.count,
                sourceLocation: sourceLocation)
        store.close()
        return plan
    }

    // MARK: One file per browser

    @Test func chromesFileKeepsFoldersTitlesAndAddressesInOrder() throws {
        try expectImport(Self.chrome, [
            "0|Bookmarks bar",
            "1|Inbox|https://mail.example.test/inbox",
            "1|Recipes & Food",
            "2|Soup <quick> \"easy\" 'n' good|https://food.example.test/search?q=soup&page=2",
            "1|Calendar|https://calendar.example.test/week",
            "0|News|https://news.example.test/",
            "0|Travel",
            "1|Paris map|https://maps.example.test/@48.85,2.35,12z",
        ], skipped: ["17|javascript|Zoom bookmarklet"])
    }

    @Test func bravesFileKeepsDeepFoldersEmptyOnesAndUnicode() throws {
        let plan = try expectImport(Self.brave, [
            "0|Bookmarks bar",
            "1|One",
            "2|Two",
            "3|Three",
            "4|Four",
            "5|Café ☕ 日本語|https://deep.example.test/five",
            // Foundation's URL writes the host in its ASCII form and percent-encodes the rest (docs/import.md).
            "5|例え|https://xn--r8jz45g.jp/%E3%83%91%E3%82%B9?q=%E6%97%A5%E6%9C%AC#frag",
            "1|Empty",
            "1|Untitled",
            "2|Wiki|https://intranet.example.test/wiki",
            "2|Wiki|https://intranet.example.test/wiki",
            "2||https://intranet.example.test/wiki",
        ], skipped: ["35|chrome|Settings"])
        #expect(try BookmarksHTML.parse(Data(Self.brave.utf8)).untitledFolderCount == 1)
        #expect(plan.removedUserInfo == 1, "the user name and password are left out")
    }

    @Test func edgesFileKeepsItsFavoritesBarAndBareAmpersands() throws {
        try expectImport(Self.edge, [
            "0|Favorites bar",
            "1|Portal|https://portal.example.test/",
            "1|Work",
            "2|Build 42|http://build.example.test:8080/job/42/#console",
            "0|Docs|https://docs.example.test/?a=1&b=two&amp=3",
        ], skipped: [])
    }

    @Test func vivaldisFileKeepsAFolderBeforeTheLinksAfterIt() throws {
        try expectImport(Self.vivaldi, [
            "0|Bookmarks Bar",
            "1|Speed Dial",
            "2|Community|https://community.example.test/",
            "2|Themes|https://themes.example.test/",
            "1|Forum|https://forum.example.test/",
        ], skipped: [])
    }

    @Test func safarisFileWithoutAnOuterListKeepsItsFoldersAndReadingList() throws {
        try expectImport(Self.safari, [
            "0|Favorites",
            "1|Apple|https://www.apple.com/",
            "1|Q&A",
            "2|Thread <1>|https://forum.example.test/t?id=1&page=2",
            "1|Status|https://status.example.test/",
            "0|Bookmarks Menu",
            "0|Reading List",
            "1|A post to read later|https://blog.example.test/post",
        ], skipped: [])
    }

    @Test func safarisBrowsingDataFileKeepsItsFoldersAndReadingList() throws {
        try expectImport(Self.safariBrowsingData, [
            "0|Favorites",
            "1|Apple|https://www.apple.com/",
            "1|\"Quoted\" & 'single'|https://quotes.example.test/",
            "0|Reading List",
            "1|A post to read later|https://blog.example.test/post",
        ], skipped: [])
    }

    @Test func firefoxsFileSkipsSeparatorsPlaceAndJavascriptEntries() throws {
        try expectImport(Self.firefox, [
            "0|Mozilla Firefox",
            "1|Get Help|https://support.mozilla.org/products/firefox",
            "1|About Us|https://www.mozilla.org/about/",
            "0|Bookmarks Toolbar",
            "1|Fish & Chips 'n' \"more\"|https://shop.example.test/cart?item=1&qty=2",
            "1|After the separator|https://after.example.test/",
            "0|Other Bookmarks",
            "1|Unfiled|https://unfiled.example.test/",
        ], skipped: [
            "12|place|Recently Bookmarked",
            "22|javascript|Say hi",
            "27|file|Notes on disk",
        ])
    }

    // MARK: Repeat imports and identity

    @Test func importingTheSameFileAgainAddsNothing() throws {
        let store = try LoonStore(url: dir.database)
        let first = try importFile(Self.chrome, into: store)
        let after = store.state
        let again = try ArcImport.plan(BookmarksHTML.parse(Data(Self.chrome.utf8)), into: store.profile, state: store.state,
                                       source: .bookmarks)
        #expect(again.isEmpty)
        #expect(!again.createsSpace)
        #expect(again.spaceID == first.spaceID)
        #expect(again.alreadyImported == 8, "5 bookmarks and 3 folders")
        #expect(store.state == after)
        // A later export holding the same folder adds only the bookmark that is new, inside the folder the first
        // import made.
        let later = try importFile(chromium("""
                <DT><H3 ADD_DATE="1765300700" LAST_MODIFIED="1765300800">Travel</H3>
                <DL><p>
                    <DT><A HREF="https://maps.example.test/@48.85,2.35,12z" ADD_DATE="1765300900">Paris map</A>
                    <DT><A HREF="https://trains.example.test/" ADD_DATE="1765301000">Trains</A>
                </DL><p>

            """), into: store)
        #expect(!later.createsSpace)
        #expect(later.linksToAdd == 1 && later.foldersToAdd == 0 && later.alreadyImported == 2)
        #expect(outline(store.state, first.spaceID).suffix(3) == [
            "0|Travel",
            "1|Paris map|https://maps.example.test/@48.85,2.35,12z",
            "1|Trains|https://trains.example.test/",
        ])
        store.close()
    }

    /// Arc's export and a bookmarks file holding the same outline import into two spaces, each under its own IDs, and
    /// neither import sees the other's items as already there.
    @Test func bookmarksAndArcImportsKeepTheirOwnSpacesAndIDs() throws {
        let store = try LoonStore(url: dir.database)
        let arc = try ArcImport.plan(ArcImport.parse(Data("# Reading\n- [Post](https://blog.example.test/post)\n".utf8)),
                                     into: store.profile, state: store.state)
        try store.perform(arc.commands)
        let bookmarks = try importFile(chromium("""
                <DT><H3 ADD_DATE="1765300000" LAST_MODIFIED="1765300000">Reading</H3>
                <DL><p>
                    <DT><A HREF="https://blog.example.test/post" ADD_DATE="1765300000">Post</A>
                </DL><p>

            """), into: store)
        #expect(arc.spaceID != bookmarks.spaceID)
        #expect(bookmarks.createsSpace && bookmarks.linksToAdd == 1 && bookmarks.foldersToAdd == 1 && bookmarks.alreadyImported == 0)
        #expect(store.state.spaces[arc.spaceID]?.name == "Arc")
        #expect(store.state.spaces[bookmarks.spaceID]?.name == "Bookmarks")
        #expect(outline(store.state, arc.spaceID) == ["0|Reading", "1|Post|https://blog.example.test/post"])
        #expect(outline(store.state, bookmarks.spaceID) == ["0|Reading", "1|Post|https://blog.example.test/post"])
        let arcIDs = Set(store.state.nodes.values.filter { $0.container == .kept(arc.spaceID) }.map(\.id))
        let bookmarkIDs = Set(store.state.nodes.values.filter { $0.container == .kept(bookmarks.spaceID) }.map(\.id))
        #expect(arcIDs.isDisjoint(with: bookmarkIDs))
        store.close()
    }

    func chromium(_ body: String) -> String { Self.chromium(body) }

    /// The IDs one import gives its space, folders and bookmarks, for a profile with a fixed ID. A re-import
    /// recognizes what an earlier one added only through these, so they may not change between versions. Unlike the
    /// other expectations here they are not worked out by hand: they are the IDs the first version gave.
    @Test func theIDsABookmarksImportGivesArePinned() throws {
        let store = try LoonStore(url: dir.database)
        let profile = ProfileID(UUID(uuidString: "6A1E2C3D-0000-4000-8000-00000000B00C")!)
        try store.perform(.createProfile(id: profile, name: "Pinned"))
        let plan = try importFile(chromium("""
                <DT><A HREF="https://example.test/top" ADD_DATE="1765300000">Top</A>
                <DT><H3 ADD_DATE="1765300000" LAST_MODIFIED="1765300000">Folder</H3>
                <DL><p>
                    <DT><A HREF="https://example.test/a" ADD_DATE="1765300000">A</A>
                    <DT><H3 ADD_DATE="1765300000" LAST_MODIFIED="1765300000">Sub</H3>
                    <DL><p>
                        <DT><A HREF="https://example.test/b" ADD_DATE="1765300000">B</A>
                    </DL><p>
                    <DT><A HREF="https://example.test/a" ADD_DATE="1765300000">A again</A>
                </DL><p>
                <DT><H3 ADD_DATE="1765300000" LAST_MODIFIED="1765300000">Folder</H3>
                <DL><p>
                    <DT><A HREF="https://example.test/c" ADD_DATE="1765300000">C</A>
                </DL><p>

            """), into: store, profile: profile)
        let space = plan.spaceID
        var ids: [String] = ["space|\(space.rawValue.uuidString)"]
        func walk(_ parent: NodeID?) {
            for node in store.state.children(of: .kept(space), parent: parent) {
                ids.append("\(node.url?.absoluteString ?? node.title)|\(node.id.rawValue.uuidString)")
                if node.kind == .folder { walk(node.id) }
            }
        }
        walk(nil)
        #expect(ids == [
            "space|2D504762-35D3-8EA4-87E5-571925AD1F22",
            "https://example.test/top|9006CFC3-5FEE-8AD2-ABC9-BEF1FF13A7C3",
            "Folder|4490373C-1CBB-8DAC-B9FC-C9ABB405742E",
            "https://example.test/a|69AA799B-4A16-85F7-B19E-082E4A567FED",
            "Sub|FA660ACE-DA66-8DF8-91D4-BBB844C516AD",
            "https://example.test/b|EB14C3E1-7DC4-83FF-A3BF-147B1F5F7200",
            "https://example.test/a|024E31EC-FC78-81A1-A900-18252F78490C",
            "Folder|FC44EB3F-E493-84EF-823F-FA43214AA4EC",
            "https://example.test/c|DAE4C39E-3401-80C1-83FA-6C42D3B9CE16",
        ])
        store.close()
    }

    // MARK: Refused files

    @Test func filesThatAreNotWholeBookmarksFilesAreRefusedWhole() throws {
        let store = try LoonStore(url: dir.database)
        try importFile(Self.chrome, into: store)
        let state = store.state
        let dump = try logicalDump(dir.database)
        let header = "<!DOCTYPE NETSCAPE-Bookmark-file-1>\n<DL><p>\n"
        let bookmark = "<DT><A HREF=\"https://example.test/ok\">OK</A>\n"
        func nested(_ depth: Int) -> String {
            header + String(repeating: "<DT><H3>F</H3>\n<DL><p>\n", count: depth) + bookmark
                + String(repeating: "</DL><p>\n", count: depth) + "</DL><p>\n"
        }
        let cases: [(Data, BookmarksHTML.Rejection)] = [
            (Data("# Reading\n- https://example.test/ok\n".utf8), .notABookmarksFile),
            (Data("<!DOCTYPE html>\n<html><body><a href=\"https://example.test/ok\">OK</a></body></html>\n".utf8), .notABookmarksFile),
            (Data(), .notABookmarksFile),
            (Data("<!-- NETSCAPE-Bookmark-file-1 -->\n\(bookmark)".utf8), .notABookmarksFile),
            (Data([0x3C, 0x21, 0x44, 0xC3]), .notUTF8),
            (Data((header + bookmark + "\0").utf8), .notText),
            (Data(repeating: 0x20, count: BookmarksHTML.maximumFileSize + 1), .tooLarge),
            (Data((header + (0...ArcImport.maximumLinks).map { "<DT><A HREF=\"https://example.test/\($0)\">\($0)</A>\n" }.joined()
                   + "</DL><p>\n").utf8), .tooManyLinks),
            (Data((header + String(repeating: "<DT><H3>F</H3>\n", count: ArcImport.maximumLinks + 1) + bookmark + "</DL><p>\n").utf8),
             .tooManyFolders),
            (Data(nested(BookmarksHTML.maximumDepth + 1).utf8), .nestedTooDeeply(line: 2 + 2 * BookmarksHTML.maximumDepth + 1)),
            // Cut short: the list on line 4, of the folder on line 3, never ends.
            (Data("\(header)<DT><H3>Cut</H3>\n<DL><p>\n<DT><A HREF=\"https://example.test/ok\">OK</A>\n".utf8), .unclosedList(line: 4)),
            // Chrome's file without its last 20 bytes ends inside the Travel folder's list, on line 21.
            (Data(Self.chrome.utf8.dropLast(20)), .unclosedList(line: 21)),
        ]
        for (data, rejection) in cases {
            #expect(throws: rejection) { try BookmarksHTML.parse(data) }
        }
        // At the limits, files still read.
        #expect(try BookmarksHTML.parse(Data(nested(BookmarksHTML.maximumDepth).utf8)).linkCount == 1)
        // Nothing was written.
        #expect(store.state == state)
        store.close()
        #expect(try logicalDump(dir.database) == dump)
    }

    @Test func bookmarksWithoutACompleteWebAddressAreSkippedAndListed() throws {
        let export = try BookmarksHTML.parse(Data(Self.chromium("""
                <DT><A ADD_DATE="1765300000">No address</A>
                <DT><A HREF="https://" ADD_DATE="1765300000">No host</A>
                <DT><A HREF="not an address" ADD_DATE="1765300000">Words</A>
                <DT><A HREF="data:text/html,hi" ADD_DATE="1765300000"></A>
                <DT><A HREF="https://example.test/kept" ADD_DATE="1765300000">Kept</A>

            """).utf8))
        #expect(skipped(export) == [
            "9|no address|No address",
            "10|invalid|No host",
            "11|invalid|Words",
            "12|data|data:text/html,hi",
        ])
        #expect(export.links.map(\.url.absoluteString) == ["https://example.test/kept"])
    }

    // MARK: Size

    /// Imports a file at the bookmark limit, each bookmark carrying an icon as Chromium writes it, and prints how long
    /// each step took, for the record; there is no time limit to pass.
    @Test func aFileAtTheBookmarkLimitImports() throws {
        let icon = "data:image/png;base64," + String(repeating: "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAYAAAAf8/9h", count: 40)
        var body = ""
        for folder in 0..<100 {
            body += "    <DT><H3 ADD_DATE=\"1765300000\" LAST_MODIFIED=\"1765300000\">Folder \(folder)</H3>\n    <DL><p>\n"
            for link in 0..<(BookmarksHTML.maximumLinks / 100) {
                body += "        <DT><A HREF=\"https://example.test/\(folder)/\(link)\" ADD_DATE=\"1765300000\" ICON=\"\(icon)\">Page \(link)</A>\n"
            }
            body += "    </DL><p>\n"
        }
        let data = Data(Self.chromium(body).utf8)
        let store = try LoonStore(url: dir.database)
        let clock = ContinuousClock()
        var export: ArcImport.Export?
        let parse = try clock.measure { export = try BookmarksHTML.parse(data) }
        var plan: ArcImport.Plan?
        let planning = try clock.measure { plan = try ArcImport.plan(export!, into: store.profile, state: store.state, source: .bookmarks) }
        let apply = try clock.measure { try store.perform(plan!.commands) }
        print("BOOKMARKS-IMPORT-TIMING bytes=\(data.count) links=\(export!.linkCount) folders=\(export!.folderCount) parse=\(parse) plan=\(planning) perform=\(apply)")
        #expect(plan!.linksToAdd == BookmarksHTML.maximumLinks)
        #expect(plan!.foldersToAdd == 100)
        #expect(try ArcImport.plan(export!, into: store.profile, state: store.state, source: .bookmarks).isEmpty)
        store.close()
    }
}
