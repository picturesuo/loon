// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Stable identity of a profile. The shell also uses `rawValue` as the
/// identifier of the profile's persistent website data store, so a profile is
/// the only boundary for cookies, logins and site storage. LoonCore never sees
/// that data; it only records which profile a node belongs to.
public struct ProfileID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UUID
    public init(_ rawValue: UUID = UUID()) { self.rawValue = rawValue }
    public var description: String { rawValue.uuidString }
}

public struct SpaceID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UUID
    public init(_ rawValue: UUID = UUID()) { self.rawValue = rawValue }
    public var description: String { rawValue.uuidString }
}

/// Identity of a sidebar node (folder, tab, web app or easel). A tab keeps the same
/// id when it is kept, unkept, moved, archived and restored.
public struct NodeID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UUID
    public init(_ rawValue: UUID = UUID()) { self.rawValue = rawValue }
    public var description: String { rawValue.uuidString }
}

/// The browser engine a profile's pages run on. Chosen when the profile is made and never changed: its
/// sign-ins and site data live inside that engine's own storage.
public enum BrowserEngine: String, Hashable, Sendable, CaseIterable {
    case webkit
    case chromium
}

public struct Profile: Identifiable, Hashable, Sendable {
    public let id: ProfileID
    public var name: String
    /// Index among all profiles, dense from 0.
    public var position: Int
    /// The space shown when this profile is selected.
    public var lastSelectedSpaceID: SpaceID
    public let engine: BrowserEngine

    public init(id: ProfileID, name: String, position: Int, lastSelectedSpaceID: SpaceID, engine: BrowserEngine = .webkit) {
        self.id = id
        self.name = name
        self.position = position
        self.lastSelectedSpaceID = lastSelectedSpaceID
        self.engine = engine
    }
}

/// An sRGB color with components in 0...1.
public struct RGBAColor: Hashable, Sendable, Codable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    var isValid: Bool {
        [red, green, blue, alpha].allSatisfy { $0.isFinite && (0...1).contains($0) }
    }

    /// The saturation of the hues the sidebar look editor offers, close to the default accent's.
    public static let sidebarSaturation = 0.62

    /// The sidebar tint for a hue on the color wheel, in degrees, at strength `alpha`. Every hue shares one
    /// brightness and, unless a paler `saturation` is given, one saturation, so the hues differ only in hue.
    public init(sidebarHue degrees: Double, saturation: Double = RGBAColor.sidebarSaturation, alpha: Double = 1) {
        func rounded(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        let color = RGBAColor(hue: degrees, saturation: saturation)
        self.init(red: rounded(color.red), green: rounded(color.green), blue: rounded(color.blue), alpha: alpha)
    }

    /// The accent a space takes from one of the look editor's hues, in degrees. It washes the sidebar as that hue does
    /// and is deep enough to read at 3:1 against a white page, where the loading line and a split's focus ring draw it
    /// as it is.
    public init(accentHue degrees: Double) {
        self = RGBAColor(hue: degrees, saturation: 0.78).dimmed(toLuminance: 0.3)
    }

    /// A hue at the one brightness the sidebar's colors share, unrounded, so its hue reads back as `degrees`.
    private init(hue degrees: Double, saturation: Double) {
        let hue = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
        let brightness = 0.95, chroma = brightness * saturation
        let x = chroma * (1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1))
        let (r, g, b): (Double, Double, Double) = switch Int(hue) {
        case 0: (chroma, x, 0)
        case 1: (x, chroma, 0)
        case 2: (0, chroma, x)
        case 3: (0, x, chroma)
        case 4: (x, 0, chroma)
        default: (chroma, 0, x)
        }
        let m = brightness - chroma
        self.init(red: r + m, green: g + m, blue: b + m)
    }

    /// The sidebar tint a space with this accent draws at strength `alpha`: the accent's hue, never more saturated than
    /// the accent, so a gray accent, which has no hue, washes the sidebar gray rather than hue 0's red. The brightest
    /// colors, such as yellows, pale colors and the editor's own 175°, are dimmed to one luminance: in Dark a brighter
    /// wash leaves the selected row's title under 4.5:1 at 40 %, where the row has no plate left to thin.
    func sidebarWash(alpha: Double) -> RGBAColor {
        let high = max(red, green, blue), low = min(red, green, blue)
        let saturation = high > 0 ? (high - low) / high : 0
        return RGBAColor(sidebarHue: hueDegrees, saturation: min(saturation, Self.sidebarSaturation), alpha: alpha)
            .dimmed(toLuminance: 0.55)
    }

    /// The color as it is, or darkened to about `brightest`, WCAG 2's relative luminance (0 for black, 1 for white),
    /// with its hue and saturation kept.
    private func dimmed(toLuminance brightest: Double) -> RGBAColor {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        guard luminance > brightest else { return self }
        let scale = pow(brightest / luminance, 1 / 2.2)
        return RGBAColor(red: red * scale, green: green * scale, blue: blue * scale, alpha: alpha)
    }

    /// The color's hue on the color wheel in degrees, 0..<360; 0 for a gray.
    public var hueDegrees: Double {
        let high = max(red, green, blue), low = min(red, green, blue), range = high - low
        guard range > 0 else { return 0 }
        let sector: Double = switch high {
        case red: ((green - blue) / range).truncatingRemainder(dividingBy: 6)
        case green: (blue - red) / range + 2
        default: (red - green) / range + 4
        }
        return (sector * 60 + 360).truncatingRemainder(dividingBy: 360)
    }
}

