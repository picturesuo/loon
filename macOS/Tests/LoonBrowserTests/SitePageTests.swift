// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@testable import LoonBrowser
import WebKit
import XCTest

/// Builds the website with `site/build.sh` and uses it in WebKit.
///
/// The page's intent is its approved plan: a normal web page with a small working Loon on it, eight steps to try, the
/// same pinned tabs in every space, nothing fetched until a visitor searches or opens the one live site, and links into
/// earlier versions of the page still arriving. Its maker then asked for the rest of the site to open inside the small
/// Loon, two pages at once. Without JavaScript everything but the small Loon works.
///
/// The sign-up form runs against a stand-in for the service at join.loonbrowser.com on another origin. The intent is the
/// approved plan for it: release emails only, no account, and nothing of it shown until the service answers.
///
/// The Christmas look's intent is its approved plan: it shows only for the season, and the page names its maker as a
/// student without saying Harvard backs Loon.
@MainActor
final class SitePageTests: XCTestCase {
    private var service: FixtureServer!
    private var site: FixtureServer!
    private var page: WKWebView!

    override func tearDown() async throws {
        page?.stopLoading()
        site?.stop()
        service?.stop()
        (page, site, service) = (nil, nil, nil)
    }

    /// Without --sign-up nobody meets the form, and its address leads to the part it belongs to.
    func testSignUpStaysHiddenUntilTheBuildShowsIt() async throws {
        try await open("#join", signUp: false)
        let text = try await read(Self.shownText)
        XCTAssertFalse(text.contains("Get an email"), text)
        try await expect(Self.arrived("ask"), "true")
        try await open("#join", signUp: true)
        try await expect("document.getElementById('join-email').checkVisibility()", "true")
    }

    func testABadEmailIsRefusedOnThePageAndAGoodOneJoinsThenUndoDeletesIt() async throws {
        try await open("#join", signUp: true)
        for bad in ["ada@lake", "ada.byron@lake", "ada,bob@example.com", String(repeating: "a", count: 243) + "@example.com"] {
            try await submit(bad)
            try await expect(Self.error, "That email doesn’t look right.")
        }
        XCTAssertEqual(sent, [])

        try await submit("ada@example.com")
        try await expect(Self.title, "You’re on the list")
        try await expect("document.getElementById('join-line').innerText", "The next Loon goes to ada@example.com.")
        XCTAssertEqual(sent, ["POST /join email=ada%40example.com&website="])

        try await run("document.getElementById('join-undo').click()")
        try await expect(Self.title, "Get an email when a new Loon is out")
        XCTAssertEqual(sent.last, "POST /leave email=ada%40example.com&website=")
        XCTAssertEqual(sent.count, 2)
    }

    func testLeavingDeletesTheEmail() async throws {
        try await open("#join", signUp: true)
        try await run("document.getElementById('join-leave').click()")
        try await expect(Self.title, "Leave the list")
        try await submit("ada@example.com")
        try await expect(Self.title, "You’re off the list")
        XCTAssertEqual(sent, ["POST /leave email=ada%40example.com&website="])
    }

    /// A slow service shows the wait and takes one post however often the button is pressed.
    func testWaitingSendsOnceAndAFailureKeepsTheEmailToTryAgain() async throws {
        try await open("#join", signUp: true, answer: "503 Service Unavailable", held: true)
        try await submit("ada@example.com")
        try await expect(Self.send, "Signing up…")
        try await run("document.getElementById('join-send').click()")
        try await wait("the service holds the post") { self.service.isHolding("post") }
        service.release("post")
        try await expect(Self.error, "Couldn’t sign you up. Try again.")
        try await expect(Self.send, "Sign up")
        try await expect("document.getElementById('join-email').value", "ada@example.com")
        XCTAssertEqual(sent.count, 1)
    }

    func testTheFormJoinsAndLeavesWithoutJavaScript() async throws {
        for (button, path) in [("join-send", "/join"), ("join-leave", "/leave")] {
            try await open("#join", signUp: true, javaScript: false)
            try await run("document.getElementById('join-email').value = 'ada@example.com'; document.getElementById('\(button)').click()")
            try await expect("location.pathname", path)
            XCTAssertEqual(sent, ["POST \(path) email=ada%40example.com&website="])
        }
    }

