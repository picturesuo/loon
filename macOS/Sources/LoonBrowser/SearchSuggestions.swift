// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore

/// Searches the profile's engine suggests for what is typed in the launcher, as Arc's bar lists them. One GET to the
/// engine's suggestion address (`AddressInput.suggestionURL(for:)`) per change of the typed words, sharing nothing with
/// any profile: no cookies sent or kept, no stored credentials, no cache, no redirect. A failed, slow, oversized or
/// unreadable answer suggests nothing, and the launcher goes on without suggestions.
final class SearchSuggestions: Sendable {
    static let shared = SearchSuggestions()

    /// The most suggestions kept from one answer; the launcher shows fewer.
    static let limit = 8
    /// The largest answer accepted; engines answer in well under 2 KB.
    static let byteLimit = 64 * 1024

    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Suggestions that come later than this would arrive after the person has typed on or chosen a row.
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 4
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    // The session retains its delegate until it is invalidated.
    deinit { session.invalidateAndCancel() }

    /// The engine's suggestions for `query`, or none when `input` has no suggestion address or the request fails.
    /// Cancelling the calling task cancels the request.
    func suggestions(for query: String, input: AddressInput) async -> [String] {
        guard let url = input.suggestionURL(for: query) else { return [] }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("application/json, application/x-suggestions+json;q=0.9, */*;q=0.1", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= Self.byteLimit else { return [] }
        return Self.parse(data)
    }

    /// The suggestions of an OpenSearch suggestions answer, `["typed words", ["suggestion", …], …]`: blanks trimmed,
    /// empty and repeated ones (ignoring case) left out, at most `limit`. Anything else reads as none.
    static func parse(_ data: Data) -> [String] {
        guard let answer = try? JSONSerialization.jsonObject(with: data) as? [Any], answer.count >= 2,
              answer[0] is String, let listed = answer[1] as? [Any] else { return [] }
        var seen: Set<String> = []
        var result: [String] = []
        for case let text as String in listed {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            result.append(trimmed)
            if result.count == limit { break }
        }
        return result
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        // Declining hands back the 3xx itself, which reads as no suggestions.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge)
            async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            // Server trust only: an engine asking for a password or a client certificate gets neither.
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
                return (.cancelAuthenticationChallenge, nil)
            }
            return (.performDefaultHandling, nil)
        }
    }
}
