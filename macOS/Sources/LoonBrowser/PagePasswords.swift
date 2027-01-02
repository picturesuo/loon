// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation
import LoonChromium
import WebKit

/// A tab's saved passwords at work: filling a sign-in form as its page loads on the origin a login was saved on,
/// Loon's own list of the site's logins under a field the person clicks (`PasswordList`), and Save or Update after a
/// sign-in.
///
/// Each document's fields reach it from `LoonPasswordScript.h`, which WebKit runs in a world of Loon's own in every
/// frame and the Chromium helper in each document. Which document a password may go to is `PasswordRule`'s, from the
/// origins the engine reports; a page learns a saved password only once it is filled in.
@MainActor
final class PagePasswords {
    /// A document that reported its fields: its origin as the engine has it (nil when it is not a web origin Loon
    /// trusts), and the way to answer it: a login, or whether Loon's list is open and has a row chosen.
    struct Frame {
        let origin: SiteOrigin?
        let isMain: Bool
        let fill: @MainActor (String) -> Void
    }

    /// Called once Loon has done all a document's report asks, the fill it sent included: a test seam, so a test can
    /// tell that nothing was filled from a report that was handled.
    static var handled: @MainActor (_ kind: String, _ frame: Frame) -> Void = { _, _ in }

    /// A sign-in left unasked this long is forgotten, as `PasskeyOffer` forgets one.
    private static let patience: Duration = .seconds(15 * 60)

    /// A sign-in sent, kept in memory only until Loon has asked about it.
    private struct Sent {
        let origin: PasswordOrigin
        let user: String
        let password: String
        let time = ContinuousClock.now
    }

    /// A step that asked only for the name, for the password step after it.
    private struct Name {
        let site: String
        let user: String
        let time = ContinuousClock.now
    }

    private struct Place: Equatable {
        let commit: Int
        let url: URL?
    }

    private weak var tab: BrowserTab?
    private var sent: Sent?
    private var name: Name?
    private var lookedAt: Place?
    private(set) var look: Task<Void, Never>?
    private var prompt: PagePrompt?
    /// The list shown under a field, the document it was shown for, and the logins of its rows.
    private(set) var list: PasswordList?
    /// The profiles whose passwords could not be read after a sign-in, and that were told so in this run.
    private static var toldUnreadable: Set<UUID> = []
    private var listed: (frame: Frame, logins: [SavedPassword], document: Int)?

    init(_ tab: BrowserTab) { self.tab = tab }

    /// Whether the Touch ID offer must wait: a sign-in's password is still to be asked about.
    var holdsOffer: Bool { sent != nil || prompt != nil }

    private func place(of tab: BrowserTab) -> Place { Place(commit: tab.committedNavigationCount, url: tab.committedURL) }

    // MARK: What a document reports

    func heard(_ kind: String, _ json: String, from frame: Frame, keyRead: Bool = false) {
        guard let tab, !tab.isClosed else { return }
        // After an update macOS asks for the Mac's password before it gives Loon the key: wait for that off the main
        // thread, then take the report again, once. A click is dropped if the tab has gone to another page meanwhile,
        // where its list would open over a page that never asked. A report of fields is not: it can come before the
        // commit that counts its document, and its script takes a fill only for its own origin and empty fields.
        if !keyRead, ["fields", "pick"].contains(kind), let store = tab.context.passwords, store.needsKey {
            let document = tab.committedNavigationCount
            Task { [weak self, weak tab] in
                await store.readKey()
                guard let tab, kind != "pick" || tab.committedNavigationCount == document else { return Self.handled(kind, frame) }
                self?.heard(kind, json, from: frame, keyRead: true)
            }
            return
        }
        let data = Data(json.utf8)
        switch kind {
        case "fields": fillAsItLoads(frame, user: (try? JSONDecoder().decode(Fields.self, from: data))?.user ?? "", in: tab)
        case "pick":
            guard let box = try? JSONDecoder().decode(Box.self, from: data) else { break }
            showList(under: box, in: frame, tab: tab)
        case "key":
            guard let key = try? JSONDecoder().decode(Key.self, from: data), isListed(frame) else { break }
            listKey(key.key, in: tab)
        case "close":
            if isListed(frame) { closeList(tellingPage: false) }
        case "sent":
            guard let login = try? JSONDecoder().decode(SentFields.self, from: data) else { break }
            signInSent(login, from: frame, in: tab)
        default: break
        }
        Self.handled(kind, frame)
    }

