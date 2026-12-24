// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import WebKit

/// Waits for WebKit to read the saved rules of a loaded extension that may block requests.
///
/// WebKit queues those reads when the extension loads and does not say when they end. Unloading the extension
/// before a queued read starts makes WebKit follow a null pointer on the main thread, which ends the app
/// (https://bugs.webkit.org/show_bug.cgi?id=305585, still in macOS 26.6.2). An extension page's own calls for
/// its session and dynamic rules go through the same two serial queues, in the order WebKit reads them at load,
/// so once both have answered, the reads queued before them have ended.
@MainActor
final class SavedRuleReads: NSObject, WKNavigationDelegate {
    /// Bounds the wait for an extension whose pages no longer answer: it must still turn off, and a read
    /// queued at load has long started by then.
    private static let limit: Duration = .seconds(5)

    private let page: WKWebView
    private var ended: CheckedContinuation<Void, Never>?

    private init(page: WKWebView) {
        self.page = page
        super.init()
        page.navigationDelegate = self
    }

    static func finish(in context: WKWebExtensionContext) async {
        guard let configuration = context.webViewConfiguration else { return }
        let reads = SavedRuleReads(page: WKWebView(frame: .zero, configuration: configuration))
        // Its hold on `reads` also keeps the page alive for the whole wait.
        let timer = Task {
            try? await Task.sleep(for: limit)
            reads.end()
        }
        await withCheckedContinuation { continuation in
            reads.ended = continuation
            // Blank, so it needs none of the package's files, which may be gone already.
            reads.page.loadHTMLString("", baseURL: context.baseURL)
        }
        timer.cancel()
    }

    private func end() {
        ended?.resume()
        ended = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let readBoth = "await browser.declarativeNetRequest.getSessionRules(); await browser.declarativeNetRequest.getDynamicRules()"
        webView.callAsyncJavaScript(readBoth, in: nil, in: .page) { _ in self.end() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { end() }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { end() }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { end() }
}