    /// A page cannot take Command-T from the browser around it, so plain T opens the drawing's launcher.
    func testTOpensTheLauncherAndStaysALetterInAField() async throws {
        try await open("#join", signUp: true)
        let launcher = "document.activeElement === document.querySelector('.ld-lf input') ? 'open' : document.querySelector('.ld-scrim').hidden ? 'shut' : 'unfocused'"
        try await press("t", command: true)
        try await expect(launcher, "shut")
        try await press("t")
        try await expect(launcher, "open")
        try await press("Escape", in: "document.activeElement")
        try await expect(launcher, "shut")
        try await run("document.getElementById('join-email').focus()")
        try await press("t", in: "document.activeElement")
        try await expect(launcher, "shut")
    }

    func testTheEightStepsTickAndOnlyASearchLeavesThePage() async throws {
        try await open("", signUp: false, wikipedia: true)
        try await run("document.querySelector('[data-space=\"1\"]').click()")
        try await expect(Self.done, "space")
        try await press("t")
        try await type("mail")
        try await press("Enter", in: "document.activeElement")
        try await expect("document.querySelector('.ld-pt').innerText", "Gmail")
        try await drag("[data-open=sky]", to: ".ld-pane", across: 0.9)
        try await expect("[...document.querySelectorAll('.ld-pane .ld-pt')].map(e => e.innerText).join()", "Gmail,Night sky")
        try await run("document.querySelector('[data-open=loon]').click(); document.querySelector('.ld-link').click()")
        try await expect("document.querySelector('.ld-pk .ld-pt')?.innerText", "Minnesota")
        try await press("Escape", in: "document.activeElement")
        try await expect("document.querySelector('.ld-peek').hidden", "true")
        try await run("document.querySelector('.ld-sl').click()")
        try await expect("document.querySelector('.ld-pop [data-act=ads] small').innerText", "Off")
        try await run("document.querySelector('.ld-sl').click()")
        try await expect(Self.done, "space,launcher,split,peek,private")
        try await run("document.querySelector('[data-pick=star]').click()")
        try await expect("document.querySelector('a.ld-show').href", "https://github.com/picturesuo/loon")
        XCTAssertEqual(sent, [])
        try await expect("performance.getEntriesByType('resource').filter(e => /^http/.test(e.name) && !e.name.startsWith(location.origin)).length", "0")

        try await press("t")
        try await type("common loon")
        try await run("[...document.querySelectorAll('.ld-li')].find(e => e.innerText.includes('Search Wikipedia')).click()")
        try await expect("[...document.querySelectorAll('.ld-hit b')].map(e => e.innerText).join()", "Common loon,Loon")
        XCTAssertEqual(service.requests.map(\.path), ["/w/api.php"])
        XCTAssertEqual(service.requests.first?.query?.contains("srsearch=common%20loon"), true)
        try await run("document.querySelector('.ld-hit').click()")
        try await expect("document.querySelector('.ld-ext')?.innerText", "The common loon or great northern diver is a large member of the loon, or diver, family of birds.")
        XCTAssertEqual(service.requests.map(\.path), ["/w/api.php", "/api/rest_v1/page/summary/Common_loon"])
        try await expect(Self.done, "space,launcher,split,peek,search,private")
    }

    /// The maker's words: the rest of the website goes in the small Loon, "so that we can have multiple pages at once".
    func testTheRestOfTheSiteOpensInTheSmallLoonTwoPagesAtOnce() async throws {
        try await open("", signUp: true)
        let pages = "[...document.querySelectorAll('.ld-pane')].map(p => p.querySelector('h2, iframe')).map(e => e.title || e.innerText.replace(/\\s/g, ' ')).join()"
        try await run("document.querySelector('.top a[href=\"#arc\"]').click()")
        try await expect(pages, "Coming from Arc?")
        try await drag("[data-open=contact]", to: ".ld-pane", across: 0.9)
        try await expect(pages, "Coming from Arc?,Ask for anything.")
        XCTAssertEqual(sent, [])

        // A page on screen is not loaded or emptied again when another opens beside it.
        try await run("document.getElementById('join-email').value = 'ada@example.com'; document.querySelector('[data-act=unsplit]').click()")
        try await expect(pages, "Ask for anything.")
        try await expect("document.getElementById('join-email').value", "ada@example.com")
        try await run("document.querySelector('[data-open=picturesuo]').click()")
        try await expect(pages, "picturesuo.com")
        try await wait("the live site is asked for") { self.sent == ["GET / "] }
        try await drag("[data-open=get]", to: ".ld-pane", across: 0.9)
        try await expect(pages, "picturesuo.com,Get Loon.")
        try await run("document.querySelector('[data-pick=star]').click()")
        try await drag("[data-open=contact]", to: ".ld-pane", across: 0.1)
        try await expect(pages, "Ask for anything.,picturesuo.com,Get Loon.")
        XCTAssertEqual(sent, ["GET / "])
    }