    private struct Box: Decodable { let x, y, width, height: Double }
    private struct Fields: Decodable { let user: String }
    private struct Key: Decodable { let key: String }
    private struct SentFields: Decodable { let user, password: String }

    /// The logins `frame` may be handed. Silent when the file or its key cannot be read: filling is never worth a
    /// notice on page after page, and Settings > Passwords and the next save say so (`PasswordKeys.cached`).
    private func logins(for frame: Frame, in tab: BrowserTab, onLoad: Bool) -> [SavedPassword] {
        guard let store = tab.context.passwords, let origin = PasswordOrigin(frame.origin),
              let found = try? store.logins(on: origin.site) else { return [] }
        let top = topOrigin(of: frame, in: tab)
        return found.filter {
            onLoad ? PasswordRule.fillsOnLoad($0.origin, frame: frame.origin, top: top)
                : PasswordRule.mayFill($0.origin, frame: frame.origin, top: top)
        }
    }

    /// The top document's origin for a report of `frame`: the frame's own for the top document, since a document can
    /// report its fields before the tab has taken its address; else the committed page's, never the address of a
    /// navigation still on its way, which a page of another site can start toward the saved site around its frame.
    private func topOrigin(of frame: Frame, in tab: BrowserTab) -> SiteOrigin? {
        frame.isMain ? frame.origin : SiteOrigin(url: tab.committedURL)
    }

    /// Fills the first login, or with `user` the one of that name, the name the sign-in already holds.
    private func fillAsItLoads(_ frame: Frame, user: String, in tab: BrowserTab) {
        let found = logins(for: frame, in: tab, onLoad: true)
        guard let login = user.isEmpty ? found.first : found.first(where: { $0.user == user }) else { return }
        fill(login, into: frame, load: true)
    }

    // MARK: The list under a field

    private func isListed(_ frame: Frame) -> Bool {
        guard let listed else { return false }
        return listed.frame.origin == frame.origin && listed.frame.isMain == frame.isMain
    }

    private func showList(under box: Box, in frame: Frame, tab: BrowserTab) {
        closeList(tellingPage: false)
        guard !tab.isClosed, let view = tab.pageView, view.window != nil, let container = view.superview else { return }
        let found = logins(for: frame, in: tab, onLoad: false)
        guard !found.isEmpty, let own = PasswordOrigin(frame.origin) else { return }
        let rows = found.map { login in
            let user = login.user.isEmpty ? "No user name" : PasskeyStore.shownName(login.user)
            return PasswordList.Row(user: user, site: login.origin == own.text ? nil : login.shownOrigin,
                                    date: Self.shownDate(login.modified))
        }
        let list = PasswordList(rows: rows)
        list.onPick = { [weak self] index in self?.pick(index) }
        list.onSettings = { [weak self, weak tab] in
            self?.closeList(tellingPage: true)
            tab?.context.showPasswords()
        }
        list.frame = container.convert(place(list, under: box, in: frame, view: view, tab: tab), from: view)
        container.addSubview(list)
        self.list = list
        listed = (frame, found, tab.committedNavigationCount)
        tell(frame, ["list": true, "chosen": false])
    }

    /// Under the field, or above it where the page has no room below, at the field's width and never narrower than
    /// `PasswordList.minimumWidth`, in the page view's own coordinates. A frame's field, whose place in the page only
    /// its parent knows, gets the list at the pointer, or at the page's top left when the person came by keyboard.
    private func place(_ list: PasswordList, under box: Box, in frame: Frame, view: NSView, tab: BrowserTab) -> NSRect {
        let zoom = tab.pageZoom ?? 1, bounds = view.bounds
        var field = NSRect(x: box.x * zoom, y: box.y * zoom, width: box.width * zoom, height: box.height * zoom)
        if !frame.isMain {
            field = NSRect(x: 0, y: 0, width: PasswordList.minimumWidth, height: 0)
            if let window = view.window {
                let pointer = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
                if bounds.contains(pointer) { field.origin = NSPoint(x: pointer.x, y: view.isFlipped ? pointer.y : bounds.height - pointer.y) }
            }
        }
        let width = min(max(field.width, PasswordList.minimumWidth), bounds.width - 16)
        let height = list.height(for: width)
        let x = min(max(field.minX, 8), bounds.width - width - 8)
        let below = field.maxY + 4
        let top = below + height <= bounds.height || field.minY - 4 - height < 0 ? below : field.minY - 4 - height
        // From the page's top-left coordinates to the view's, which may count from its bottom.
        return NSRect(x: x, y: view.isFlipped ? top : bounds.height - top - height, width: width, height: height)
    }

