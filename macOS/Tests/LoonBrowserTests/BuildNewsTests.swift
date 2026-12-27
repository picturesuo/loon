// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest
@testable import LoonBrowser

/// Notes that do not load are left out without a word, and the release script's tests, which also read the real
/// file, run only before a release.
@MainActor
final class ReleaseNotesTests: XCTestCase {
    func testTheAppsOwnNotesLoad() {
        XCTAssertNotNil(ReleaseNotes.load(CreditsTests.app.appending(path: "ReleaseNotes.json")),
                        "macOS/App/ReleaseNotes.json needs an id, a title and a body that are not blank")
    }
}

@MainActor
final class BuildNewsTests: ShellTestCase {
    func testFirstSeenChangedAndRepeatedBuilds() throws {
        let resource = dataDirectory.appending(path: "BuildNotes.json")
        func build(id: String, title: String) throws {
            try JSONEncoder().encode(ReleaseNotes(id: id, title: title, body: "A synthetic note.")).write(to: resource)
        }
        func launch() throws {
            browser.shutDown()
            browser = try BrowserApplication(dataDirectory: dataDirectory, downloadsDirectory: downloadsDirectory,
                                             hidden: true, releaseNotes: resource)
            window = browser.openWindow()
        }
        try launch()
        XCTAssertNil(browser.news.notes, "missing resource is silent")
        try build(id: "fieldwork.1", title: "Loon 1.0")
        try launch()
        XCTAssertTrue(window.sidebar.newsButton.isHiddenOrHasHiddenAncestor, "existing library silently seeds on first supported build")
        try build(id: "fieldwork.1", title: "Loon 1.1")
        try launch()
        XCTAssertFalse(browser.news.announces, "a new build number is not news")
        try build(id: "fieldwork.2", title: "Loon 1.2")
        try launch()
        XCTAssertFalse(window.sidebar.newsButton.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(browser.news.notes?.title, "Loon 1.2")
        let another = browser.openWindow()
        window.sidebar.newsButton.performClick(nil)
        XCTAssertFalse(browser.news.announces)
        XCTAssertTrue(another.sidebar.newsButton.isHiddenOrHasHiddenAncestor)
        try launch()
        XCTAssertTrue(window.sidebar.newsButton.isHiddenOrHasHiddenAncestor)
        XCTAssertNotNil(browser.news.notes, "Help can still present the notes")
        try build(id: "fieldwork.3", title: "Loon 1.3")
        try launch()
        window.sidebar.dismissNews.performClick(nil)
        XCTAssertFalse(browser.news.announces)
        XCTAssertEqual(try String(contentsOf: dataDirectory.appending(path: "SeenReleaseNotesID"), encoding: .utf8), "fieldwork.3")
    }
}
