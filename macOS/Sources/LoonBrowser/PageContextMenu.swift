// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit

/// A right-click on a link in a WebKit page offers a tab browser's places for it: Open Link in New Tab, in a
/// Background Tab, in Split View and in Peek, where WebKit's own menu offers Open Link in New Window.
///
/// WebKit names its menu items with identifiers it does not publish, so Loon finds the item by the identifier's
/// text and leaves the menu as WebKit made it when no item carries it (`PageContextMenuTests` pin the text). WebKit
/// does not tell the menu's view which link was clicked either: a script in a world of its own, which pages cannot
/// see or reach, reports the link under each right-click before WebKit asks for its menu. Extensions' page, link,
/// selection and media items are WebKit's own additions to the same menu, below a separator, and stay as they are.
@MainActor
enum PageContextMenu {
    /// The text of WebKit's `_WKMenuItemIdentifierOpenLinkInNewWindow`, the item the places replace.
    static let openLinkInNewWindow = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierOpenLinkInNewWindow")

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
    /// reach. Posts the link's address, or null when the click was on no link (or one inside a closed shadow root).
    static let script = WKUserScript(source: """
        (function () {
          var handler = window.webkit.messageHandlers.\(message);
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
            handler.postMessage(link);
          }, true);
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)

    /// Hands `script`'s reports to the page's own view, which keeps the link until its menu closes.
    final class Messages: NSObject, WKScriptMessageHandler {
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                (message.webView as? PageWebView)?.contextMenuLink = PageContextMenu.link(from: message.body)
            }
        }
    }

    /// The address a report names, when it is one Loon opens in a tab.
    static func link(from body: Any) -> URL? {
        guard let text = body as? String, let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), BrowserTab.webSchemes.contains(scheme) else { return nil }
        return url
    }

    /// Puts one item per place for `link` where WebKit's Open Link in New Window is, each sending `action` to `target`
    /// with a `Choice`. Without the link, the places or WebKit's item the menu stays as it is. Returns whether it changed.
    @discardableResult
    static func offer(_ places: [Place], for link: URL?, in menu: NSMenu, target: AnyObject, action: Selector) -> Bool {
        guard let link, !places.isEmpty,
              let index = menu.items.firstIndex(where: { $0.identifier == openLinkInNewWindow }) else { return false }
        menu.removeItem(at: index)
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