    private func listKey(_ key: String, in tab: BrowserTab) {
        guard let list, let listed else { return }
        switch key {
        case "down", "up":
            list.move(by: key == "down" ? 1 : -1)
            tell(listed.frame, ["list": true, "chosen": list.chosen != nil])
        case "enter": list.pressChosen()
        default: closeList(tellingPage: true)
        }
    }

    private func pick(_ index: Int) {
        guard let tab, let listed, listed.logins.indices.contains(index), !tab.isClosed,
              tab.committedNavigationCount == listed.document else { return closeList(tellingPage: true) }
        closeList(tellingPage: false)
        fill(listed.logins[index], into: listed.frame, load: false)
    }

    /// Takes the list away; with `tellingPage`, the document's script learns it is closed, which it otherwise knows.
    func closeList(tellingPage: Bool) {
        if tellingPage, let listed { tell(listed.frame, ["list": false]) }
        list?.removeFromSuperview()
        list = nil
        listed = nil
    }

    private func tell(_ frame: Frame, _ answer: [String: Any]) {
        guard let origin = PasswordOrigin(frame.origin) else { return }
        var answer = answer
        answer["origin"] = origin.text
        guard let data = try? JSONSerialization.data(withJSONObject: answer), let json = String(data: data, encoding: .utf8) else { return }
        frame.fill(json)
    }

    private static func shownDate(_ date: Date) -> String {
        let sameYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        return date.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
    }

    private func fill(_ login: SavedPassword, into frame: Frame, load: Bool) {
        tell(frame, ["user": login.user, "password": login.password, "load": load])
    }

    // MARK: Saving

    private func signInSent(_ fields: SentFields, from frame: Frame, in tab: BrowserTab) {
        guard tab.context.promptPolicy == .ask, !tab.context.profile.isPrivate, tab.context.passwords != nil,
              let origin = PasswordRule.savedOrigin(frame: frame.origin, top: topOrigin(of: frame, in: tab)) else { return }
        guard !fields.password.isEmpty else {
            if !fields.user.isEmpty { name = Name(site: origin.site, user: fields.user) }
            return
        }
        var user = fields.user
        if user.isEmpty, let name, name.site == origin.site, ContinuousClock.now - name.time < Self.patience { user = name.user }
        sent = Sent(origin: origin, user: user, password: fields.password)
        lookedAt = place(of: tab)
        look?.cancel()
        look = nil
    }

    /// The tab's page changed in some way. Looks at each new place once it has settled, as `PasskeyOffer` does.
    func pageChanged() {
        if let listed, tab?.isClosed != false || tab?.committedNavigationCount != listed.document { closeList(tellingPage: false) }
        guard sent != nil, let tab else { return }
        guard !tab.isClosed else { return end() }
        let place = place(of: tab)
        guard tab.page.current == nil, place != lookedAt, prompt == nil else { return }
        lookedAt = place
        look?.cancel()
        look = Task { [weak self] in
            guard (try? await Task.sleep(for: PasskeyOffer.settle)) != nil else { return }
            await self?.lookAtPage()
            if !Task.isCancelled { self?.look = nil }
        }
    }

    /// The tab closed: nothing is left to ask.
    func end() {
        closeList(tellingPage: false)
        sent = nil
        name = nil
        look?.cancel()
        look = nil
        if let prompt { tab?.answer(prompt, with: .dismissed) }
    }