/// How every space's sidebar is drawn: one setting for the whole library, kept by `LoonStore`.
public enum SidebarGlass: String, Hashable, Sendable, CaseIterable {
    /// The platform's sidebar material with no tint, in every space.
    case neutral
    /// Each space's own color over the material, at the library's one strength
    /// (`SpaceSettings.shownTint(under:strength:)`).
    case tinted
}

/// An on-or-off preference for the whole library, kept by `LoonStore`. One that was never set reads as its
/// `defaultValue`, so a library an earlier build saved behaves as the default says.
public enum PreferenceSwitch: String, Hashable, Sendable, CaseIterable {
    /// Loon > Links > Open Links from Other Apps in a Little Window.
    case linksFromOtherAppsInLittleWindow = "links_from_other_apps_in_little_window"
    /// Settings > Privacy > Search suggestions: the launcher asks the profile's search engine for searches to suggest
    /// while words are typed.
    case searchSuggestions = "search_suggestions"
    /// Settings > Privacy > Passkeys > Offer Touch ID after sign-in.
    case touchIDOffers = "touch_id_offers"
    /// Settings > General > Keep playing videos in view: a video playing with sound goes to the small video window as its
    /// page leaves view.
    case playingVideosStayInView = "playing_videos_stay_in_view"

    public var defaultValue: Bool {
        switch self {
        // On, as Arc opens another app's link in Little Arc.
        case .linksFromOtherAppsInLittleWindow: true
        // On, as Arc's bar lists its search engine's suggestions under what is typed.
        case .searchSuggestions: true
        case .touchIDOffers: true
        case .playingVideosStayInView: true
        }
    }
}

/// How the sidebar is laid out: one value for the whole library, so it is the same in every space.
public struct SidebarLayout: Hashable, Sendable {
    public static let widthRange: ClosedRange<Double> = 160...640

    public var width: Double
    /// Compact rows.
    public var isCompact: Bool
    /// Whether the kept items are hidden under the space's heading, as Arc's caret hides pinned tabs. Putting an item
    /// into them shows them again (`showKeptItemsThatGainedNodes`).
    public var hidesKeptItems: Bool

    public init(width: Double = 250, isCompact: Bool = false, hidesKeptItems: Bool = false) {
        self.width = width
        self.isCompact = isCompact
        self.hidesKeptItems = hidesKeptItems
    }
}

