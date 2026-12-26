// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The sidebar under the load a migrated library brings, in a hidden window: the selected title read off
/// the drawn pixels for every accent at a strong tint, six spaces with a five-hundred-item imported tree
/// at every width and in compact mode, and fast selection, search and moves around a page with typed
/// input. Offscreen captures draw the glass as a flat stand-in, so they are read for geometry and text
/// contrast only, never for how the material looks.
@MainActor
final class SidebarPressureTests: ShellTestCase {
    var state: BrowserState { browser.state }
    var outline: SidebarOutlineView { window.sidebar.outlineView }

    override func tearDown() async throws {
        ArcImportController.chooseFileOverride = nil
        ArcImportController.previewHandler = nil
        try await super.tearDown()
    }

    private func setSidebar(width: Double, compact: Bool = false) {
        browser.perform([.setSidebarWidth(width), .setCompactSidebar(compact)], in: window)
        window.window?.contentView?.layoutSubtreeIfNeeded()
    }

    /// Imports `text` as an Arc export into the window's profile.
    private func importExport(_ text: String) throws {
        let file = dataDirectory.appending(path: "Arc Data Export.md")
        try Data(text.utf8).write(to: file)
        ArcImportController.chooseFileOverride = { file }
        ArcImportController.previewHandler = { _ in true }
        try performMenu("File", "Import Arc Export File…")
        guard case .imported = ArcImportController.lastOutcome else {
            XCTFail("import did not happen: \(String(describing: ArcImportController.lastOutcome))")
            throw CocoaError(.fileReadUnknown)
        }
    }

    // MARK: Selection over every accent