    /// Asks once the tab shows a page of the same site that no longer asks for a password or code, as `PasskeyOffer`
    /// tells a finished sign-in.
    private func lookAtPage() async {
        guard let tab, let sent else { return }
        guard ContinuousClock.now - sent.time < Self.patience, !tab.isClosed, let store = tab.context.passwords else {
            return forget()
        }
        guard let url = tab.committedURL, PasswordOrigin(SiteOrigin(url: url))?.site == sent.origin.site, !PasskeyOffer.isSignInStep(url),
              await PasskeyOffer.showsNoSecretField(tab), !Task.isCancelled, self.sent?.time == sent.time else { return }
        if store.needsKey { await store.readKey() }
        guard !Task.isCancelled, self.sent?.time == sent.time else { return }
        let contents: PasswordStore.Contents
        do {
            contents = try store.contents()
            Self.toldUnreadable.remove(store.profile)
        } catch {
            // Said once in a run for each profile: Settings > Passwords keeps saying it, with Try Again.
            if Self.toldUnreadable.insert(store.profile).inserted { tab.context.report(error) }
            return forget()
        }
        let onOrigin = contents.logins.filter { $0.origin == sent.origin.text }
        // A password sent with no name, as a remembered account's step or a change of password sends it, belongs to
        // the origin's one login, or to none in particular when it has several; one already saved is not asked about.
        let same = sent.user.isEmpty ? (onOrigin.count == 1 ? onOrigin.first : nil) : onOrigin.first { $0.user == sent.user }
        guard !contents.never.contains(sent.origin.site), same?.password != sent.password,
              !sent.user.isEmpty || !onOrigin.contains(where: { $0.password == sent.password }) else { return forget() }
        ask(sent, updating: same, in: tab)
    }

    private func forget() {
        sent = nil
        tab?.passkeyOffer.lookAgain()
    }

    /// Asks to save `sent`, or to put its password in place of `updating`'s. The prompt names the origin the password is
    /// saved for, which may be another origin of the site than the page now shown.
    private func ask(_ sent: Sent, updating: SavedPassword?, in tab: BrowserTab) {
        let shown = ContinuousClock.now
        let account = PasskeyStore.shownName(updating?.user ?? sent.user)
        let origin = SiteOrigin(scheme: sent.origin.scheme, host: sent.origin.host, port: sent.origin.port)
        let prompt = PagePrompt(kind: .passwordSave(account: account, update: updating != nil),
                                origin: origin, embeddingOrigin: nil, message: "") { [weak self, weak tab] response in
            guard let self, let tab else { return }
            self.prompt = nil
            // An answer nobody had time to see, as the page went on by itself, leaves the question for the next page.
            if response == .dismissed, ContinuousClock.now - shown < PasskeyOffer.seen { return }
            self.sent = nil
            do {
                switch response {
                case .allow:
                    if var login = updating {
                        login.password = sent.password
                        try tab.context.passwords?.update(login)
                    } else {
                        try tab.context.passwords?.save(user: sent.user, password: sent.password, for: sent.origin)
                    }
                case .never: try tab.context.passwords?.setNever(sent.origin.site)
                default: break
                }
            } catch {
                tab.context.report(error)
            }
            tab.passkeyOffer.lookAgain()
        }
        self.prompt = prompt
        tab.enqueue(prompt)
    }
}

/// How WebKit pages' fields reach `PagePasswords`. (A Chromium document's come through its helper.)
@MainActor
enum PageWebKitPasswords {
    static let world = WKContentWorld.world(name: "LoonPasswords")
    static let message = "loonPasswords"
    /// Where the script keeps its fill function, in Loon's world, which the page cannot see.
    static let fillName = "loon-\(UUID().uuidString)"

    static let script = WKUserScript(source: """
        (function () {
          var post = window.webkit.messageHandlers.\(message);
          window['\(fillName)'] = (\(LCPasswordPageScript))(function (kind, json) { post.postMessage([kind, json]); });
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)

    final class Messages: NSObject, WKScriptMessageHandler {
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                guard let body = message.body as? [Any], body.count == 2, let kind = body[0] as? String, let json = body[1] as? String,
                      let webView = message.webView as? PageWebView, let tab = webView.navigationDelegate as? BrowserTab,
                      tab.webView === webView else { return }
                let info = message.frameInfo
                let origin = PasswordRule.frameOrigin(reported: SiteOrigin(info.securityOrigin), address: info.request.url)
                let frame = PagePasswords.Frame(origin: origin, isMain: info.isMainFrame) { [weak webView] json in
                    webView?.callAsyncJavaScript("window[name](json)", arguments: ["name": fillName, "json": json], in: info,
                                                 in: world, completionHandler: nil)
                }
                tab.passwords.heard(kind, json, from: frame)
            }
        }
    }
}