/// Saved appearance and behavior of one space.
public struct SpaceSettings: Hashable, Sendable, Codable {
    public static let defaultArchiveAfter: TimeInterval = 12 * 60 * 60
    /// The strength Tinted Glass gives a space whose tint has none of its own (alpha 0), the look chosen for
    /// the sidebar look editor.
    public static let defaultTintStrength = 0.18
    /// The hue, in degrees, of the tint saved with a new library, which builds from before each space had its own
    /// color draw.
    public static let defaultTintHue = 232.0
    /// The shared tint a new library starts with: hue 232 at 18 %. Only its strength is drawn.
    public static let defaultSidebarTint = RGBAColor(sidebarHue: defaultTintHue, alpha: defaultTintStrength)
    /// The strengths the sidebar look editor offers. Text stays readable over every one of them.
    public static let tintStrengthRange: ClosedRange<Double> = 0.05...0.40
    /// The tint strength builds before Neutral Glass gave every new and imported space. A library saved before
    /// `SidebarGlass` has it retired to 0, hue kept, the first time it opens (`Persistence.writeSidebarGlass`):
    /// nothing recorded whether it was chosen, so it is treated as the default it almost always was.
    static let oldDefaultTintStrength = 0.12

    /// The space's color: its button, keyboard rings and controls, and under Tinted Glass its sidebar's hue. Selected
    /// rows use a neutral plate.
    public var accent: RGBAColor
    /// The tint earlier builds washed over the window chrome. Only its alpha, the space's own strength (0 for none), is
    /// still drawn, and only while the library has no strength of its own (`shownTint(under:strength:)`).
    public var tint: RGBAColor
    /// Idle time after which temporary tabs are archived; nil disables it.
    public var archiveTemporaryTabsAfter: TimeInterval?

    public init(
        accent: RGBAColor = RGBAColor(red: 0.36, green: 0.42, blue: 0.95),
        tint: RGBAColor = RGBAColor(sidebarHue: SpaceSettings.defaultTintHue, alpha: 0),
        archiveTemporaryTabsAfter: TimeInterval? = SpaceSettings.defaultArchiveAfter
    ) {
        self.accent = accent
        self.tint = tint
        self.archiveTemporaryTabsAfter = archiveTemporaryTabsAfter
    }

    /// The tint the sidebar is drawn with under `glass`: none under Neutral Glass, the same for every space, so that a
    /// switch between two finds nothing to recolor; under Tinted Glass the accent's hue at the library's one `strength`
    /// (`LoonStore.sidebarStrength`), or, in a library with none saved, at this space's own or `defaultTintStrength`.
    public func shownTint(under glass: SidebarGlass, strength: Double?) -> RGBAColor {
        guard glass == .tinted else { return RGBAColor(red: 0, green: 0, blue: 0, alpha: 0) }
        let strength = strength ?? tint.alpha
        return accent.sidebarWash(alpha: strength == 0 ? Self.defaultTintStrength : strength)
    }
}

public struct Space: Identifiable, Hashable, Sendable {
    /// The name of a profile's first space.
    public static let homeName = "Home"
    /// The icon a new Home space starts with: the shell's own small loon. No emoji or system symbol has this name.
    public static let homeIcon = "loon"

    public let id: SpaceID
    public var profileID: ProfileID
    public var name: String
    /// An emoji, a symbol name or `homeIcon`, chosen by the user or given to a new Home space.
    public var icon: String?
    /// Index among the profile's spaces, dense from 0.
    public var position: Int
    public var settings: SpaceSettings
    /// The tab or web app last focused in this space.
    public var selectedNodeID: NodeID?

    public init(
        id: SpaceID, profileID: ProfileID, name: String, icon: String? = nil,
        position: Int, settings: SpaceSettings = SpaceSettings(), selectedNodeID: NodeID? = nil
    ) {
        self.id = id
        self.profileID = profileID
        self.name = name
        self.icon = icon
        self.position = position
        self.settings = settings
        self.selectedNodeID = selectedNodeID
    }
}

