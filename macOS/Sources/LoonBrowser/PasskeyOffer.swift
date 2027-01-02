// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LocalAuthentication

/// Offers Touch ID after a tab signed in to a site another way: once for each site and profile, and only where the
/// site has an address for making a passkey. Only the site can ask for one, so Set Up opens that page in a new tab.
///
/// The offer learns that a password field was typed in, never what; saving the password is `PagePasswords`'s. Whether
/// the sign-in then finished is a guess from the page's address and fields (`isSignInStep`, `asksForSecret`).
@MainActor
final class PasskeyOffer {
    /// Test seams: the site's published file, whether this Mac can check a finger now, and the waits.
    static var fetch: @Sendable (URL) async -> Data? = { await SiteIconFetcher.shared.fetch($0, limit: 16_384) }
    static var hasTouchID: @MainActor () -> Bool = {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }
    /// A page must stay put this long before it is looked at: scripts draw a code step, or go on elsewhere, after the
    /// load ends.
    static var settle: Duration = .seconds(1.5)
    /// An offer the page's next step takes away sooner than this was not seen, so the next page may show it.
    static var seen: Duration = .seconds(3)
    /// A sign-in left unfinished this long is forgotten.
    private static let patience: Duration = .seconds(15 * 60)

    /// A document and its place in it, to tell that the page moved on.
    private struct Place: Equatable {
        let commit: Int
        let url: URL?
    }

    /// A sign-in under way: the host that took the password, or that asked for a passkey Loon does not have.
    private struct SignIn {
        let host: String
        let time = ContinuousClock.now
    }

    /// Weak: a look waits on the page and the network, and the tab may go meanwhile.
    private weak var tab: BrowserTab?
    private var signIn: SignIn?
    private var lookedAt: Place?
    private(set) var look: Task<Void, Never>?
    private var prompt: PagePrompt?
    /// A look stopped because the password question came first; only then does `lookAgain` look once more.
    private var heldBack = false

    init(_ tab: BrowserTab) { self.tab = tab }

    private func place(of tab: BrowserTab) -> Place { Place(commit: tab.committedNavigationCount, url: tab.committedURL) }

    /// The person typed in a password field of `host`, or was told that Loon has no passkey for it.
    func signInStarted(on host: String?) {
        guard let host, let tab, tab.context.promptPolicy == .ask, !tab.context.profile.isPrivate else { return }
        let place = place(of: tab)
        signIn = SignIn(host: host)
        lookedAt = place
        heldBack = false
        stopLooking()
    }

    /// The site asked to make a passkey itself, or the tab closed: nothing is left to offer.
    func end() {
        signIn = nil
        stopLooking()
        if let prompt { tab?.answer(prompt, with: .dismissed) }
    }

    private func stopLooking() {
        look?.cancel()
        look = nil
    }

    /// The password prompt that held the offer back was answered, or not needed: the page is looked at again.
    func lookAgain() {
        guard heldBack else { return }
        heldBack = false
        lookedAt = nil
        pageChanged()
    }