    /// Its maker chose the favorites and the line that says whose they are not.
    func testTheFavoritesAreTheOnesChosenWithTheLineUnderThem() async throws {
        try await open("", signUp: false)
        try await expect("[...document.querySelectorAll('.ld-fav')].map(f => f.title).join()", "Gmail,YouTube,Spotify,picturesuo.com,Contact")
        let text = try await read(Self.shownText)
        XCTAssertTrue(text.contains("* Loon is not affiliated with, sponsored by or endorsed by Google, YouTube, Spotify or any other company whose icon appears here."), text)
    }

    /// The maker's words: "the sidebar to be literally what people are able to create" in their own Loon. The sizes and
    /// colors asked for are the app's own, at whatever scale the window is drawn.
    func testTheSidebarIsTheAppsAtScale() async throws {
        try await open("", signUp: false)
        let accents = Set(Theme.accentPresets.map { color in
            "#" + [color.red, color.green, color.blue].map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
        })
        let sizes = "(() => { const box = s => document.querySelector(s).getBoundingClientRect(), u = box('.ld-side').width / \(Theme.sidebarWidth); return ['.ld-row', '.ld-list .ld-site', '.ld-fav .ld-site', '.ld-fav'].map(s => Math.round(box(s).height / u)).concat(Math.round(box('.ld-pop.plus').width / u)).join() })()"
        for _ in 0..<2 { try await run("document.querySelector('.ld-plus').click(); document.querySelector('[data-act=new-space]').click()") }
        try await run("document.querySelector('.ld-plus').click()")
        // A tile's fill is drawn a point inside its cell on each side.
        let expected = [Theme.rowPlateHeight, Theme.siteIconSize, Theme.siteIconSize, FavoritesGridView.tileHeight(compact: false) - 2, CreationPanel.width]
        try await expect(sizes, expected.map { String(Int($0)) }.joined(separator: ","))
        let drawn = try await read("[...document.querySelectorAll('.ld-space')].map(e => e.style.getPropertyValue('--ld-acc')).join()").split(separator: ",").map(String.init)
        XCTAssertEqual(drawn.count, 5)
        XCTAssertEqual(drawn.filter { !accents.contains($0) }, [])
    }

    /// The maker's words: "you start with something, you move down it, it moves". Each idea reached by scrolling moves the
    /// small Loon and shows the next thing in it, and none of it ticks a step or leaves the page. The maker then asked for
    /// "art incorporation": a painting opens the page and others carry it on, two of them alone with their words.
    func testScrollingMovesTheSmallLoonThroughOneIdeaAtATime() async throws {
        try await open("", signUp: false, motion: true)
        try await run("document.documentElement.style.scrollBehavior = 'auto'")
        let shown = "[...document.querySelectorAll('.beats section')].filter(s => +s.style.opacity === 1).map(s => s.querySelector('h2').innerText.replace(/\\s+/g, ' ')).join() + ' | ' + "
        let painting = "[...document.querySelectorAll('.art picture')].filter(p => +p.style.opacity === 1 && p.firstElementChild.nextElementSibling.naturalWidth).map(p => p.dataset.art).join() + "
        let away = "(document.querySelector('.pond').getBoundingClientRect().top >= innerHeight)"
        try await expect(painting + "' ' + " + away, "lake true")
        let ideas = [
            ("Everything on the side.", "document.querySelector('[data-folder]').getAttribute('aria-expanded')", "true", "lake"),
            ("A space for each part of life.", "document.querySelector('.ld-head').innerText.trim()", "Work", "lake"),
            ("A tap-in from Arc.", away, "true", "green"),
            ("Two pages, one window.", "document.querySelectorAll('.ld-pane').length", "2", "green"),
            ("Peek, then decide.", "document.querySelector('.ld-pk .ld-pt').innerText", "Minnesota", "green"),
            ("The only tracks are yours.", away, "true", "slope"),
            ("The video comes along.", "(document.querySelector('.ld-small svg').getBoundingClientRect().width > 100)", "true", "slope"),
            ("Sign in with a touch.", "document.querySelector('.ld-in').innerText", "You’re signed in.", "slope"),
            ("Your turn.", "document.querySelector('.ld-pane .ld-pt').innerText", "Common loon", "slope")
        ]
        var places = Set<String>()
        for (index, idea) in ideas.enumerated() {
            let at = Double(index + 1) + (index == ideas.count - 1 ? 0 : 0.42)
            try await run("(() => { const s = document.querySelector('.story'), room = s.offsetHeight - innerHeight; scrollTo(0, s.offsetTop + room * \(at) / \(ideas.count)) })()")
            try await expect(painting + "' ' + " + shown + idea.1, idea.3 + " " + idea.0 + " | " + idea.2)
            places.insert(try await read("document.querySelector('.pond').style.transform"))
        }
        XCTAssertGreaterThanOrEqual(places.count, 5)
        try await expect(Self.done, "")
        XCTAssertEqual(sent, [])
    }