/// Where a node lives.
public enum Container: Hashable, Sendable {
    /// The profile's kept tree, shared by all of its spaces: folders, kept tabs, web apps and easels. Survives closing.
    case kept(ProfileID)
    /// The space's flat list of temporary tabs.
    case temporary(SpaceID)
    /// The profile's favorites, shared by all of its spaces. Flat; tabs and web apps.
    case favorites(ProfileID)

    public var isKept: Bool {
        if case .temporary = self { return false }
        return true
    }

    /// The one space that shows it; nil for kept items and favorites, which belong to the
    /// profile (`BrowserState.onlySpace(of:)` knows the folders kept to one space).
    public var spaceID: SpaceID? {
        if case .temporary(let id) = self { return id }
        return nil
    }
}

public enum NodeKind: String, Hashable, Sendable {
    case folder
    case tab
    case webApp
    /// A canvas of notes, pictures and tab snapshots (`EaselItem`). It lives only in a kept tree.
    case easel

    /// Tabs and web apps: the kinds that show a web page.
    public var isPage: Bool { self == .tab || self == .webApp }
}

/// How a web app opens.
public enum WebAppDisplayMode: String, Hashable, Sendable {
    /// In the browser window like a tab.
    case tab
    /// In its own window with minimal browser chrome.
    case window
}

public struct Node: Identifiable, Hashable, Sendable {
    public let id: NodeID
    public var kind: NodeKind
    public var container: Container
    /// Enclosing folder; nil at the container root.
    public var parentID: NodeID?
    /// Index among siblings (same container and parent), dense from 0.
    public var position: Int
    /// Page title for tabs and apps, name for folders and easels.
    public var title: String
    /// User-chosen title shown instead of `title`.
    public var customTitle: String?
    /// Current URL (tabs and apps).
    public var url: URL?
    /// URL a kept tab returns to, or a web app's start URL.
    public var homeURL: URL?
    /// Folder disclosure state in the sidebar.
    public var isExpanded: Bool
    /// Web app presentation; nil for other kinds.
    public var displayMode: WebAppDisplayMode?
    public var createdAt: Date
    public var lastActiveAt: Date

    public var displayTitle: String { customTitle ?? title }
    public var isKept: Bool { container.isKept }

    public init(
        id: NodeID, kind: NodeKind, container: Container, parentID: NodeID? = nil, position: Int,
        title: String, customTitle: String? = nil, url: URL? = nil, homeURL: URL? = nil,
        isExpanded: Bool = true, displayMode: WebAppDisplayMode? = nil, createdAt: Date, lastActiveAt: Date
    ) {
        self.id = id
        self.kind = kind
        self.container = container
        self.parentID = parentID
        self.position = position
        self.title = title
        self.customTitle = customTitle
        self.url = url
        self.homeURL = homeURL
        self.isExpanded = isExpanded
        self.displayMode = displayMode
        self.createdAt = createdAt
        self.lastActiveAt = lastActiveAt
    }
}

/// Two to four of a space's tabs or web apps shown together in one window, in reading order: two or three
/// side by side, left to right, or four in two rows of two (top left, top right, bottom left, bottom right).
/// Which one has the keyboard is the space's `selectedNodeID` when it is one of them; selecting another page
/// shows that page alone and keeps the split for when one of its pages is selected again.
public struct SplitView: Hashable, Sendable {
    /// The most pages a split shows.
    public static let maximumPages = 4
    /// The share of the page area the left page of a two-page split may take.
    public static let leadingFractionRange: ClosedRange<Double> = 0.2...0.8
    /// The range each page's share of its row's width must be in when a row holds three pages, and the top
    /// row's share of the height in a split of four.
    public static let shareRange: ClosedRange<Double> = 0.1...0.8

