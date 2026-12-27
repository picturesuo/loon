// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import LoonCore
import WebKit

@MainActor
final class BoostPage {
    private static let world = WKContentWorld.world(name: "Loon.Boosts")
    private weak var webView: WKWebView?
    private weak var library: BrowserApplication?
    private let profile: BrowserProfile
    private var pending: String?
    private var committed: String?
    private var installed: String?
    private var applied: String?
    private var styledSites = Set<String>()

    init(_ view: WKWebView, library: BrowserApplication, profile: BrowserProfile) {
        self.profile = profile
        webView = view
        self.library = library
        library.boostPages.add(self)
    }

    func show(_ url: URL?, commit: Bool = false) {
        pending = Boost.site(of: url)
        if commit {
            committed = pending
            applied = nil
        }
        refresh(restoredDocument: commit)
    }

    func refresh(restoredDocument: Bool = false) {
        guard let view = webView, let library else { return }
        let boosts = library.holdsRestore ? [] : library.state.boosts
        let next = Self.script(for: pending, boosts: boosts)
        if installed != next {
            let controller = view.configuration.userContentController
            controller.removeAllUserScripts()
            profile.installScripts(on: controller)
            if let next, let pending {
                styledSites.insert(pending)
                controller.addUserScript(WKUserScript(source: next, injectionTime: .atDocumentStart,
                                                      forMainFrameOnly: false, in: Self.world))
            }
            installed = next
        }
        // A provisional load may fail. Edits still belong to the document on screen until commit.
        let live = committed == pending ? next : Self.script(for: committed, boosts: boosts)
        // Back-forward cache can bring back a document styled before the last Boost was deleted.
        guard let committed, live != applied || (restoredDocument && styledSites.contains(committed)) else { return }
        if live != nil { styledSites.insert(committed) }
        applied = live
        let update = live ?? Self.applyInFrames("frame.clearBoost?.();")
        view.evaluateJavaScript(update, in: nil, in: Self.world, completionHandler: nil)
    }

    private static func script(for site: String?, boosts: [Boost]) -> String? {
        guard let site else { return nil }
        let styles = boosts.filter { $0.enabled && $0.site == site }.map(\.style).filter { !$0.isEmpty }
        guard !styles.isEmpty, let data = try? JSONEncoder().encode([site] + styles) else { return nil }
        // Separate sheets keep an unfinished rule in one editor from swallowing the next Boost.
        return applyInFrames("""
          const { document, location, CSSStyleSheet } = frame;
          const [site, ...styles] = \(String(decoding: data, as: UTF8.self));
          if (!['http:', 'https:'].includes(location.protocol) || location.hostname.replace(/^www[.]/, '') !== site) return;
          if (frame.updateBoost?.(styles)) return;
          const sheets = styles.map(css => {
            const sheet = new CSSStyleSheet();
            sheet.replaceSync(css);
            return sheet;
          });
          const remove = () => document.adoptedStyleSheets.filter(s => !sheets.includes(s));
          function adopt() {
            if (sheets.some(s => !document.adoptedStyleSheets.includes(s))) document.adoptedStyleSheets = [...remove(), ...sheets];
          }
          let timer;
          function watch() {
            frame.clearInterval(timer);
            if (!document.hidden) { adopt(); timer = frame.setInterval(adopt, 1000); }
          }
          frame.updateBoost = next => {
            if (next.length !== sheets.length) { frame.clearBoost(); return false; }
            sheets.forEach((sheet, i) => sheet.replaceSync(next[i]));
            adopt();
            return true;
          };
          frame.clearBoost = () => {
            frame.clearInterval(timer);
            document.removeEventListener('visibilitychange', watch);
            document.adoptedStyleSheets = remove();
            delete frame.updateBoost;
            delete frame.clearBoost;
          };
          document.addEventListener('visibilitychange', watch);
          adopt();
          watch();
          """)
    }

    // WebKit runs the user script in each new frame. A live evaluation starts only in the main
    // frame, so visit its already loaded same-origin children in their own document realms.
    private static func applyInFrames(_ body: String) -> String {
        """
        (function apply(frame) {
          for (const element of frame.document.querySelectorAll('iframe, frame')) {
            if (element.contentDocument) apply(element.contentWindow);
          }
          \(body)
        })(window);
        """
    }
}

extension BrowserApplication {
    var boostLibrary: BrowserApplication { privateParent ?? self }

    func refreshBoosts() {
        for page in boostPages.allObjects { page.refresh() }
        for editor in boostEditors.allObjects { editor.refresh() }
        SettingsWindowController.shared(for: self)?.boostsIfShown?.reload()
        for window in windows + privateBrowsers.flatMap(\.windows) {
            window.sidebar.refreshBoostButton()
            window.sitePanel?.refresh()
        }
    }
}

extension Boost {
    static let tints = [(name: "Amber", color: "#ffad33"), (name: "Rose", color: "#ff6699"),
                        (name: "Mint", color: "#35cc99"), (name: "Blue", color: "#4488ff")]

    /// What draws code. GitHub, Go's and Rust's documentation, W3Schools, Jupyter and the CodeMirror, Monaco and Ace
    /// editors give the font to an element of their own, so it goes by their class names. A fixed-width font alone does
    /// not tell: news sites set labels and dates in one.
    private static let code = "pre, code, kbd, samp, tt, .code, .code-header, .w3-code, .blob-code, .react-code-text, .cm-editor, .monaco-editor, .ace_editor, .jp-RenderedText"

    /// What draws icons with a font. Most are empty elements the site's CSS puts a character in, whatever their class is
    /// called; Google's fonts turn an icon's name into its picture. A field's words are not its content, so it looks empty.
    private static let icons = #"i, md-icon, [class*="material-icons"], [class*="material-symbols"], [class*="google-symbols"], :empty:not(input, textarea)"#

    /// Everything a chosen font goes on. An element left out still inherits it unless the site gave that element a font
    /// of its own. `:where` adds no weight, so a plain rule in the Boost's own CSS still wins.
    private static let words = "body, body *:not(:where(\(code), :is(\(code)) *, \(icons)))"

    var style: String {
        var rules = [String]()
        // A generic family is a keyword only when written plainly; quoted, it names a font a page may declare.
        let family = look.font.flatMap { Self.genericFonts.contains($0) ? $0 : Self.fonts.contains($0) ? "'\($0)'" : nil }
        if let family { rules.append("\(Self.words) { font-family: \(family) !important }") }
        var declarations = [String]()
        if let size = look.textSize, Self.sizeRange.contains(size) { declarations.append("font-size: \(size)px !important") }
        if let casing = look.letterCase, Self.cases.contains(casing) { declarations.append("text-transform: \(casing) !important") }
        if !declarations.isEmpty { rules.append("body, body * { \(declarations.joined(separator: "; ")) }") }
        if let tint = look.tint, tint.wholeMatch(of: /#[0-9A-Fa-f]{6}/) != nil {
            rules.append("html::after { content: ''; position: fixed; inset: 0; pointer-events: none; z-index: 2147483647; background: \(tint)22 !important }")
        }
        for selector in selectors { rules.append("\(selector) { display: none !important }") }
        // Incomplete CSS while typing must not swallow generated rules.
        rules.append(css)
        return rules.joined(separator: "\n")
    }
}
