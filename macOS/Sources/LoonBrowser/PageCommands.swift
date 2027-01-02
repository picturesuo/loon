// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit

/// Print…, Share…, Copy Link as Markdown and Duplicate Tab. From the menu bar and the launcher they act on the
/// page with the keyboard; Copy Link as Markdown and Duplicate Tab are also in a page row's menu, acting on that
/// row's page. Print, Share and Copy Link as Markdown work in web app windows too.
enum PageCommands {
    /// `[title](link)`, with the title's square brackets and backslashes escaped so that a title such as
    /// `[Draft] Notes` stays the link's text.
    static func markdownLink(title: String, link: String) -> String {
        var text = ""
        for character in title {
            if character == "[" || character == "]" || character == "\\" { text.append("\\") }
            text.append(character)
        }
        return "[\(text)](\(link))"
    }
}

/// What a page command needs of a page: its title and its address.
struct CommandedPage {
    var title: String
    /// The address the page loads, `name:password@` included, for Duplicate Tab.
    var url: URL
    /// The whole address without `name:password@`, as the address field shows it.
    var link: String

    init?(title: String, url: URL?) {
        guard let url else { return nil }
        let link = AddressDisplay.make(url: url, hasOnlySecureContent: false).link
        guard !link.isEmpty else { return nil }
        self.title = title
        self.url = url
        self.link = link
    }

    @MainActor init?(_ tab: BrowserTab) { self.init(title: tab.displayTitle, url: tab.url) }

    /// `[title](link)` with the link's tracking parameters left out, as Copy Link leaves them out (`CleanLink`).
    var markdown: String { PageCommands.markdownLink(title: title, link: CleanLink.cleaned(link)) }
}

extension ContentViewController {
    /// The page shown here when a page command can act on it: live, on screen, neither failed nor crashed, and
    /// with an address (a blank page has none).
    var commandPage: BrowserTab? {
        guard canFind, let tab = shownTab, CommandedPage(tab) != nil else { return nil }
        return tab
    }
}

extension BrowserApplication {
    /// Print…: macOS's print panel for `tab` as a sheet on `window`; its PDF menu saves the page as a PDF.
    /// A hidden browser never shows the panel, so it prints nothing unless a test answers the panel.
    func printPage(_ tab: BrowserTab, in window: NSWindow?) {
        if tab.engine == .chromium {
            // Chromium shows its own print panel, as a window of its own.
            if !isHidden { tab.chromiumView?.browser?.showPrintPanel() }
            return
        }
        guard let webView = tab.webView, let window else { return }
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        let operation = webView.printOperation(with: info)
        operation.jobTitle = tab.displayTitle
        // WebKit hands over its printing view with an empty frame; the page's size is the one to lay out and preview.
        operation.view?.frame = webView.bounds
        // WebKit draws printed pages only off the main thread: printed on it, the PDF grows without end. The page's
        // view stays out of that thread's way (`PageWebView.displayIfNeeded`).
        operation.canSpawnSeparateThread = true
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        if let printPanelAnswer { printPanelAnswer(operation) } else if isHidden { return }
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// Share…: the system share picker for `tab`'s address, titled with the page's title, below the top of `view`.
    func share(_ tab: BrowserTab, from view: NSView) {
        guard let page = CommandedPage(tab), let url = URL(string: page.link) else { return }
        let item = NSPreviewRepresentingActivityItem(item: url as NSURL, title: page.title, image: nil,
                                                     icon: tab.context.favoriteIcons.artwork(for: url)) // lint-allow: site-icon-plate the share sheet draws its own icon
        if let shareRecorder { return shareRecorder(item) }
        guard !isHidden, view.window != nil else { return }
        let anchor = NSRect(x: view.bounds.midX, y: view.isFlipped ? 8 : view.bounds.maxY - 8, width: 1, height: 1)
        NSSharingServicePicker(items: [item]).show(relativeTo: anchor, of: view, opening: .below)
    }

    /// Copy Link as Markdown: `[title](address)` as text.
    func copyMarkdownLink(of page: CommandedPage) {
        pasteboard.declareTypes([.string], owner: nil)
        pasteboard.setString(page.markdown, forType: .string)
    }
}

// MARK: - Browser windows

extension BrowserWindowController {
    /// The page the menu bar's and the launcher's page commands act on: the one with the keyboard, which is an open
    /// Peek's page while one shows.
    var pageWithKeyboard: BrowserTab? {
        guard let peek = linkPeek?.tab else { return focusedPane.commandPage }
        guard peek.pageView != nil, !peek.isCrashed, peek.pageError == nil, CommandedPage(peek) != nil else { return nil }
        return peek
    }