    /// The pages in reading order.
    public var members: [NodeID]
    /// Each page's share of its row's width, in reading order; each row's shares add up to 1.
    public var widths: [Double]
    /// The top row's share of the height when there are two rows (four pages); 0.5 otherwise.
    public var topShare: Double

    /// Two pages side by side, the left one taking `leadingFraction` of the width.
    public init(leading: NodeID, trailing: NodeID, leadingFraction: Double = 0.5) {
        self.init(members: [leading, trailing], widths: [leadingFraction, 1 - leadingFraction])
    }

    /// `members` in reading order, with equal shares unless `widths` says otherwise.
    public init(members: [NodeID], widths: [Double]? = nil, topShare: Double = 0.5) {
        self.members = members
        var widths = widths ?? Self.equalWidths(count: members.count)
        // Two pages store one share (the `v1` row), so the right page's is always exactly the rest.
        if members.count == 2, let first = widths.first { widths = [first, 1 - first] }
        self.widths = widths
        self.topShare = topShare
    }

    /// Equal shares within each row of a split of `count` pages.
    public static func equalWidths(count: Int) -> [Double] {
        rows(count: count).flatMap { row in Array(repeating: 1 / Double(row.count), count: row.count) }
    }

    /// The positions of each row: one row of two or three, or two rows of two.
    public static func rows(count: Int) -> [[Int]] {
        count == 4 ? [[0, 1], [2, 3]] : [Array(0..<max(count, 0))]
    }

    public var rows: [[Int]] { Self.rows(count: members.count) }

    /// The left page of a two-page split; the first page otherwise.
    public var leading: NodeID { members[0] }
    /// The right page of a two-page split; the last page otherwise.
    public var trailing: NodeID { members[members.count - 1] }

    /// The left page's share of a two-page split (the first page's share of its row otherwise). Setting it
    /// on a two-page split gives the right page the rest.
    public var leadingFraction: Double {
        get { widths.first ?? 0.5 }
        set {
            if members.count == 2 { widths = [newValue, 1 - newValue] } else if !widths.isEmpty { widths[0] = newValue }
        }
    }

    public func contains(_ id: NodeID) -> Bool { members.contains(id) }

    /// Where `id` is in reading order, or nil when it is not one of the pages.
    public func position(of id: NodeID) -> Int? { members.firstIndex(of: id) }

    /// The page that takes `id`'s place when it leaves: the next in reading order, else the previous one.
    public func successor(of id: NodeID) -> NodeID? {
        guard let index = position(of: id), members.count > 1 else { return nil }
        return index + 1 < members.count ? members[index + 1] : members[index - 1]
    }

    /// The same two pages on the other sides, each keeping its width; a split of more pages is unchanged.
    public var swapped: SplitView {
        guard members.count == 2 else { return self }
        return SplitView(leading: trailing, trailing: leading, leadingFraction: 1 - leadingFraction)
    }

    /// The split with `id` added after the last page: three side by side become four in two rows. Shares
    /// start equal. Nil when the split is full or already holds the page.
    public func adding(_ id: NodeID) -> SplitView? {
        guard members.count < Self.maximumPages, !contains(id) else { return nil }
        return SplitView(members: members + [id])
    }

    /// The split without `ids`, or nil when fewer than two pages would be left. Pages left in a row of the
    /// same shape keep their shares relative to each other; a split that changes shape starts equal.
    public func removing(_ ids: Set<NodeID>) -> SplitView? {
        let kept = members.indices.filter { !ids.contains(members[$0]) }
        guard kept.count < members.count else { return self }
        guard kept.count >= 2 else { return nil }
        let keptMembers = kept.map { members[$0] }
        guard rows.count == 1, kept.count <= 3 else { return SplitView(members: keptMembers) }
        let shares = kept.map { widths.indices.contains($0) ? widths[$0] : 0 }
        let total = shares.reduce(0, +)
        guard total > 0, total.isFinite else { return SplitView(members: keptMembers) }
        var result = SplitView(members: keptMembers, widths: shares.map { $0 / total })
        if !result.sharesAreValid { result.widths = Self.equalWidths(count: kept.count) }
        return result
    }