    /// The tab's page changed in some way. Looks at each new place once it has settled.
    func pageChanged() {
        guard signIn != nil, let tab else { return }
        guard !tab.isClosed else { return end() }
        let place = place(of: tab)
        guard tab.page.current == nil, place != lookedAt, prompt == nil else { return }
        lookedAt = place
        look?.cancel()
        look = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.settle)) != nil else { return }
            await self?.lookAtPage()
            if !Task.isCancelled { self?.look = nil }
        }
    }

    private func lookAtPage() async {
        guard let tab, let signIn else { return }
        // One prompt for each sign-in: the offer waits until Loon has asked about saving the password, checked before
        // the site is asked for its passkey page and again after, as the question may come meanwhile.
        guard !tab.passwords.holdsOffer else { heldBack = true; return }
        guard let page = signedInPage(for: signIn, in: tab), await Self.showsNoSecretField(tab), !Task.isCancelled,
              let address = await PasskeySetupPage.address(for: page, signInHost: signIn.host, fetch: Self.fetch),
              // The page, the switch and the passkeys may have changed meanwhile.
              !Task.isCancelled, signedInPage(for: signIn, in: tab) == page else { return }
        guard !tab.passwords.holdsOffer else { heldBack = true; return }
        show(address, for: page, in: tab)
    }

    /// The page the tab shows, when Touch ID may be offered on it.
    private func signedInPage(for signIn: SignIn, in tab: BrowserTab) -> PasskeyPage? {
        guard ContinuousClock.now - signIn.time < Self.patience, !tab.isClosed, tab.isInView,
              tab.context.offersTouchID(), PasskeyKey.isAvailable, Self.hasTouchID(), let url = tab.committedURL,
              let page = PasskeyPage(origin: SiteOrigin(url: url), committed: url), page.site == RegistrableDomain.of(signIn.host),
              !Self.isSignInStep(url), let store = try? tab.context.passkeyStore.contents(),
              !store.offered.contains(page.site),
              !store.passkeys.contains(where: { RegistrableDomain.of($0.site) == page.site }) else { return nil }
        return page
    }

    private func show(_ address: URL, for page: PasskeyPage, in tab: BrowserTab) {
        let shown = ContinuousClock.now
        let prompt = PagePrompt(kind: .passkeyOffer, origin: tab.topOrigin, embeddingOrigin: nil, message: "") { [weak self, weak tab] response in
            guard let self, let tab else { return }
            self.prompt = nil
            if response == .dismissed, ContinuousClock.now - shown < Self.seen { return }
            signIn = nil
            // Unsaved, the site is only offered once more.
            try? tab.context.passkeyStore.rememberOffer(page.site)
            if response == .allow { tab.host?.tab(tab, openInNewTab: address, activate: true) }
        }
        self.prompt = prompt
        tab.enqueue(prompt)
    }

    // MARK: Whether the sign-in finished

    /// Whether an address reads as a step of signing in, out or back in: some, such as a prompt on a phone, show no
    /// field to tell them by.
    static func isSignInStep(_ url: URL) -> Bool {
        let host = url.host()?.lowercased() ?? "", path = url.path().lowercased()
        return host.wholeMatch(of: /(log-?in|sign-?in|sso|auth|idp)\..*/) != nil || path.contains(stepWords)
    }

    private nonisolated(unsafe) static let stepWords =
        /(^|[^a-z])(log[-_]?(in|out)|sign[-_]?(in|out|on)|sso|auth|authflow|sessions?|challenge|two[-_]?factor|2fa|mfa|otp|cvf|verify|verified|verification|checkpoint|forgot|reset|recover|recovery)([^a-z]|$)/

    /// Whether the tab's page shows no field for a password or a one-time code; false when it cannot tell.
    static func showsNoSecretField(_ tab: BrowserTab) async -> Bool {
        guard let view = tab.pageView else { return false }
        return (try? await view.runScript(Self.asksForSecret, arguments: [:])) as? Bool == false
    }

    /// Whether the page shows a field for a password or a one-time code, in its shadow trees and own frames too.
    private static let asksForSecret = """
        const code = /(^|[^a-z])(t?otp|otc|2fa|mfa)|passcode|one.?time|verification.?code/i;
        function isSecret(field) {
          return field.type === 'password' || /one-time-code/i.test(field.getAttribute('autocomplete') || '') ||
            (!/^(hidden|submit|button|checkbox|radio)$/.test(field.type) && (code.test(field.name) || code.test(field.id)));
        }
        function shows(root) {
          for (const element of root.querySelectorAll('*')) {
            if (element.localName === 'input' && isSecret(element) && element.getClientRects().length > 0 &&
                element.ownerDocument.defaultView.getComputedStyle(element).visibility !== 'hidden') return true;
            if (element.shadowRoot && shows(element.shadowRoot)) return true;
            if (element.localName === 'iframe' && element.contentDocument && shows(element.contentDocument)) return true;
          }
          return false;
        }
        return shows(document);
        """
}

/// Where a site's own page for making a passkey is.
enum PasskeySetupPage {
    /// Sites with a page for it that they do not publish, by registrable domain.
    static let known = [
        "google.com": "https://myaccount.google.com/signinoptions/passkeys",
        "github.com": "https://github.com/settings/security",
        "live.com": "https://account.live.com/proofs/manage",
    ]

    /// The file a site publishes, by W3C's "A well-known URL for relying party passkey endpoints".
    private struct Published: Decodable { let enroll: String? }

    /// Loon's own address for the page's site, else the one its sign-in host publishes, else its registrable domain's.
    static func address(for page: PasskeyPage, signInHost: String, fetch: @Sendable (URL) async -> Data?) async -> URL? {
        if let known = known[page.site] { return URL(string: known) }
        for host in signInHost == page.site ? [page.site] : [signInHost, page.site] {
            guard !Task.isCancelled, let file = URL(string: "https://\(host)/.well-known/passkey-endpoints"),
                  let data = await fetch(file), let published = try? JSONDecoder().decode(Published.self, from: data),
                  let enroll = published.enroll.flatMap(URL.init(string:)), mayOpen(enroll, from: page) else { continue }
            return enroll
        }
        return nil
    }

    /// Whether Loon may open an address a site published after signing in on `page`: https, and on the page's own
    /// registrable domain. Everything a site publishes passes here first.
    static func mayOpen(_ address: URL, from page: PasskeyPage) -> Bool {
        guard SiteIconFetcher.allows(address), let host = address.host()?.lowercased(), PasskeyPage.isSiteName(host) else { return false }
        return RegistrableDomain.of(host) == page.site
    }
}
