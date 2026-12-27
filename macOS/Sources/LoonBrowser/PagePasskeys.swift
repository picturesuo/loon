// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonChromium
import WebKit

/// How a WebKit page's passkey requests reach Loon. (A Chromium page's come through its helper.)
///
/// `LCPasskeyPageScript` must run in the page's own world to answer `navigator.credentials`, but a message handler
/// there would show every page a `window.webkit` it never had. So it hands each request, in an event under a random
/// name, to a relay in a world of Loon's own, which adds whether the person had just clicked or pressed a key.
@MainActor
enum PagePasskeys {
    static let world = WKContentWorld.world(name: "LoonPasskeys")
    static let message = "loonPasskeys"

    /// The relay, then the page's script.
    static let scripts: [WKUserScript] = {
        let name = "loon-\(UUID().uuidString)"
        let page = """
            (function () {
              var name = '\(name)', page = document, Message = CustomEvent, apply = Reflect.apply;
              var dispatch = EventTarget.prototype.dispatchEvent;
              var receive = (\(LCPasskeyPageScript))(function (id, json) {
                // The relay cancels the event to say it heard it; a page that rewrote its document has no relay left.
                return !apply(dispatch, page, [new Message(name, { detail: id + ' ' + (json || ''), cancelable: true })]);
              }, false);
              if (receive) page.addEventListener(name + '-answer', function (event) {
                var text = event.detail, space = text.indexOf(' ');
                receive(+text.slice(0, space), text.slice(space + 1));
              });
            })();
            """
        let relay = """
            (function () {
              var take = (\(LCPasskeyGestureScript))();
              document.addEventListener('\(name)', function (event) {
                event.preventDefault();
                var text = event.detail, space = text.indexOf(' ');
                var id = +text.slice(0, space), json = text.slice(space + 1);
                window.webkit.messageHandlers.\(message).postMessage(json ? [id, json, take()] : [id]).then(function (answer) {
                  if (answer) document.dispatchEvent(new CustomEvent('\(name)-answer', { detail: id + ' ' + answer }));
                });
              });
            })();
            """
        return [WKUserScript(source: relay, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world),
                WKUserScript(source: page, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)]
    }()

    final class Messages: NSObject, WKScriptMessageHandlerWithReply {
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
            MainActor.assumeIsolated {
                guard let body = message.body as? [Any], let id = body.first as? Int, message.frameInfo.isMainFrame,
                      let tab = (message.webView as? PageWebView)?.navigationDelegate as? BrowserTab, tab.webView === message.webView
                else { return replyHandler(nil, nil) }
                guard body.count == 3, let json = body[1] as? String, let gesture = body[2] as? Bool else {
                    PasskeyCenter.shared.cancel(id, from: tab)
                    return replyHandler(nil, nil)
                }
                let origin = SiteOrigin(message.frameInfo.securityOrigin)
                Task {
                    let answer = await PasskeyCenter.shared.answer(id, json, gesture: gesture, origin: origin, tab: tab)
                    replyHandler(answer.json, nil)
                }
            }
        }
    }
}

extension BrowserTab {
    /// A Chromium page's passkey request, or with no `json` its cancelling. `origin` is the document's origin as its
    /// renderer has it, checked against the address the browser process committed (`PasskeyPage`).
    func chromiumPasskeyRequest(_ id: Int, json: String?, gesture: Bool, origin: String) {
        guard let json else { return PasskeyCenter.shared.cancel(id, from: self) }
        let document = committedNavigationCount
        Task {
            let answer = await PasskeyCenter.shared.answer(id, json, gesture: gesture, origin: SiteOrigin(url: URL(string: origin)), tab: self)
            guard !isClosed, committedNavigationCount == document else { return }
            chromiumView?.browser?.answerPasskeyRequest(Int32(id), json: answer.json)
        }
    }
}