    /// The page claims nothing the released Loon cannot do: such an idea says it is coming until a release has it.
    func testWhatTheReleaseCannotDoYetIsLabeled() async throws {
        let labels = "[...document.querySelectorAll('.soon')].filter(s => s.closest('.beats')).map(s => s.closest('section').querySelector('h2').innerText.replace(/\\s+/g, ' ') + ' ' + s.innerText).join()"
        let video = "The video comes along. Coming later"
        for (version, expected) in [("0.1.1", video + ",Sign in with a touch. Coming in 0.1.2"), ("0.1.2", video), ("0.1.10", video)] {
            try await open("", signUp: false, flags: ["--release", "--version", version])
            try await expect(labels, expected)
        }
    }

    /// Loon shows a split as one row only when each of its pages is one of the space's own tabs (docs/macos.md).
    func testASplitIsOneRowOnlyForTheSpacesOwnTabs() async throws {
        try await open("", signUp: false)
        let rows = "document.querySelectorAll('.ld-split').length + ' ' + document.querySelectorAll('.ld-badge').length"
        try await drag("[data-open=contact]", to: ".ld-pane", across: 0.9)
        try await expect(rows, "0 2")
        try await run("document.querySelector('[aria-label=\"Weekend space\"]').click()")
        try await drag("[data-open=sky]", to: ".ld-pane", across: 0.9)
        try await expect(rows, "1 0")
        try await run("document.querySelector('.ld-half .ld-close').click()")
        try await expect("document.querySelector('.ld-pane .ld-pt').innerText + document.querySelectorAll('.ld-split, .ld-badge').length", "Night sky0")
    }

    /// Loon keeps one set of pinned tabs for all its spaces, so a folder made in one is in the others too.
    func testAFolderMadeInOneSpaceIsPinnedInEverySpace() async throws {
        try await open("", signUp: false)
        // The page opens with the small Loon's lower half, its plus button too, below the screen; the story's end shows it whole.
        try await run("(() => { const s = document.querySelector('.story'); scrollTo({ top: s.offsetTop + s.offsetHeight - innerHeight, behavior: 'instant' }) })()")
        try await expect("document.querySelector('.ld-plus').getBoundingClientRect().bottom < innerHeight", "true")
        try await run("document.querySelector('.ld-plus').click(); document.querySelector('[data-act=new-folder]').click()")
        try await run("document.activeElement.value = 'Trip plans'")
        try await press("Enter", in: "document.activeElement")
        try await drag("[data-open=photos]", to: "[data-folder='3']", across: 0.5)
        try await expect(Self.done, "folder")
        let pinned = "(() => { const all = [...document.querySelectorAll('.ld-list > *')]; return all.slice(1, all.findIndex(e => e.matches('.ld-line'))).map(e => e.innerText.trim()).join() })()"
        for space in ["Home", "Weekend", "Work"] {
            try await run("document.querySelector('[aria-label=\"\(space) space\"]').click()")
            try await expect("document.querySelector('.ld-head').innerText.trim()", space)
            try await expect(pinned, "Coming from Arc,Get Loon,Common loon,Trip plans,Cabin photos,Lake house")
            // Every site shows its owner's own icon, so each file has to be there.
            try await expect("[...document.querySelectorAll('.ld-side img')].filter(i => !i.naturalWidth).length", "0")
        }
    }

