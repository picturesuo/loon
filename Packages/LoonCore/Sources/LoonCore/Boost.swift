// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

public struct Boost: Hashable, Sendable, Identifiable {
    public enum Source: String, Sendable { case local, preset, shared, arc }
    public struct Look: Codable, Hashable, Sendable {
        public var font: String?
        public var textSize: Double?
        public var letterCase: String?
        public var tint: String?

        public init(font: String? = nil, textSize: Double? = nil, letterCase: String? = nil, tint: String? = nil) {
            self.font = font
            self.textSize = textSize
            self.letterCase = letterCase
            self.tint = tint
        }
    }

    public let id: UUID
    public let site: String
    public var name: String
    public var enabled = true
    public var selectors: [String] = []
    public var look = Look()
    public var css = ""
    public var scriptText = ""
    public var source = Source.local
    public internal(set) var changed = Date.distantPast

    init(id: UUID, name: String, site: String) {
        self.id = id
        self.name = name
        self.site = site
    }

    public init?(id: UUID = UUID(), name: String, url: URL) {
        guard let site = Self.site(of: url) else { return nil }
        self.id = id
        self.name = name
        self.site = site
    }

    public static func site(of url: URL?) -> String? {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased()),
              let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