    /// The split with `new` in `old`'s place, at its size. Nil when `old` is not one of the pages or `new`
    /// already is (a page shows once); replacing a page with itself changes nothing.
    public func replacing(_ old: NodeID, with new: NodeID) -> SplitView? {
        guard let index = position(of: old) else { return nil }
        if old == new { return self }
        guard !contains(new) else { return nil }
        var result = self
        result.members[index] = new
        return result
    }

    /// The split with the page at `index` moved `offset` places in reading order, each position keeping its
    /// size (the pages trade places).
    public func moving(at index: Int, by offset: Int) -> SplitView? {
        let target = index + offset
        guard members.indices.contains(index), members.indices.contains(target), offset != 0 else { return nil }
        var result = self
        result.members.swapAt(index, target)
        return result
    }

    /// Whether every share is a finite number in its range and each row's shares add up to 1.
    public var sharesAreValid: Bool {
        guard widths.count == members.count, widths.allSatisfy(\.isFinite), topShare.isFinite else { return false }
        if members.count == 2 {
            return Self.leadingFractionRange.contains(widths[0]) && abs(widths[0] + widths[1] - 1) < 1e-9
        }
        for row in rows {
            let shares = row.map { widths[$0] }
            let range = row.count == 2 ? Self.leadingFractionRange : Self.shareRange
            guard shares.allSatisfy(range.contains), abs(shares.reduce(0, +) - 1) < 1e-9 else { return false }
        }
        return members.count < 4 || Self.leadingFractionRange.contains(topShare)
    }
}

public struct EaselItemID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UUID
    public init(_ rawValue: UUID = UUID()) { self.rawValue = rawValue }
    public var description: String { rawValue.uuidString }
}

public enum EaselItemKind: String, Hashable, Sendable {
    /// Text typed on the easel.
    case note
    /// A picture pasted or dropped on the easel.
    case picture
    /// A still picture of a tab's page, with the page's address and title.
    case snapshot

    /// Whether the item shows a picture file.
    public var hasFile: Bool { self != .note }
}

/// Where an item sits on its easel, in points from the canvas's top left.
public struct EaselFrame: Hashable, Sendable {
    /// The smallest width and height an item may have, so it can still be grabbed.
    public static let minimumSide: Double = 48
    /// The largest width and height an item may have.
    public static let maximumSide: Double = 8000
    /// The farthest an item's top left corner may be from the canvas's top left.
    public static let maximumOrigin: Double = 100_000

    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var isValid: Bool {
        let origin = 0...Self.maximumOrigin, side = Self.minimumSide...Self.maximumSide
        return [x, y, width, height].allSatisfy(\.isFinite) && origin.contains(x) && origin.contains(y)
            && side.contains(width) && side.contains(height)
    }

    /// The nearest valid frame: sides and origin clamped into range, non-finite values replaced.
    public var clamped: EaselFrame {
        func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
            value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : range.lowerBound
        }
        let origin = 0...Self.maximumOrigin, side = Self.minimumSide...Self.maximumSide
        return EaselFrame(x: clamp(x, origin), y: clamp(y, origin), width: clamp(width, side), height: clamp(height, side))
    }
}

/// One note, picture or snapshot on an easel.
public struct EaselItem: Identifiable, Hashable, Sendable {
    public let id: EaselItemID
    /// The easel node it is on.
    public var easelID: NodeID
    public var kind: EaselItemKind
    /// Stacking order among the easel's items, dense from 0 at the back.
    public var position: Int
    public var frame: EaselFrame
    /// A note's text, or the page title of a snapshot; empty for a picture.
    public var text: String
    /// The address of the page a snapshot shows; nil for notes and pictures. Never holds `user:password@`.
    public var sourceURL: URL?
    public var createdAt: Date

