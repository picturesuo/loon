// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit

/// A right-click on a link in a WebKit page offers a tab browser's places for it: Open Link in New Tab, in a
/// Background Tab, in Split View and in Peek, ahead of WebKit's own Open Link and in place of its Open Link in New
/// Window. WebKit's items that open an image or video "in New Window" say New Tab, which is where Loon opens them.
/// Selected text's Search with Google searches with the profile's engine in a new tab: WebKit's own item hands the
/// words to Safari through the system's Search With service.
///
/// WebKit names its menu items with identifiers it does not publish, so Loon finds the item by the identifier's
/// text and leaves the menu as WebKit made it when no item carries it (`PageContextMenuTests` pin the text). WebKit
/// does not tell the menu's view which link was clicked either: a script in a world of its own, which pages cannot
/// see or reach, reports the link under each right-click before WebKit asks for its menu. Extensions' page, link,
/// selection and media items are WebKit's own additions to the same menu, below a separator, and stay as they are.
@MainActor
enum PageContextMenu {
    /// The text of WebKit's `_WKMenuItemIdentifierOpenLink`, the item the places go before.
    static let openLink = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierOpenLink")
    /// The text of WebKit's `_WKMenuItemIdentifierOpenLinkInNewWindow`, the item the places replace.
    static let openLinkInNewWindow = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierOpenLinkInNewWindow")
    /// The text of WebKit's `_WKMenuItemIdentifierSearchWeb`, the item Search with the profile's engine replaces.
    static let searchWeb = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierSearchWeb")
    /// The text of WebKit's identifiers for the items that open an image or a video as a popup, which Loon shows as a
    /// new tab beside the page.
    static let opensInNewWindow = [NSUserInterfaceItemIdentifier("WKMenuItemIdentifierOpenImageInNewWindow"),
                                   NSUserInterfaceItemIdentifier("WKMenuItemIdentifierOpenMediaInNewWindow")]
    static let searchIdentifier = NSUserInterfaceItemIdentifier("page.searchWithEngine")

    /// Where a right-clicked link can open, in menu order.
    enum Place: CaseIterable {
        case newTab, backgroundTab, splitView, peek

        var title: String {
            switch self {
            case .newTab: "Open Link in New Tab"
            case .backgroundTab: "Open Link in Background Tab"
            case .splitView: "Open Link in Split View"
            case .peek: "Open Link in Peek"
            }
        }

        var identifier: NSUserInterfaceItemIdentifier {
            switch self {
            case .newTab: NSUserInterfaceItemIdentifier("page.openLinkInNewTab")
            case .backgroundTab: NSUserInterfaceItemIdentifier("page.openLinkInBackgroundTab")
            case .splitView: NSUserInterfaceItemIdentifier("page.openLinkInSplitView")
            case .peek: NSUserInterfaceItemIdentifier("page.openLinkInPeek")
            }
        }
    }

    /// One choice in the menu. The link it opens is kept on the item, so choosing it does not depend on whether the
    /// view, which forgets the link when the menu closes, hears of the close before the item's action.
    final class Choice: NSObject {
        let link: URL
        let place: Place

        init(link: URL, place: Place) {
            self.link = link
            self.place = place
        }
    }

    static let world = WKContentWorld.world(name: "LoonContextMenu")
    static let message = "loonContextMenu"