    /// Its maker asked for no sideways scroll and no last word of a heading alone on its line, also where scroll bars take room.
    func testNothingScrollsSidewaysOrStrandsAWord() async throws {
        for flags in [["--release", "--cask"], ["--release", "--cask", "--christmas"]] {
            try await open("", signUp: true, flags: flags, release: Self.release(), scrollBars: true)
            for width in [320, 390, 620, 900, 999, 1000, 1100, 1239, 1440, 1920] {
                page.setFrameSize(CGSize(width: width, height: 844))
                try await expect("innerWidth", "\(width)")
                for part in ["arc", "ask", "download"] {
                    try await run("location.hash = '\(part)'")
                    try await expect("document.querySelector('.ld-pane section').id", part)
                    try await expect(Self.layoutFaults, "")
                }
            }
        }
    }

    /// Links into earlier versions of the page are still out there.
    func testOldAddressesStillArrive() async throws {
        for (address, part) in [("split", "try"), ("built-in", "more"), ("cost", "ask"), ("email", "ask"), ("install", "download"), ("arc", "arc")] {
            try await open("#" + address, signUp: false)
            try await expect(Self.arrived(part), "true")
        }
        try await expect("document.getElementById('more').open", "false")
        try await open("#more", signUp: false)
        try await expect("document.getElementById('more').open", "true")
    }

    /// Links to one part of the page still arrive when WebKit's own scroll to the top comes after the visitor's first key.
    /// The page is opened again in a frame, so that key and scroll both come in the moment it has loaded.
    func testALinkToAPartSurvivesAKeyPressedAsThePageLoads() async throws {
        try await open("", signUp: true)
        let part = try await page.callAsyncJavaScript("""
            const frame = document.createElement('iframe')
            frame.width = 1280; frame.height = 800; frame.src = location.pathname + '?again#join'
            const loaded = new Promise(done => frame.onload = done)
            document.body.append(frame)
            await loaded
            const inside = frame.contentWindow
            inside.document.body.dispatchEvent(new inside.KeyboardEvent('keydown', { key: 'Shift', bubbles: true }))
            inside.scrollTo({ top: 19, behavior: 'instant' })
            inside.dispatchEvent(new inside.Event('scroll'))
            return inside.document.querySelector('.ld-pane section')?.id ?? 'gone'
            """, contentWorld: .page) as? String
        XCTAssertEqual(part, "ask")
    }

    /// A stand-in never ships as a recording, and the board of requests has no address yet.
    func testThePagePromisesNoRecordingOrBoardItDoesNotHave() async throws {
        try await open("#ask", signUp: false)
        let text = try await read(Self.shownText)
        XCTAssertFalse(text.contains("See what people asked for"), text)
        let missing = "Promise.all([...document.querySelectorAll('video')].flatMap(v => [v.src, v.poster]).map(u => fetch(u, { method: 'HEAD' }).then(r => r.ok ? '' : u)))"
        let answer = try await page.callAsyncJavaScript("return (await \(missing)).join('')", contentWorld: .page) as? String
        XCTAssertEqual(answer, "")
        let recordings = try await read("document.querySelectorAll('.reel video').length")
        XCTAssertEqual(text.contains("See it in the real app."), recordings != "0")
    }

    func testWithoutJavaScriptThePageIsThereToRead() async throws {
        try await open("", signUp: false, javaScript: false)
        try await expect("document.querySelector('#loon-demo img').naturalWidth > 0", "true")
        for part in ["try", "arc", "download", "ask"] {
            try await expect("document.getElementById('\(part)').offsetHeight > 0", "true")
        }
        try await expect("[...document.querySelectorAll('#ask a')].filter(a => a.checkVisibility())[0].getAttribute('href')", "mailto:support@loonbrowser.com")
    }

