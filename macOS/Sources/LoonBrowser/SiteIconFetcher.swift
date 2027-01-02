// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore
import Network
import Synchronization

/// Fetches an icon a page names on another HTTPS host. A page's own fetch cannot read it (the icon
/// host rarely allows cross-origin reads), so the shell makes one request of its own. The launch pass
/// uses it too, for an unopened row's home page and icons, and `PasskeyOffer` for the one small file a site publishes
/// about passkeys. It shares nothing with any profile: no cookies sent or kept, no stored credentials, no cache, no referrer, and no
/// redirect away from HTTPS.
final class SiteIconFetcher: Sendable {
    static let shared = SiteIconFetcher()

    private let session: URLSession

    /// `anchors` add trusted roots for local test hosts; empty means the system's trust alone. `proxy`
    /// hands requests to a background check's proxy, without a direct fallback; macOS still sends
    /// loopback destinations around it. `idleTimeout` is how long a request may wait for its next bytes.
    /// `connectionsPerHost` counts a host name on every port, so local test sites on one name need more.
    init(anchors: [SecCertificate] = [], proxy: ProxyConfiguration? = nil, idleTimeout: TimeInterval = 2.5,
         connectionsPerHost: Int = 2) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = idleTimeout
        configuration.timeoutIntervalForResource = max(5, idleTimeout * 2)
        configuration.httpMaximumConnectionsPerHost = connectionsPerHost
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        if let proxy { configuration.proxyConfigurations = [proxy] }
        let delegate = Delegate(anchors: anchors)
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    // The session retains its delegate until it is invalidated.
    deinit { session.invalidateAndCancel() }

    /// Where an icon request, or any redirect it follows, may go: HTTPS with a host and no
    /// `name:password@`, on a port web pages may use.
    static func allows(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host() != nil && !url.hasUserInfo && AddressInput.blockedPortMessage(for: url) == nil
    }

    /// The body of one GET, or nil when `allows` refuses the address, the answer is not a 200 from an
    /// HTTPS address, or the body is over `limit` bytes. `mayRequest` is asked before the GET and again
    /// before each redirect, so a read its caller stops allowing makes no further request. A caller that
    /// stops allowing it between an ask and the request's hand-off cancels the calling task, and a cancelled
    /// task sends nothing more.
    func fetch(_ url: URL, limit: Int, mayRequest: @escaping @Sendable @MainActor () -> Bool = { true }) async -> Data? {
        await get(url, limit: limit, keepingPrefix: false, mayRequest: mayRequest)?.data
    }

    /// The first `limit` bytes of a page, and the HTTPS address it ended at after redirects, for reading the
    /// icons its head declares. As `fetch`, except a longer body is cut at `limit` rather than refused.
    func fetchPrefix(_ url: URL, limit: Int, mayRequest: @escaping @Sendable @MainActor () -> Bool = { true }) async -> (data: Data, url: URL)? {
        await get(url, limit: limit, keepingPrefix: true, mayRequest: mayRequest)
    }

    private func get(_ url: URL, limit: Int, keepingPrefix: Bool,
                     mayRequest: @escaping @Sendable @MainActor () -> Bool) async -> (data: Data, url: URL)? {
        guard Self.allows(url), await mayRequest(), !Task.isCancelled else { return nil }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("image/png,image/x-icon,image/webp,image/jpeg,image/gif;q=0.9,*/*;q=0.1", forHTTPHeaderField: "Accept")
        let redirects = Redirects(mayRequest: mayRequest)
        defer { redirects.finish() }
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: redirects)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, let final = http.url,
                  final.scheme?.lowercased() == "https", keepingPrefix || http.expectedContentLength <= Int64(limit) else {
                bytes.task.cancel()
                return nil
            }
            var data = Data()
            for try await byte in bytes {
                if data.count == limit {
                    bytes.task.cancel()
                    return keepingPrefix ? (data, final) : nil
                }
                data.append(byte)
            }
            return (data, final)
        } catch {
            return nil
        }
    }

    /// One read's redirects; the session's delegate answers its trust challenges. URLSession can keep a
    /// task's delegate after the task ends, and the caller's question may hold its page and so the page's
    /// website data store, so `finish` lets go of it once the read is over.
    private final class Redirects: NSObject, URLSessionTaskDelegate, Sendable {
        private let mayRequest: Mutex<(@Sendable @MainActor () -> Bool)?>
        init(mayRequest: @escaping @Sendable @MainActor () -> Bool) { self.mayRequest = Mutex(mayRequest) }

        func finish() { mayRequest.withLock { $0 = nil } }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            // Declining hands back the 3xx itself, which `fetch` refuses.
            guard let url = request.url, SiteIconFetcher.allows(url), let ask = mayRequest.withLock({ $0 }), await ask() else { return nil }
            var next = request
            next.httpShouldHandleCookies = false
            next.setValue(nil, forHTTPHeaderField: "Referer")
            return next
        }
    }

    private final class Delegate: NSObject, URLSessionTaskDelegate, Sendable {
        let anchors: [SecCertificate]
        init(anchors: [SecCertificate]) { self.anchors = anchors }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge)
            async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            // Server trust only: a host asking for a password or a client certificate gets neither.
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust else { return (.cancelAuthenticationChallenge, nil) }
            guard !anchors.isEmpty else { return (.performDefaultHandling, nil) }
            SecTrustSetAnchorCertificates(trust, anchors as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, false)
            return SecTrustEvaluateWithError(trust, nil) ? (.useCredential, URLCredential(trust: trust)) : (.cancelAuthenticationChallenge, nil)
        }
    }
}