    /// The name of the item's picture file in its easel's folder, or nil for a note. Always derived from the
    /// id, so a library can never name a path outside that folder.
    public var fileName: String? { kind.hasFile ? Self.fileName(for: id) : nil }

    public static func fileName(for id: EaselItemID) -> String { "\(id.rawValue.uuidString).png" }

    public init(id: EaselItemID, easelID: NodeID, kind: EaselItemKind, position: Int, frame: EaselFrame,
                text: String = "", sourceURL: URL? = nil, createdAt: Date) {
        self.id = id
        self.easelID = easelID
        self.kind = kind
        self.position = position
        self.frame = frame
        self.text = text
        self.sourceURL = sourceURL
        self.createdAt = createdAt
    }
}

/// One open browser window as the shell recorded it (`LoonStore.openWindows`), so the next launch reopens it: the
/// space it showed, the tab, web app or easel it had selected there, and its frame.
public struct WindowPlacement: Hashable, Sendable {
    public var spaceID: SpaceID
    public var selectedNodeID: NodeID?
    /// In the shell's screen coordinates: on macOS, points from the bottom left of the screen with the menu bar.
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(spaceID: SpaceID, selectedNodeID: NodeID? = nil, x: Double, y: Double, width: Double, height: Double) {
        self.spaceID = spaceID
        self.selectedNodeID = selectedNodeID
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// A frame with finite coordinates and a width and height above zero. A screen left of or below the main one
    /// has negative coordinates, so the origin is not limited.
    public var isValid: Bool {
        [x, y, width, height].allSatisfy(\.isFinite) && width > 0 && height > 0
    }
}

public enum ArchiveReason: String, Hashable, Sendable {
    /// The user closed the temporary tab.
    case closed
    /// The tab was idle past its space's archive interval.
    case idle
    /// The tab's space was deleted.
    case spaceDeleted
}

/// A closed or expired temporary tab that can be restored with its identity.
public struct ArchiveEntry: Identifiable, Hashable, Sendable {
    /// The archived tab's node id; restoring recreates the tab with it.
    public let id: NodeID
    public var profileID: ProfileID
    /// The space it came from; nil once that space is deleted.
    public var spaceID: SpaceID?
    public var url: URL?
    public var title: String
    public var archivedAt: Date
    public var reason: ArchiveReason

    public init(
        id: NodeID, profileID: ProfileID, spaceID: SpaceID?, url: URL?, title: String,
        archivedAt: Date, reason: ArchiveReason
    ) {
        self.id = id
        self.profileID = profileID
        self.spaceID = spaceID
        self.url = url
        self.title = title
        self.archivedAt = archivedAt
        self.reason = reason
    }
}

extension URL {
    /// This URL without a `user:password@` prefix, which the library never records and the
    /// address field never shows ahead of the real host. Everything else (scheme, host, port,
    /// path, query, fragment) is kept byte for byte. A URL without userinfo is returned as is.
    public var removingUserInfo: URL {
        URL.userInfoRemoved(fromURLText: absoluteString).flatMap { URL(string: $0) } ?? self
    }

    /// Whether the URL carries a username or password.
    public var hasUserInfo: Bool { removingUserInfo != self }

    /// `text` with the `user:password@` part of its authority cut out and every other character
    /// kept as it is. Nil means there is nothing to cut, or what is left is not a URL.
    static func userInfoRemoved(fromURLText text: String) -> String? {
        guard let schemeEnd = text.range(of: "://") else { return nil }
        let authorityStart = schemeEnd.upperBound
        let authorityEnd = text[authorityStart...].firstIndex { "/?#".contains($0) } ?? text.endIndex
        guard let at = text[authorityStart..<authorityEnd].lastIndex(of: "@") else { return nil }
        let removed = String(text[..<authorityStart]) + String(text[text.index(after: at)...])
        return URL(string: removed) == nil ? nil : removed
    }
}