    /// What Copy Link as Markdown and Duplicate Tab act on: a row menu item's page, else the page with the keyboard.
    /// A row's page that is loaded gives its current title and address; one that is not gives the saved ones.
    func commandedPage(_ sender: Any?) -> CommandedPage? {
        if let id = (sender as? NSMenuItem)?.representedObject as? NodeID { return commandedPage(row: id) }
        return pageWithKeyboard.flatMap { CommandedPage($0) }
    }

    func commandedPage(row id: NodeID) -> CommandedPage? {
        guard let node = state.nodes[id], node.kind.isPage else { return nil }
        if let tab = application.liveTabs[id], tab.hasPageView, !tab.isCrashed, tab.pageError == nil,
           let page = CommandedPage(tab) {
            return page
        }
        return CommandedPage(title: node.displayTitle, url: node.url)
    }

    /// Duplicate Tab and Copy Link as Markdown for a page row with an address.
    func pageCommandItems(for id: NodeID) -> [NSMenuItem] {
        guard commandedPage(row: id) != nil else { return [] }
        return [("Duplicate Tab", #selector(duplicateTab(_:))), ("Copy Link as Markdown", #selector(copyLinkAsMarkdown(_:)))].map {
            let item = NSMenuItem(title: $0.0, action: $0.1, keyEquivalent: "")
            item.target = self
            item.representedObject = id
            return item
        }
    }

    @objc func printPage(_ sender: Any?) {
        guard let tab = pageWithKeyboard else { return }
        application.printPage(tab, in: window)
    }

    @objc func sharePage(_ sender: Any?) {
        guard let tab = pageWithKeyboard else { return }
        application.share(tab, from: linkPeek?.isOpen == true ? linkPeek?.view?.panel ?? focusedPane.view : focusedPane.view)
    }

    @objc func copyLinkAsMarkdown(_ sender: Any?) {
        if performOnChosen(#selector(copyLinkAsMarkdown(_:)), sender) { return }
        guard let page = commandedPage(sender) else { return }
        application.copyMarkdownLink(of: page)
    }

    /// Opens the page's address again as a new temporary tab, just below it when it is a temporary tab of this
    /// space, else at the top of the Tabs list, and shows it. The page itself is left as it is.
    @objc func duplicateTab(_ sender: Any?) {
        guard let page = commandedPage(sender) else { return }
        let source = ((sender as? NSMenuItem)?.representedObject as? NodeID) ?? selectedNodeID
        let temporary = state.children(of: .temporary(spaceID))
        newTab(url: page.url, index: temporary.firstIndex { $0.id == source }.map { $0 + 1 } ?? 0)
    }

    /// Whether a page command can act now; nil for any other menu item.
    func validatePageCommand(_ item: NSMenuItem) -> Bool? {
        switch item.action {
        case #selector(printPage(_:)), #selector(sharePage(_:)): pageWithKeyboard != nil
        case #selector(copyLinkAsMarkdown(_:)), #selector(duplicateTab(_:)): commandedPage(item) != nil
        default: nil
        }
    }
}

// MARK: - Web app windows

extension WebAppWindowController {
    @objc func printPage(_ sender: Any?) {
        guard let tab = content.commandPage else { return }
        application.printPage(tab, in: window)
    }

    @objc func sharePage(_ sender: Any?) {
        guard let tab = content.commandPage else { return }
        application.share(tab, from: content.view)
    }

    @objc func copyLinkAsMarkdown(_ sender: Any?) {
        guard let page = content.commandPage.flatMap({ CommandedPage($0) }) else { return }
        application.copyMarkdownLink(of: page)
    }

    /// Whether a page command can act now; nil for any other menu item. Duplicate Tab has no web app window twin.
    func validatePageCommand(_ item: NSMenuItem) -> Bool? {
        switch item.action {
        case #selector(printPage(_:)), #selector(sharePage(_:)), #selector(copyLinkAsMarkdown(_:)): content.commandPage != nil
        default: nil
        }
    }
}