    /// The page says what the latest release is, read when the site is built.
    func testTheDownloadFollowsTheLatestRelease() async throws {
        let button = "[document.querySelector('.size').innerText, ...['get-top', 'get', 'get-end'].map(i => document.getElementById(i).getAttribute('href'))].join(' ')"
        let needs = "document.querySelector('.facts > :last-child').innerText"
        let warned = "['Open Anyway', 'Chromium'].filter(w => document.getElementById('download').innerText.includes(w)).join()"
        let dmg = "https://github.com/picturesuo/loon/releases/download/v0.1.1/Loon-0.1.1-566.dmg"

        try await open("#more", signUp: false, flags: ["--release"], release: Self.release())
        try await expect(button, "149 MB \(dmg) \(dmg) \(dmg)")
        try await expect(needs, "Apple silicon, macOS 15.4 or later")
        try await expect(warned, "Open Anyway,Chromium")

        try await open("#more", signUp: false, flags: ["--release"], release: Self.release(notarized: true, minimum: "16.0", notes: "Faster."))
        try await expect(needs, "Apple silicon, macOS 16.0 or later")
        try await expect(warned, "")

        // Nothing readable, and an address outside this project's releases: the page keeps its warnings and links to the list.
        for answer in [[:], Self.release(dmg: "https://example.com/Loon.dmg")] {
            try await open("#more", signUp: false, flags: ["--release"], release: answer)
            try await expect(button, " https://github.com/picturesuo/loon/releases/latest https://github.com/picturesuo/loon/releases/latest https://github.com/picturesuo/loon/releases/latest")
            try await expect(warned, "Open Anyway,Chromium")
        }
    }

    func testTheChristmasLookShowsOnlyWhenTheBuildAsksForIt() async throws {
        let usual = "Bring your Arc sidebar home."
        let christmas = "Arc left us a Christmas present: it shut down."
        let picture = "performance.getEntriesByType('resource').some(e => e.name.endsWith('/christmas.png'))"
        for (flags, shown, hidden) in [([], usual, christmas), (["--christmas"], christmas, usual)] {
            try await open("", signUp: false, flags: flags)
            let text = try await read(Self.shownText)
            XCTAssertTrue(text.contains(shown), text)
            XCTAssertFalse(text.contains(hidden), text)
            XCTAssertTrue(text.contains("A Harvard College student from Minnesota builds Loon"), text)
            XCTAssertTrue(text.contains("Not affiliated with Arc, The Browser Company or Harvard University."), text)
            try await expect(picture, flags.isEmpty ? "false" : "true")
        }
    }

    /// The donation button waits for GitHub Sponsors; until then the page offers an email.
    func testSponsorLoonLeadsToGitHubSponsorsOnlyOnceTheBuildSaysItExists() async throws {
        let give = "[...document.querySelectorAll('#ask a')].filter(a => a.checkVisibility() && a.innerText === 'Sponsor Loon').map(a => a.getAttribute('href')).join()"
        try await open("#sponsor", signUp: false)
        try await expect(give, "mailto:support@loonbrowser.com?subject=Sponsoring%20Loon")
        try await open("#sponsor", signUp: false, flags: ["--sponsors"])
        try await expect(give, "https://github.com/sponsors/picturesuo")
    }

    // MARK: The page

    private static let done = "[...document.querySelectorAll('.ld-dot.done')].map(b => b.dataset.pick).join()"
    private static func arrived(_ part: String) -> String {
        "(() => { const r = document.getElementById('\(part)').getBoundingClientRect(); return r.bottom > 0 && r.top < innerHeight })()"
    }

    /// Names each fault at the current width; empty when there is none.
    private static let layoutFaults = """
        (() => {
          const faults = []
          for (const box of [document.documentElement, document.querySelector('.ld-page')]) if (box.scrollWidth > box.clientWidth) faults.push('scrolls sideways')
          const words = root => {
            const found = [], walk = document.createTreeWalker(root, NodeFilter.SHOW_TEXT)
            for (let n; n = walk.nextNode();) for (const w of n.data.matchAll(/\\S+/g)) {
              const range = document.createRange()
              range.setStart(n, w.index); range.setEnd(n, w.index + w[0].length)
              const box = range.getBoundingClientRect()
              if (box.width) found.push({ word: w[0], box })
            }
            return found
          }
          for (const h of document.querySelectorAll('h1, h2, h3')) {
            const all = words(h), last = all.at(-1)
            if (last && all[0].box.top !== last.box.top && all.filter(w => w.box.top === last.box.top).length < 2) faults.push('alone: ' + last.word)
          }
          return faults.join('; ')
        })()
        """