    /// The title of the selected row, read against the selection's drawn pixels, keeps 4.5:1 for every
    /// accent preset at the strongest tint, in Light and Dark. The first version of the washed selection
    /// drew it at 3.5-3.7:1 in Dark here, because the capture's stand-in for the glass is lighter than the
    /// chrome's estimate of it.
    func testTheSelectedTitleReadsOnTheDrawnSelectionForEveryAccent() async throws {
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        var lowest: [String: Double] = [:]
        browser.setSidebarGlass(.tinted, in: window)
        let strongest = SpaceSettings.tintStrengthRange.upperBound
        // Yellow and gray, which an Arc space can bring, are among the brightest washes.
        for preset in Theme.accentPresets + [RGBAColor(red: 1, green: 1, blue: 0), RGBAColor(red: 0.5, green: 0.5, blue: 0.5)] {
            var settings = try XCTUnwrap(state.spaces[window.spaceID]).settings
            settings.accent = preset
            try browser.tryPerform([.updateSpaceSettings(window.spaceID, settings)])
            XCTAssertTrue(browser.setSidebarStrength(strongest, in: window))
            assertSidebarIsDrawn(with: settings.shownTint(under: .tinted, strength: strongest))
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                let data = try await WindowSnapshot.png(of: window, appearance: NSAppearance(named: name))
                let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
                let row = try XCTUnwrap(outline.rowView(atRow: outline.selectedRow, makeIfNecessary: false) as? TabRowView)
                func sample(_ view: NSView) throws -> NSColor {
                    let rect = view.convert(view.bounds, to: root)
                    let scale = CGFloat(rep.pixelsWide) / root.bounds.width
                    let y = root.isFlipped ? rect.midY : root.bounds.height - rect.midY
                    return try XCTUnwrap(rep.shownColor(x: Int((rect.minX + 12) * scale), y: Int(y * scale)))
                }
                let drawn = try sample(row)
                let cell = try XCTUnwrap(row.subviews.compactMap { $0 as? NodeCellView }.first)
                var title = NSColor.black
                cell.effectiveAppearance.performAsCurrentDrawingAppearance {
                    title = cell.titleLabel.textColor?.usingColorSpace(.sRGB) ?? .black
                }
                let contrast = SidebarChrome.contrast(SidebarChrome.composite(title, over: drawn), drawn)
                lowest[name.rawValue] = min(lowest[name.rawValue] ?? .infinity, contrast)
                XCTAssertGreaterThanOrEqual(contrast, SidebarChrome.minimumContrast,
                                            "selected title on the drawn selection, \(name.rawValue), accent \(preset), tint \(strongest)")
                // AppKit's pictures are freed when the main run loop turns, and nothing else here lets it: without this,
                // every one stays in memory until the test ends, about 1 GB in all.
                await Task.yield()
            }
        }
        print("SIDEBAR-PRESSURE lowest drawn selected-title contrast: \(lowest.sorted { $0.key < $1.key })")
    }

    // MARK: A large migrated library

    /// Six spaces showing an imported tree of about five hundred folders and tabs four levels deep,
    /// at the narrowest, a narrow and a normal width, normal and compact, Light and Dark: the sidebar keeps
    /// its width (or AppKit's floor of 168 pt when 160 is set), the current space's button stays in view,
    /// the tree keeps its rows and selection without a reload, and no row-height note nests in another.
    func testSixSpacesWithALargeImportedTreeKeepTheirWidthRowsAndSelection() async throws {
        var last = window.spaceID
        for index in 1...5 { last = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Space \(index)")) }
        window.show(space: last)
        var export = ""
        for s in 1...5 {
            export += "# Section \(s)\n"
            for f in 1...4 {
                export += "## Folder \(s).\(f)\n"
                for l in 1...4 { export += "- [Link \(s).\(f).\(l)](\(server.url("/page/l\(s)-\(f)-\(l)").absoluteString))\n" }
                for d in 1...2 {
                    export += "### Deep \(s).\(f).\(d)\n#### Deeper \(s).\(f).\(d)\n"
                    for l in 1...8 { export += "- [Leaf \(s).\(f).\(d).\(l)](\(server.url("/page/x\(s)-\(f)-\(d)-\(l)").absoluteString))\n" }
                }
            }
        }
        let requests = server.requests.count
        try importExport(export)
        XCTAssertEqual(state.spaces(in: window.profileID).count, 6)
        let imported = state.nodes.values.filter { $0.container == .kept(window.profileID) }
        XCTAssertEqual(imported.filter { $0.kind == .folder }.count, 105)
        XCTAssertEqual(imported.filter { $0.kind == .tab }.count, 400)
        let leaf = try XCTUnwrap(imported.first { $0.title == "Leaf 5.4.2.8" })
        window.select(node: leaf.id)
        let page = try XCTUnwrap(browser.liveTabs[leaf.id])
        try await waitForLoad(page, title: "Page x5-4-2-8")
        XCTAssertEqual(server.requests.count, requests + 1)

        let rows = outline.numberOfRows
        let selectedRow = window.sidebar.row(of: leaf.id)
        XCTAssertGreaterThan(rows, 505, "every imported folder starts open")
        XCTAssertEqual(outline.selectedRow, selectedRow)
        let bar = window.sidebar.spaceBar
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        for compact in [false, true] {
            for width in [160.0, 200, 260] {
                setSidebar(width: width, compact: compact)
                let narrowest = window.sidebarItem.minimumThickness + window.sidebarWidth - window.sidebar.view.frame.width
                XCTAssertEqual(window.sidebarWidth, max(width, narrowest), accuracy: 0.5, "width \(width), compact \(compact)")
                XCTAssertLessThanOrEqual(window.sidebarWidth, max(width, SidebarViewController.minimumWidth + 8) + 0.5)
                let chip = try XCTUnwrap(bar.chips.first { $0.spaceID == last })
                XCTAssertTrue(bar.showsWhole(chip), "the current space's button is in view at \(width), compact \(compact)")
                for name in [NSAppearance.Name.aqua, .darkAqua] {
                    window.window?.appearance = NSAppearance(named: name)
                    root.displayIfNeeded()
                    XCTAssertEqual(outline.numberOfRows, rows, "no rows lost or added")
                    XCTAssertEqual(outline.selectedRow, selectedRow, "the selection stays on the same row")
                    try await saveScreenshot("sidebar-pressure-large-\(Int(width))-\(compact ? "compact" : "normal")-standin-glass",
                                             appearance: name)
                }
            }
        }
        window.window?.appearance = nil
        XCTAssertLessThanOrEqual(outline.deepestHeightNote, 1, "no row-height note inside another")
        XCTAssertTrue(browser.liveTabs[leaf.id] === page)
        XCTAssertEqual(page.committedNavigationCount, 1, "no reload")
        XCTAssertEqual(server.requests.count, requests + 1)
    }

    /// An import's summary is the longest notice the sidebar shows. It wraps onto as many lines as it
    /// needs at every width, narrow and compact included, so no part of it is cut off.
    func testTheImportSummaryShowsAllOfItsTextAtEveryWidth() throws {
        let link = { (name: String) in self.server.url("/page/\(name)").absoluteString }
        try importExport("# Personal\n- [One](\(link("one")))\n# Work\n- [Four](\(link("four")))\n")
        let work = try XCTUnwrap(state.nodes.values.first { $0.title == "Work" })
        let other = ProfileID(), otherSpace = SpaceID()
        browser.perform([.createProfile(id: other, name: "Other", firstSpaceID: otherSpace)], in: window)
        profileIDs.insert(other.rawValue)
        browser.perform([.move([work.id], to: Location(.kept(other)), crossProfile: .confirmed)], in: window)
        try importExport("# Personal\n- [One](\(link("one")))\n- [Two](\(link("two")))\nA note.\n# Work\n- [Five](\(link("five")))\n")
        let notice = window.sidebar.noticeView
        XCTAssertEqual(notice.text, "Imported 1 link from Arc into your kept tabs, which every space shows. 3 links and folders were already in Loon. "
                       + "1 item was left out because its folder is now in another profile. Skipped 1 line that isn’t a web link.")
        for compact in [false, true] {
            for width in [160.0, 200, 260] {
                setSidebar(width: width, compact: compact)
                // As the window's display cycle does: layout passes until nothing asks for another.
                window.window?.layoutIfNeeded()
                let label = notice.label
                try saveViewScreenshot("notice-\(Int(width))-\(compact ? "compact" : "normal")-standin-glass", view: notice)
                let needed = try XCTUnwrap(label.cell).cellSize(forBounds: NSRect(x: 0, y: 0, width: label.frame.width,
                                                                                  height: .greatestFiniteMagnitude)).height
                XCTAssertGreaterThan(label.frame.width, 0)
                XCTAssertLessThanOrEqual(label.frame.maxX, notice.bounds.maxX, "the text stays inside the notice")
                XCTAssertGreaterThanOrEqual(label.frame.height + 0.5, needed,
                                            "all of the summary shows at \(width) pt, compact \(compact)")
            }
        }
    }

    /// An Arc import puts tabs five levels deep. At 14 pt per level they had 29 pt for their titles in a
    /// 168 pt sidebar ("…") and the selected one 5 pt (blank). The indentation now eases from 14 pt at the
    /// width a 260 pt sidebar gives down to 6 pt at the narrowest: deep titles read, every level still steps
    /// right of its parent, 260 pt looks as before, and resizing or moving keeps the selection, open folders,
    /// keyboard focus, a rename being typed and the page, which never reloads.
    func testDeepImportedRowsKeepReadableTitlesAndVisibleLevelsAtEveryWidth() async throws {
        var export = ""
        for s in 1...2 {
            export += "# Section \(s)\n"
            for f in 1...2 {
                export += "## Folder \(s).\(f)\n- [Link \(s).\(f).1](\(server.url("/page/l\(s)-\(f)").absoluteString))\n"
                export += "### Deep \(s).\(f)\n#### Deeper \(s).\(f)\n"
                for l in 1...3 { export += "- [Leaf \(s).\(f).\(l)](\(server.url("/page/x\(s)-\(f)-\(l)").absoluteString))\n" }
            }
        }
        try importExport(export)
        func node(_ title: String) throws -> Node { try XCTUnwrap(state.nodes.values.first { $0.title == title }, title) }
        let chain = try ["Section 2", "Folder 2.2", "Deep 2.2", "Deeper 2.2", "Leaf 2.2.2"].map(node)
        let selected = try node("Leaf 2.2.3")
        window.select(node: selected.id)
        let page = try XCTUnwrap(browser.liveTabs[selected.id])
        try await waitForLoad(page, title: "Page x2-2-3")
        XCTAssertTrue(window.window!.makeFirstResponder(outline))
        let rows = outline.numberOfRows
        let expanded = state.nodes.values.filter { $0.kind == .folder }.map { ($0.id, $0.isExpanded) }

        func cell(_ id: NodeID) throws -> NodeCellView {
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: window.sidebar.row(of: id), makeIfNecessary: true) as? NodeCellView)
            cell.layoutSubtreeIfNeeded()
            return cell
        }
        func titleRoom(_ id: NodeID) throws -> (shown: CGFloat, needed: CGFloat) {
            let title = try cell(id).titleLabel
            return (title.alignmentRect(forFrame: title.frame).width, title.cell!.cellSize.width)
        }
        func lefts() throws -> [CGFloat] { try chain.map { try cell($0.id).frame.minX } }
        func set(_ width: Double, compact: Bool) throws {
            setSidebar(width: width, compact: compact)
            window.window?.layoutIfNeeded()
        }

        // The list's scroll view keeps overlay scrollers whatever this Mac prefers (a mouse attached, or "Show scroll
        // bars: Always" asks for legacy ones, which would take 17 pt from the rows once the tree is taller than the
        // sidebar): asking it for legacy scrollers leaves them overlay, and the rows keep the sidebar's whole width.
        let scroll = try XCTUnwrap(outline.enclosingScrollView)
        try set(260, compact: false)
        scroll.scrollerStyle = .overlay
        window.window?.layoutIfNeeded()
        let at260 = try lefts()
        XCTAssertEqual(outline.indentationPerLevel, 14, "a 260 pt sidebar keeps its 14 pt levels")
        var overflowed = false
        for style in [NSScroller.Style.overlay, .legacy] {
            for compact in [false, true] {
                for width in [160.0, 200, 260] {
                    try set(width, compact: compact)
                    scroll.scrollerStyle = style
                    window.window?.layoutIfNeeded()
                    let what = "\(width) pt, compact \(compact), \(style == .legacy ? "legacy" : "overlay") scrollers asked for"
                    XCTAssertEqual(scroll.scrollerStyle, .overlay, "the list keeps overlay scrollers at \(what)")
                    if outline.frame.height > scroll.contentView.bounds.height {
                        overflowed = true
                        let sidebarWidth = window.sidebar.view.bounds.width
                        XCTAssertEqual(scroll.contentView.bounds.width, sidebarWidth, accuracy: 0.5, "the clip view is the sidebar's width at \(what)")
                        XCTAssertEqual(outline.frame.width, scroll.contentView.bounds.width, accuracy: 0.5, "the rows are the clip view's width at \(what)")
                    }
                    if width == 260 { XCTAssertEqual(outline.indentationPerLevel, 14, what) }
                    let x = try lefts()
                    for (parent, child) in zip(x, x.dropFirst()) {
                        XCTAssertGreaterThanOrEqual(child - parent, 6, "each level steps right of its parent at \(what)")
                        XCTAssertEqual(child - parent, outline.indentationPerLevel, accuracy: 0.5)
                    }
                    let leaf = try titleRoom(chain[4].id)
                    XCTAssertGreaterThanOrEqual(leaf.shown + 0.5, leaf.needed, "a tab five levels deep shows its whole title at \(what)")
                    let deeper = try titleRoom(chain[3].id)
                    XCTAssertGreaterThanOrEqual(deeper.shown + 0.5, deeper.needed, "its folder's title at \(what)")
                    let chosen = try titleRoom(selected.id)
                    XCTAssertGreaterThanOrEqual(chosen.shown, 40,
                                                "the selected deep tab, beside its close button, shows a readable title at \(what)")
                    XCTAssertFalse(try cell(selected.id).closeButton.isHidden)
                    XCTAssertEqual(outline.selectedRow, window.sidebar.row(of: selected.id))
                    XCTAssertEqual(outline.numberOfRows, rows)
                }
            }
        }
        XCTAssertTrue(overflowed, "the tree is taller than the sidebar at some width, so the scroller matters")
        try set(260, compact: false)
        scroll.scrollerStyle = .overlay
        window.window?.layoutIfNeeded()
        XCTAssertEqual(try lefts(), at260, "back at 260 pt, every row is where it was")
        scroll.scrollerStyle = .legacy
        window.window?.layoutIfNeeded()
        XCTAssertEqual(scroll.scrollerStyle, .overlay)
        XCTAssertEqual(try lefts(), at260, "asking for a legacy scroller moves no row")
        XCTAssertTrue(window.window?.firstResponder === outline, "keyboard focus stays in the list")

        // A rename typed into a deep folder survives dragging the divider, which changes the indentation under it.
        // (The width is saved 0.4 s after the drag, and that save, like any change to the library, reloads the
        // outline and ends the rename, keeping what was typed; that path is not this test's.)
        try set(160, compact: false)
        window.sidebar.beginRename(chain[3].id)
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView, "rename field is editing")
        editor.selectAll(nil)
        editor.insertText("Deeper, renamed", replacementRange: editor.selectedRange())
        let indent = outline.indentationPerLevel
        window.splitController.splitView.setPosition(220, ofDividerAt: 0)
        window.window?.layoutIfNeeded()
        XCTAssertGreaterThan(outline.indentationPerLevel, indent, "the drag changed the indentation")
        XCTAssertEqual(window.sidebar.renamingNodeID, chain[3].id)
        XCTAssertEqual((window.window?.firstResponder as? NSTextView)?.string, "Deeper, renamed", "the draft is kept")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(state.nodes[chain[3].id]?.title, "Deeper, renamed")

        // Moving the live tab up two levels puts it at its new level's indentation, still the same page.
        XCTAssertTrue(window.moveNodes([selected.id], to: Location(.kept(window.profileID), parent: chain[1].id), takeSelection: false))
        window.window?.layoutIfNeeded()
        XCTAssertEqual(try cell(selected.id).frame.minX, try cell(chain[2].id).frame.minX, accuracy: 0.5, "beside Deep 2.2 now")
        XCTAssertEqual(outline.selectedRow, window.sidebar.row(of: selected.id))
        for (id, isExpanded) in expanded { XCTAssertEqual(state.nodes[id]?.isExpanded, isExpanded) }
        XCTAssertTrue(browser.liveTabs[selected.id] === page)
        XCTAssertEqual(page.committedNavigationCount, 1, "no reload")
        XCTAssertEqual(server.count("/page/x2-2-3"), 1)
        XCTAssertLessThanOrEqual(outline.deepestHeightNote, 1)
    }

    // MARK: The space bar

    /// The space bar rebuilds its chips whenever the profile's spaces change: a new window, spaces added and
    /// deleted, another profile shown. Each rebuild used to ask AppKit at once for the new chips' size and for the
    /// strip's old frame, which the strip holds as constraints, so AppKit broke one ("Conflicting constraints
    /// detected", 233 times in one browser run). None is broken now, at any width or in compact mode, and every chip
    /// shows whole, follows ⌃-number and ⌃⌘→, and takes drops.
    func testTheSpaceBarRebuildsItsChipsWithoutBreakingAConstraint() async throws {
        let bar = window.sidebar.spaceBar
        let home = window.spaceID
        let tab = try await openTab("/page/far", title: "Page far")
        func chipInView(_ space: SpaceID) throws -> Bool {
            window.window?.layoutIfNeeded()
            return bar.showsWhole(try XCTUnwrap(bar.chips.first { $0.spaceID == space }))
        }
        var spaces = [home]
        for index in 1...7 { spaces.append(try XCTUnwrap(window.createSpace(in: window.profileID, name: "Space \(index)"))) }
        XCTAssertEqual(bar.chips.map(\.spaceID), spaces)
        for compact in [false, true] {
            for width in [160.0, 200, 260] {
                setSidebar(width: width, compact: compact)
                window.window?.layoutIfNeeded()
                XCTAssertTrue(bar.chips.allSatisfy(bar.showsWhole), "the strip holds its chips at \(width) pt")
                XCTAssertLessThanOrEqual(window.sidebarWidth, max(width, SidebarViewController.minimumWidth + 8) + 0.5, "eight chips never widen the sidebar")
                XCTAssertTrue(try chipInView(home))
            }
        }
        setSidebar(width: 200, compact: false)

        try performMenu("Spaces", "Space 8")
        XCTAssertEqual(window.spaceID, spaces[7])
        XCTAssertTrue(try chipInView(spaces[7]), "after ⌃8 the last space's button shows")
        try performMenu("Spaces", "Next Space")
        XCTAssertEqual(window.spaceID, home, "⌃⌘→ wraps to the first space")
        XCTAssertTrue(try chipInView(home))

        browser.perform([.deleteSpace(spaces[3]), .deleteSpace(spaces[5])], in: window)
        XCTAssertEqual(bar.chips.map(\.spaceID), spaces.filter { $0 != spaces[3] && $0 != spaces[5] })
        let other = ProfileID(), otherSpace = SpaceID()
        browser.perform([.createProfile(id: other, name: "Other", firstSpaceID: otherSpace)], in: window)
        profileIDs.insert(other.rawValue)
        window.show(space: otherSpace)
        XCTAssertEqual(bar.chips.map(\.spaceID), [otherSpace])
        window.show(space: home)
        XCTAssertEqual(bar.chips.count, 6)
        XCTAssertTrue(bar.chips.allSatisfy(bar.showsWhole))

        let drag = try dragPasteboard(for: [tab.nodeID])
        let last = try XCTUnwrap(bar.chips.last)
        XCTAssertEqual(last.draggingEntered(drag), .move)
        XCTAssertTrue(last.performDragOperation(drag))
        XCTAssertEqual(state.nodes[tab.nodeID]?.container, .temporary(spaces[7]))
        XCTAssertEqual(tab.committedNavigationCount, 1, "the page moved without a reload")
    }

    // MARK: Fast work around a live page

    /// A page with typed input stays the same page while the person clicks quickly through imported tabs,
    /// searches, moves the page into an imported folder, out of it and onto another space's button, and the sidebar
    /// reloads many times: each imported page loads once however often it is selected, and selection and
    /// open folders survive every reload.
    func testFastSelectionSearchAndMovesKeepTheLivePage() async throws {
        let home = window.spaceID
        let formTab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/form").absoluteString)
        try await waitForLoad(formTab, title: "Form")
        try await js("document.getElementById('field').value = 'still here'", in: formTab)
        let raw = try await js("return window.__token", in: formTab)
        let token = try XCTUnwrap(raw as? String)
        let webView = try XCTUnwrap(formTab.webView)
        let work = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Work"))

        let names = ["alpha", "beta", "gamma", "delta", "epsilon", "zeta"]
        try importExport("# Reading\n" + names.map { "- [Read \($0)](\(server.url("/page/\($0)").absoluteString))\n" }.joined()
                                   + "## Later\n- [Read later](\(server.url("/page/later").absoluteString))\n")
        let reading = try XCTUnwrap(state.nodes.values.first { $0.title == "Reading" })
        let later = try XCTUnwrap(state.nodes.values.first { $0.title == "Later" })
        let tabs = names.map { name in state.nodes.values.first { $0.title == "Read \(name)" }! }

        // Three quick passes over the imported tabs, then back to the page with typed input.
        for _ in 1...3 {
            for tab in tabs { clickRow(of: tab.id) }
        }
        for tab in tabs {
            let live = try XCTUnwrap(browser.liveTabs[tab.id])
            try await waitForLoad(live)
        }
        for name in names { XCTAssertEqual(server.count("/page/\(name)"), 1, "\(name) loaded once") }
        clickRow(of: formTab.nodeID)
        XCTAssertTrue(window.selectedTab === formTab)

        // Search for the folder, then open a tab by search.
        try performMenu("File", "Search Tabs and Spaces…")
        let bar = try XCTUnwrap(window.commandBar)
        bar.setQuery("read later")
        XCTAssertEqual(bar.results.first?.title, "Read later")
        XCTAssertEqual(bar.selectedEntry?.title, "Read later")
        bar.activateSelection()
        XCTAssertEqual(window.spaceID, home)
        let laterTab = try XCTUnwrap(browser.liveTabs[try XCTUnwrap(window.selectedNodeID)])
        try await waitForLoad(laterTab)
        XCTAssertEqual(server.count("/page/later"), 1)

        // Move the live page into the imported folder, out of it again, then onto the Work button.
        XCTAssertTrue(window.moveNodes([formTab.nodeID], to: Location(.kept(window.profileID), parent: later.id), takeSelection: false))
        XCTAssertEqual(state.nodes[formTab.nodeID]?.parentID, later.id)
        window.show(space: work)
        window.select(node: formTab.nodeID)
        XCTAssertTrue(window.selectedTab === formTab, "a kept page is the same page in every space")
        window.show(space: home)
        window.select(node: formTab.nodeID)
        browser.perform([.unkeepTab(formTab.nodeID, into: home)], in: window)
        let drag = try dragPasteboard(for: [formTab.nodeID])
        let workChip = try XCTUnwrap(window.sidebar.spaceBar.chips.first { $0.spaceID == work })
        XCTAssertTrue(workChip.performDragOperation(drag))
        XCTAssertEqual(state.nodes[formTab.nodeID]?.container.spaceID, work)
        XCTAssertEqual(window.sidebar.noticeView.text, "“Form” moved to Work.")

        // The sidebar reloads on every selection; twenty more keep what is selected and open.
        let selected = window.selectedNodeID
        browser.perform([.setFolderExpanded(later.id, false)], in: window)
        let expanded = state.nodes.values.filter { $0.kind == .folder && $0.container == .kept(window.profileID) }.map { ($0.id, $0.isExpanded) }
        for _ in 1...20 { window.sidebar.reload() }
        XCTAssertEqual(window.selectedNodeID, selected)
        for (id, isExpanded) in expanded {
            XCTAssertEqual(outline.isItemExpanded(window.sidebar.item(.node(id))), isExpanded, state.nodes[id]?.title ?? "")
        }
        XCTAssertTrue(outline.isItemExpanded(window.sidebar.item(.node(reading.id))))

        window.show(space: work)
        window.select(node: formTab.nodeID)
        XCTAssertTrue(browser.liveTabs[formTab.nodeID] === formTab, "same live tab")
        XCTAssertTrue(formTab.webView === webView, "same web view")
        let value = try await js("return document.getElementById('field').value", in: formTab) as? String
        XCTAssertEqual(value, "still here")
        let now = try await js("return window.__token", in: formTab) as? String
        XCTAssertEqual(now, token, "same JS heap")
        XCTAssertEqual(server.count("/form"), 1, "no second request")
        XCTAssertEqual(formTab.committedNavigationCount, 1, "no reload")
        for name in names { XCTAssertEqual(server.count("/page/\(name)"), 1) }
        XCTAssertLessThanOrEqual(outline.deepestHeightNote, 1)
    }
}