    /// Listens on the window, in the capture phase, from document start: no page script can run before it, so none
    /// can stop the event reaching it. Only a trusted event counts, so a page cannot name another link by dispatching a
    /// `contextmenu` of its own, and the link is read here, where the page's changes to element prototypes do not
    /// reach. Posts `link`, the link's address, or null when the click was on no link (or one inside a closed shadow
    /// root), and `text`, the selected text, which WebKit has already set to the word under a right-click on
    /// unselected text; text selected in a field counts, never a password field's.
    static let script = WKUserScript(source: """
        (function () {
          var handler = window.webkit.messageHandlers.\(message);
          function selectedText() {
            var field = document.activeElement;
            if (field instanceof HTMLInputElement && field.type === 'password') return '';
            if (field instanceof HTMLTextAreaElement || field instanceof HTMLInputElement) {
              try {
                return field.value.substring(field.selectionStart, field.selectionEnd);
              } catch (error) {
                return '';
              }
            }
            var selection = window.getSelection();
            return selection ? selection.toString() : '';
          }
          function linkOf(node) {
            if (node instanceof HTMLAnchorElement || node instanceof HTMLAreaElement) {
              return node.hasAttribute('href') ? node.href : null;
            }
            if (node instanceof SVGAElement) {
              var href = node.href && node.href.baseVal;
              return href ? new URL(href, node.baseURI).href : null;
            }
            return null;
          }
          window.addEventListener('contextmenu', function (event) {
            if (!event.isTrusted) return;
            var path = event.composedPath();
            var link = null;
            for (var i = 0; i < path.length && link === null; i++) link = linkOf(path[i]);
            handler.postMessage({ link: link, text: selectedText() });
          }, true);
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)

    /// Hands `script`'s reports to the page's own view, which keeps the link until its menu closes.
    final class Messages: NSObject, WKScriptMessageHandler {
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                let view = message.webView as? PageWebView
                let body = message.body as? [String: Any]
                view?.contextMenuLink = body.flatMap { PageContextMenu.link(from: $0["link"] as Any) }
                view?.contextMenuText = body.flatMap { PageContextMenu.searchText(from: $0["text"] as Any) }
            }
        }
    }

    /// The address a report names, when it is one Loon opens in a tab.
    static func link(from body: Any) -> URL? {
        guard let text = body as? String, let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), BrowserTab.webSchemes.contains(scheme) else { return nil }
        return url
    }

    /// The words a search for `body` would send: the selected text with its runs of white space made single spaces;
    /// nil when there are none.
    static func searchText(from body: Any) -> String? {
        guard let text = body as? String else { return nil }
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.isEmpty ? nil : words
    }

    /// Search with the profile's engine in place of WebKit's Search with Google, sending `action` to `target` with the
    /// words. Without the words WebKit's item goes and nothing takes its place, so the menu never hands them to Safari.
    static func offerSearch(_ text: String?, engineName: String?, in menu: NSMenu, target: AnyObject, action: Selector) {
        guard let index = menu.items.firstIndex(where: { $0.identifier == searchWeb }) else { return }
        menu.removeItem(at: index)
        guard let text else { return }
        let item = NSMenuItem(title: engineName.map { "Search with \($0)" } ?? "Search the Web", action: action, keyEquivalent: "")
        item.identifier = searchIdentifier
        item.target = target
        item.representedObject = text
        menu.insertItem(item, at: index)
    }

    /// Names WebKit's image and video items by where they open, a new tab, and drops the empty lines WebKit leaves at
    /// the menu's ends and doubled between its groups.
    static func tidy(_ menu: NSMenu) {
        for item in menu.items where opensInNewWindow.contains(where: { $0 == item.identifier }) {
            item.title = item.title.replacingOccurrences(of: "New Window", with: "New Tab")
        }
        var index = 0
        while index < menu.items.count {
            let item = menu.items[index]
            let isFirst = index == 0, isLast = index == menu.items.count - 1
            if item.isSeparatorItem, isFirst || isLast || menu.items[index + 1].isSeparatorItem {
                menu.removeItem(at: index)
                // A removed last line can leave another one last; look again from the one before it.
                index = max(index - 1, 0)
            } else {
                index += 1
            }
        }
    }

    /// Puts one item per place for `link` before WebKit's Open Link, each sending `action` to `target` with a `Choice`,
    /// and removes WebKit's Open Link in New Window. Without the link, the places or that removed item the menu stays as
    /// it is. Returns whether it changed.
    @discardableResult
    static func offer(_ places: [Place], for link: URL?, in menu: NSMenu, target: AnyObject, action: Selector) -> Bool {
        guard let link, !places.isEmpty,
              let replaced = menu.items.firstIndex(where: { $0.identifier == openLinkInNewWindow }) else { return false }
        let index = menu.items[..<replaced].firstIndex { $0.identifier == openLink } ?? replaced
        menu.removeItem(at: replaced)
        for (offset, place) in places.enumerated() {
            let item = NSMenuItem(title: place.title, action: action, keyEquivalent: "")
            item.identifier = place.identifier
            item.target = target
            item.representedObject = Choice(link: link, place: place)
            menu.insertItem(item, at: index + offset)
        }
        return true
    }
}
