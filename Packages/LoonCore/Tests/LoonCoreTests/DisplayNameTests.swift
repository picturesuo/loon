// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

/// The display-name rules of the approved sidebar plan (piece 5): a search page shows its query, a home page
/// the site's name, other pages drop the site's name, a leading count and the separators and offer cuts at a
/// colon or dash; files lose copy markers, extensions and underscores, and a generic name takes a title or date
/// read from the file, or stays as it is. Titles, addresses and file names here are invented.
@Suite struct DisplayNameTests {
    private func page(_ title: String, _ address: String, siteName: String? = nil) -> DisplayName.Page {
        DisplayName.page(title: title, url: URL(string: address), siteName: siteName)
    }

    @Test func aSearchPageShowsItsQuery() {
        #expect(page("doc - Google Search", "https://www.google.com/search?q=doc") ==
                DisplayName.Page(forms: ["doc"], site: "google.com"))
        #expect(page("lofi beats - YouTube", "https://www.youtube.com/results?search_query=lofi+beats").name == "lofi beats")
        #expect(page("c++ templates - Google Search", "https://www.google.com/search?q=c%2B%2B+templates").name == "c++ templates")
        #expect(page("swift regex at DuckDuckGo", "https://duckduckgo.com/?q=swift+regex").name == "swift regex")
        #expect(page("Amazon.com : usb cable", "https://www.amazon.com/s?k=usb+cable").name == "usb cable")
        #expect(page("Results", "https://search.example.net/find?p=garden%20chairs").name == "garden chairs")
    }

    @Test func aQueryOnAnArticleIsNotASearch() {
        #expect(page("Article One - Example", "https://example.com/articles/1?q=foo").name == "Article One")
        // A WordPress post's address is its id (`/?p=4521`); digits alone are not words someone searched for.
        #expect(page("Planting garlic in autumn – Garden Notes", "https://gardennotes.example.org/?p=4521").name
                == "Planting garlic in autumn")
        #expect(page("Research projects, page 2 - Lab", "https://lab.example.edu/research?p=2").name == "Research projects, page 2")
    }

    @Test func aHomePageShowsTheSiteName() {
        #expect(page("YouTube", "https://www.youtube.com/") == DisplayName.Page(forms: ["YouTube"], site: "youtube.com"))
        #expect(page("GitHub · Build software better, together", "https://github.com/") ==
                DisplayName.Page(forms: ["GitHub"], site: "github.com"))
        #expect(page("Example Domain", "https://example.com/").name == "Example Domain")
    }

    @Test func otherPagesDropTheSiteNameAndTheCount() {
        let inbox = page("(3) Inbox - Example Mail", "https://mail.example.com/inbox")
        #expect(inbox == DisplayName.Page(forms: ["Inbox"], droppedSite: "mail.example.com", site: "mail.example.com"))
        #expect(page("Inbox – Work Mail", "https://mail.example.org/inbox").droppedSite == "mail.example.org")
        #expect(page("Inbox – Work Mail", "https://mail.example.org/inbox").name == "Inbox")
        #expect(page("Loon - Wikipedia", "https://en.wikipedia.org/wiki/Loon") ==
                DisplayName.Page(forms: ["Loon"], droppedSite: "en.wikipedia.org", site: "en.wikipedia.org"))
        #expect(page("Untitled note 8841 — Notes", "https://notes.example.org/n/8841").name == "Untitled note 8841")
        #expect(page("Pricing | Example", "https://www.example.com/pricing").droppedSite == "example.com")
        #expect(page("Example | Pricing", "https://www.example.com/pricing").name == "Pricing")
        #expect(page("(99+) Messages | Chat", "https://chat.example.com/m").name == "Messages")
        #expect(page("News - Example", "https://www.example.co.uk/news").droppedSite == "example.co.uk")
    }

    @Test func aLongNameOffersCutsAtItsColonAndDash() {
        let week = page("Week 3 Reflection: Discussion Topic | CHEM 210 | Course Site",
                        "https://learn.example.edu/courses/210/topics/3", siteName: "Course Site")
        #expect(week.forms == ["Week 3 Reflection: Discussion Topic – CHEM 210", "Week 3 Reflection: Discussion Topic",
                               "Week 3 Reflection"])
        #expect(week.droppedSite == "learn.example.edu")
    }

    @Test func aSiteNameLoonHasNotReadStaysInTheName() {
        let week = page("Week 3 Reflection: Discussion Topic | CHEM 210 | Course Site",
                        "https://learn.example.edu/courses/210/topics/3")
        #expect(week.name == "Week 3 Reflection: Discussion Topic – CHEM 210 – Course Site")
        #expect(week.droppedSite == nil)
    }

    @Test func aCutNeverLeavesAStub() {
        #expect(page("Re: lunch plans", "https://mail.example.com/m/1").forms == ["Re: lunch plans"])
    }

    @Test func titlesWithoutASiteStayAsTheyAre() {
        #expect(page("Dashboard", "http://127.0.0.1:8080/dash") == DisplayName.Page(forms: ["Dashboard"], site: "127.0.0.1"))
        #expect(page("e-mail settings - Example Mail", "https://mail.example.com/settings").name == "e-mail settings")
        #expect(page("Home - Docs - Example", "https://docs.example.com/home").name == "Home – Docs")
        #expect(page("  Spaced \n  title  ", "https://example.net/x").name == "Spaced title")
        #expect(page("(3)", "https://example.net/x").name == "(3)")
        #expect(page("", "https://example.net/x").name == "")
        #expect(page("Inbox", "https://mail.example.com/inbox") ==
                DisplayName.Page(forms: ["Inbox"], site: "mail.example.com"))
    }

    @Test func aFileLosesItsCopyMarkerExtensionAndUnderscores() {
        #expect(DisplayName.file("Q3_Report_FINAL_v2 (1).pdf") == DisplayName.File(name: "Q3 Report FINAL v2", isGeneric: false))
        #expect(DisplayName.file("Meeting notes copy.txt").name == "Meeting notes")
        #expect(DisplayName.file("Meeting notes copy 2.txt").name == "Meeting notes")
        #expect(DisplayName.file("my_family_photo.jpg") == DisplayName.File(name: "my family photo", isGeneric: false))
        #expect(DisplayName.file("Chapter 2.pdf").name == "Chapter 2")
        #expect(DisplayName.file(".hidden").name == ".hidden")
    }

    @Test func aGenericNameStaysTheOriginalUntilTheFileNamesIt() {
        for name in ["document (3).pdf", "IMG_4821.JPG", "a8f3e1c2-77b0.bin", "Scan 2.pdf", "untitled.txt",
                     "download.html", "DSC01234.jpg"] {
            #expect(DisplayName.file(name) == DisplayName.File(name: name, isGeneric: true), "\(name)")
        }
    }

    @Test func aGenericFileTakesATitleOrDateReadFromIt() throws {
        #expect(DisplayName.file("document (3).pdf", spotlightTitle: nil, documentTitle: "Lease Agreement – 14 Elm St",
                                 photoDate: nil) == "Lease Agreement – 14 Elm St")
        #expect(DisplayName.file("document.pdf", spotlightTitle: "Board Minutes", documentTitle: "Other", photoDate: nil)
                == "Board Minutes")
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let taken = try #require(ISO8601DateFormatter().date(from: "2026-12-01T20:12:00Z"))
        #expect(DisplayName.file("IMG_4821.JPG", spotlightTitle: nil, documentTitle: nil, photoDate: taken,
                                 locale: Locale(identifier: "en_US"), timeZone: zone) == "Photo, Dec 1 at 3:12 PM")
        #expect(DisplayName.file("a8f3e1c2-77b0.bin", spotlightTitle: nil, documentTitle: nil, photoDate: nil) == "a8f3e1c2-77b0.bin")
        #expect(DisplayName.file("untitled.txt", spotlightTitle: nil, documentTitle: "Untitled", photoDate: nil) == "untitled.txt")
        #expect(DisplayName.file("Q3_Report.pdf", spotlightTitle: "Something else", documentTitle: nil, photoDate: nil) == "Q3 Report")
    }
}