    /// What GitHub answers `gh` for release v0.1.1, shortened to what the build reads.
    private static func release(notarized: Bool = false, minimum: String = "15.4",
                                dmg: String = "https://github.com/picturesuo/loon/releases/download/v0.1.1/Loon-0.1.1-566.dmg",
                                notes: String = "The Chromium engine in this release predates the latest security updates.") -> [String: String] {
        ["latest": """
            {"tag_name": "v0.1.1", "body": "\(notes)", "assets": [
            {"name": "Loon-0.1.1-566.dmg", "browser_download_url": "\(dmg)", "size": 148669097, "url": "https://api.github.com/repos/picturesuo/loon/releases/assets/1"},
            {"name": "release.json", "browser_download_url": "", "size": 1, "url": "https://api.github.com/repos/picturesuo/loon/releases/assets/2"}]}
            """,
         "2": #"{"minimumSystemVersion": "\#(minimum)", "notarized": \#(notarized)}"#]
    }

    /// Wikipedia's answers of December 2026 to a search for "common loon" and for its first result, shortened.
    private nonisolated static let wikipediaAnswers = [
        "/w/api.php": #"""
            {"batchcomplete":"","query":{"searchinfo":{"totalhits":1473},"search":[
            {"ns":0,"title":"Common loon","pageid":183527,"snippet":"The <span class=\"searchmatch\">common</span> <span class=\"searchmatch\">loon</span> or great northern diver (Gavia immer) is a large member of the <span class=\"searchmatch\">loon</span>, or diver, family of birds."},
            {"ns":0,"title":"Loon","pageid":68005,"snippet":"of <span class=\"searchmatch\">loons</span> by Archibald Thorburn."}]}}
            """#,
        "/api/rest_v1/page/summary/Common_loon": #"""
            {"type":"standard","title":"Common loon","description":"Species of freshwater bird",
            "content_urls":{"desktop":{"page":"https://en.wikipedia.org/wiki/Common_loon"}},
            "extract":"The common loon or great northern diver is a large member of the loon, or diver, family of birds."}
            """#
    ]

    private static let title = "document.getElementById('join-title').innerText"
    private static let error = "document.getElementById('join-error').innerText"
    private static let send = "document.getElementById('join-send').innerText"
    private static let shownText = "document.body.innerText"

    private var sent: [String] { service.requests.map { "\($0.method) \($0.path) \($0.body)" } }

    private func open(_ hash: String, signUp: Bool, flags: [String] = [], answer: String = "200 OK", held: Bool = false, wikipedia: Bool = false, javaScript: Bool = true, release: [String: String] = [:], motion: Bool = false, scrollBars: Bool = false) async throws {
        site?.stop()
        service?.stop()
        service = try FixtureServer { path in
            if wikipedia {
                return Self.wikipediaAnswers[path].map {
                    FixtureServer.Route(headers: [("Content-Type", "application/json"), ("Access-Control-Allow-Origin", "*")], body: Data($0.utf8))
                }
            }
            return FixtureServer.Route(status: answer, headers: [("Content-Type", "text/html"), ("Access-Control-Allow-Origin", "*")],
                                body: Data("<p>Done</p>".utf8), holdKey: held ? "post" : nil, holdsHead: held)
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "site-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        // Stands in for gh, so a build reads the test's release and never the network.
        let tools = folder.appendingPathExtension("tools")
        addTeardownBlock { try? FileManager.default.removeItem(at: tools) }
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        for (name, answer) in release { try answer.write(to: tools.appending(path: name), atomically: true, encoding: .utf8) }
        let gh = tools.appending(path: "gh")
        try """
            #!/bin/sh
            for last in "$@"; do case "$last" in repos/*|https://*) of="${last##*/}" ;; esac; done
            exec /usr/bin/jq -r "$last" "$(dirname "$0")/$of"
            """.write(to: gh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
        let build = Process()
        build.environment = ["PATH": tools.path + ":/usr/bin:/bin"]
        build.executableURL = URL(filePath: "/bin/sh")
        build.arguments = [Self.root.appending(path: "site/build.sh").path, folder.path] + (signUp ? ["--sign-up"] : []) + flags
        build.standardOutput = FileHandle.nullDevice
        try build.run()
        build.waitUntilExit()
        XCTAssertEqual(build.terminationStatus, 0)
        let base = service.base.absoluteString
        site = try FixtureServer { path in
            let name = path == "/" ? "index.html" : String(path.dropFirst())
            guard var body = try? Data(contentsOf: folder.appending(path: name)) else { return nil }
            let outside = ["index.html": "https://join.loonbrowser.com", "demo/demo.js": "https://en.wikipedia.org"]
            if let origin = outside[name] {
                body = Data(String(decoding: body, as: UTF8.self).replacingOccurrences(of: origin, with: base)
                    .replacingOccurrences(of: "live: 'https://picturesuo.com/'", with: "live: '\(base)/'").utf8)
            }
            let types = ["html": "text/html; charset=utf-8", "css": "text/css", "js": "text/javascript; charset=utf-8", "png": "image/png", "svg": "image/svg+xml", "jpg": "image/jpeg", "mp4": "video/mp4", "woff2": "font/woff2"]
            return FixtureServer.Route(headers: [("Content-Type", types[(name as NSString).pathExtension] ?? "application/octet-stream")], body: body)
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = javaScript
        // The page's scripts are told the visitor has not asked for reduced motion, whatever the Mac running the test is
        // set to: hosted macOS runners have Reduce Motion on, where the small Loon stands still by design.
        if motion {
            configuration.userContentController.addUserScript(WKUserScript(source: """
                const asked = window.matchMedia.bind(window)
                window.matchMedia = query => asked(query.replace('(prefers-reduced-motion: reduce)', 'not all'))
                """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        // Scroll bars that take room, as on a Mac set to show them always or with a mouse plugged in. Overlay scroll bars,
        // the default with a trackpad, take none and hide a page or pane that is a few pixels too narrow.
        if scrollBars {
            configuration.userContentController.addUserScript(WKUserScript(source: """
                const bars = document.createElement('style')
                bars.textContent = '::-webkit-scrollbar { width: 17px; height: 17px; background: #ccc }'
                document.head.append(bars)
                """, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        page = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
        page.load(URLRequest(url: URL(string: site.base.absoluteString + "/" + hash)!))
        try await expect("location.protocol + document.readyState", "http:complete")
    }

    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func submit(_ email: String) async throws {
        try await run("document.getElementById('join-email').value = '\(email)'; document.getElementById('join-send').click()")
    }

    private func press(_ key: String, in target: String = "document.body", command: Bool = false) async throws {
        try await run("\(target).dispatchEvent(new KeyboardEvent('keydown', { key: '\(key)', metaKey: \(command), bubbles: true, cancelable: true }))")
    }

    private func type(_ words: String) async throws {
        try await run("document.activeElement.value = '\(words)'; document.activeElement.dispatchEvent(new Event('input', { bubbles: true }))")
    }

    /// Drags a tab with the mouse and drops it `across` of the way over the target.
    private func drag(_ from: String, to target: String, across: Double) async throws {
        try await run("""
            (() => {
              const tab = document.querySelector("\(from)"), a = tab.getBoundingClientRect(), b = document.querySelector("\(target)").getBoundingClientRect()
              const send = (to, type, x, y) => to.dispatchEvent(new PointerEvent(type, { bubbles: true, cancelable: true, clientX: x, clientY: y, button: 0, pointerType: 'mouse' }))
              send(tab, 'pointerdown', a.x + 10, a.y + 10)
              send(window, 'pointermove', a.x + 30, a.y + 20)
              send(window, 'pointermove', b.x + b.width * \(across), b.y + b.height / 2)
              send(window, 'pointerup', b.x + b.width * \(across), b.y + b.height / 2)
            })()
            """)
    }

    private func run(_ script: String) async throws { _ = try await page.evaluateJavaScript(script + "; true") }

    private func read(_ script: String) async throws -> String {
        try await page.evaluateJavaScript("String(\(script))") as? String ?? ""
    }

    private func expect(_ script: String, _ value: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        var last = ""
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            last = (try? await read(script)) ?? ""
            if last == value { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("\(script) is \"\(last)\", not \"\(value)\"", file: file, line: line)
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
