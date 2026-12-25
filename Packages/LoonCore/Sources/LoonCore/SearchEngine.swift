// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Where a profile's typed searches go: one of the well-known engines Loon names, or a search address a person
/// gave. Each profile keeps its own (`LoonStore.searchEngine(for:)`). A custom engine exists only through
/// `custom(_:)`, so every engine's address is https with `%s` where the search words go.
public struct SearchEngine: Hashable, Sendable {
    /// The engine's key in the library, such as `duckduckgo`; nil for a custom address.
    public let id: String?
    /// What menus and the launcher call it: the engine's name, or for a custom address its site.
    public let name: String
    /// The search address, with `%s` where the percent-encoded search words go.
    public let template: String
    /// The https address the engine suggests searches from while words are typed, with `%s` where the
    /// percent-encoded words go. It answers in the OpenSearch suggestions format, `["words", ["suggestion", …]]`.
    /// Nil for an engine with no such address, and for a custom address, whose suggestions Loon cannot know.
    public let suggestionTemplate: String?

    private init(id: String?, name: String, template: String, suggestionTemplate: String? = nil) {
        self.id = id
        self.name = name
        self.template = template
        self.suggestionTemplate = suggestionTemplate
    }

    public static let google = SearchEngine(id: "google", name: "Google", template: "https://www.google.com/search?q=%s",
                                             suggestionTemplate: "https://www.google.com/complete/search?client=firefox&ie=utf-8&oe=utf-8&q=%s")
    public static let duckDuckGo = SearchEngine(id: "duckduckgo", name: "DuckDuckGo", template: "https://duckduckgo.com/?q=%s",
                                                 suggestionTemplate: "https://duckduckgo.com/ac/?q=%s&type=list")
    public static let bing = SearchEngine(id: "bing", name: "Bing", template: "https://www.bing.com/search?q=%s",
                                           suggestionTemplate: "https://api.bing.com/osjson.aspx?query=%s")
    public static let braveSearch = SearchEngine(id: "brave", name: "Brave Search",
                                                 template: "https://search.brave.com/search?q=%s",
                                                 suggestionTemplate: "https://search.brave.com/api/suggest?q=%s")
    public static let ecosia = SearchEngine(id: "ecosia", name: "Ecosia", template: "https://www.ecosia.org/search?q=%s",
                                             suggestionTemplate: "https://ac.ecosia.org/autocomplete?q=%s&type=list")
    public static let kagi = SearchEngine(id: "kagi", name: "Kagi", template: "https://kagi.com/search?q=%s",
                                         suggestionTemplate: "https://kagi.com/api/autosuggest?q=%s")
    public static let startpage = SearchEngine(id: "startpage", name: "Startpage",
                                               template: "https://www.startpage.com/do/dsearch?query=%s",
                                               suggestionTemplate: "https://www.startpage.com/osuggestions?q=%s")
    public static let perplexity = SearchEngine(id: "perplexity", name: "Perplexity",
                                                template: "https://www.perplexity.ai/search?q=%s")

    /// The engines Loon names, in the order its menu lists them.
    public static let builtIn: [SearchEngine] = [.google, .duckDuckGo, .bing, .braveSearch, .ecosia, .kagi, .startpage, .perplexity]

    /// What a profile that never chose an engine searches with: every library made before the choice existed, and
    /// every new profile.
    public static let `default` = SearchEngine.google

    public var isCustom: Bool { id == nil }

    /// Why a custom search address was refused, said the way the field asking for it shows it.
    public enum CustomAddressProblem: Error, Hashable, Sendable, CustomStringConvertible {
        case empty
        /// Not an address Loon can use: it has blanks, or no site.
        case notAnAddress
        /// Not https: the search words would cross the network readable by anyone on the way.
        case notHTTPS
        case noPlaceholder
        /// `%s` stands in the site's name, where search words cannot go.
        case placeholderInSite

        public var description: String {
            switch self {
            case .empty: "Type the address searches go to, with %s where the search words go."
            case .notAnAddress: "That isn’t a web address Loon can use. Check for spaces or a missing site name."
            case .notHTTPS: "The address must start with https://, so what you search for is encrypted on its way."
            case .noPlaceholder: "The address must contain %s, which Loon replaces with the words you search for."
            case .placeholderInSite: "%s must come after the site’s name, where the search words go."
            }
        }
    }

    /// The engine for a search address a person typed, with blanks around it removed. Only an https address with a
    /// site and `%s` after it is accepted. Its name is the address's site, without a leading `www.`.
    public static func custom(_ text: String) throws(CustomAddressProblem) -> SearchEngine {
        let template = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !template.isEmpty else { throw .empty }
        guard !template.contains(where: \.isWhitespace) else { throw .notAnAddress }
        guard let schemeEnd = template.range(of: "://") else { throw .notHTTPS }
        guard template[..<schemeEnd.lowerBound].lowercased() == "https" else { throw .notHTTPS }
        guard template.contains("%s") else { throw .noPlaceholder }
        // `%s` alone does not parse; this word in its place does, and shows in the host when `%s` was in the site.
        let marker = "loon-search-words"
        guard let components = URLComponents(string: template.replacingOccurrences(of: "%s", with: marker)),
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil
        else { throw .notAnAddress }
        guard !host.contains(marker) else { throw .placeholderInSite }
        let lowered = host.lowercased()
        let name = lowered.hasPrefix("www.") && lowered.dropFirst(4).contains(".") ? String(lowered.dropFirst(4)) : lowered
        return SearchEngine(id: nil, name: name, template: template)
    }

    /// How the library stores the engine: a named engine's id, or `custom:` and the address.
    var storedValue: String { id ?? Self.customPrefix + template }

    /// The engine `storedValue` names; nil for an id this build does not know, such as a later build's engine, or a
    /// custom address `custom(_:)` refuses.
    init?(storedValue: String) {
        if storedValue.hasPrefix(Self.customPrefix) {
            guard let engine = try? Self.custom(String(storedValue.dropFirst(Self.customPrefix.count))) else { return nil }
            self = engine
        } else if let engine = Self.builtIn.first(where: { $0.id == storedValue }) {
            self = engine
        } else {
            return nil
        }
    }

    private static let customPrefix = "custom:"
}
