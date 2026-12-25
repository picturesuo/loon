// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore
import LoonRuntime

/// Command-line options for the Loon executable.
///
/// Normal launch takes none. `--background-check` runs a hidden, non-activating pass for
/// automation: no Dock icon, no visible window, no focus change, then exits.
public struct LaunchOptions: Equatable, Sendable {
    public var dataDirectory: URL
    /// Where the library was kept under Loon's earlier names, newest first. A library still
    /// there is moved to `dataDirectory` at launch: from the default folder's earlier names, or,
    /// when `--data-dir` names the folder, only from earlier file names inside it.
    public var earlierLibraries: [LibraryRename.Era]
    /// What the app's earlier bundle identifier names, moved at launch (`IdentifierMove`); nil when the running
    /// app has no earlier identifier, or runs the app's own identifier with a home other than the account's.
    var identifierMove: IdentifierMove?
    public var downloadsDirectory: URL
    /// Arc's own folder, read only when the person brings Arc over (File > Import from Arc). Nil when the library
    /// is not the person's own (`--data-dir`, a background check) unless `--arc-dir` names one, so a test or
    /// check never reaches the person's Arc data.
    public var arcDirectory: URL?
    public var startURLs: [URL] = []
    /// The search address `--search-template` gave, which every profile's searches go to instead of its engine.
    /// Nil without the flag.
    public var searchTemplate: String?
    /// When set, run hidden, write a JSON receipt here, and exit.
    public var backgroundCheckReceipt: URL?
    /// Optional PNG of the window chrome and page, rendered offscreen during a background check.
    public var screenshot: URL?
    /// Optional PNG of a browser window with the Library open on Archived tabs, rendered offscreen during a background check.
    public var libraryScreenshot: URL?
    /// Delete the profiles' WebKit storage when a background check finishes.
    public var discardProfileAfterCheck = false
    /// Keep running, hidden, after writing the receipt until the process is killed.
    public var holdAfterCheck = false
    /// A synthetic extension folder or ZIP to install, grant and enable for the check.
    public var checkExtension: URL?
    /// Open the command bar with this search typed in before the receipt and screenshot.
    public var commandBarQuery: String?
    /// Search the shown page for this text with the find bar before the receipt and screenshot.
    public var findQuery: String?
    /// Show the first two URLs side by side in a split view, the first one focused.
    public var splitView = false
    /// A proxy on this Mac's loopback port that the checked profile's pages and icon reads go through.
    public var checkProxyPort: UInt16?
    /// A background check's app icon choice, in place of the seasons. It never reads the stored one.
    public var appIconChoice: AppIcon.Choice?
    /// The day a background check resolves its app icon for (noon, in this Mac's time zone), in place of today.
    public var appIconDate: Date?
    /// The region a background check takes the hemisphere from, in place of the system's.
    public var appIconRegion: String?
    /// A CSS selector each shown page must match, with text, before the receipt is written (a benchmark's score).
    public var awaitElement: String?

    public struct UsageError: Error, CustomStringConvertible, Equatable {
        public var description: String
    }

    public static let usage = """
        usage: Loon [--data-dir DIR] [--arc-dir DIR] [--downloads-dir DIR] [--search-template URL_WITH_%s] [URL ...]
               Loon --background-check RECEIPT.json --data-dir DIR [--screenshot OUT.png] [--library-screenshot OUT.png]
                   [--discard-profile] [--hold] [--check-extension DIR_OR_ZIP] [--command-bar QUERY]
                   [--find QUERY] [--split] [--check-proxy PORT] [--await-element SELECTOR] [--app-icon CHOICE] [--app-icon-date YYYY-MM-DD]
                   [--app-icon-region CC] [--downloads-dir DIR] [URL ...]
        """

    public static func defaults(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> LaunchOptions {
        defaults(home: home, bundleIdentifier: Bundle.main.bundleIdentifier, accountHome: IdentifierMove.accountHome)
    }

    static func defaults(home: URL, bundleIdentifier: String?, accountHome: URL?) -> LaunchOptions {
        LaunchOptions(dataDirectory: home.appending(path: StorageNames.libraryFolder, directoryHint: .isDirectory),
                      earlierLibraries: StorageNames.Legacy.libraries(home: home),
                      identifierMove: IdentifierMove.forLaunch(bundleIdentifier: bundleIdentifier, home: home, accountHome: accountHome),
                      downloadsDirectory: home.appending(path: "Downloads", directoryHint: .isDirectory),
                      arcDirectory: home.appending(path: "Library/Application Support/Arc", directoryHint: .isDirectory))
    }

    private static func sameFolder(_ a: URL, _ b: URL) -> Bool {
        func resolved(_ url: URL) -> String {
            var path = url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            return path
        }
        return resolved(a) == resolved(b)
    }

    public static func parse(_ arguments: [String], defaults: LaunchOptions = .defaults()) throws -> LaunchOptions {
        var options = defaults
        var explicitDownloads = false
        var explicitDataDir = false
        var explicitArcDir = false
        var index = 0
        func value(_ flag: String) throws -> String {
            index += 1
            guard index < arguments.count, !arguments[index].hasPrefix("--") else {
                throw UsageError(description: "\(flag) needs a value")
            }
            return arguments[index]
        }
        func path(_ text: String) -> URL {
            URL(filePath: (text as NSString).expandingTildeInPath, directoryHint: .inferFromPath)
        }
        /// Noon of a real day written YYYY-MM-DD, in this Mac's time zone.
        func day(_ text: String) -> Date? {
            let parts = text.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.map(\.count) == [4, 2, 2], parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
            let numbers = parts.compactMap { Int($0) }
            let calendar = Calendar(identifier: .gregorian)
            // A day that does not exist, such as 30 February, would roll over into another one.
            guard let date = calendar.date(from: DateComponents(year: numbers[0], month: numbers[1], day: numbers[2], hour: 12))
            else { return nil }
            let found = calendar.dateComponents([.year, .month, .day], from: date)
            return [found.year, found.month, found.day] == numbers ? date : nil
        }
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--data-dir":
                options.dataDirectory = path(try value(argument))
                // The default folder named outright is still the default library, whose earlier folders move to it.
                options.earlierLibraries = Self.sameFolder(options.dataDirectory, defaults.dataDirectory)
                    ? defaults.earlierLibraries : StorageNames.Legacy.libraries(home: nil)
                explicitDataDir = true
            case "--arc-dir":
                options.arcDirectory = path(try value(argument)); explicitArcDir = true
            case "--downloads-dir":
                options.downloadsDirectory = path(try value(argument)); explicitDownloads = true
            case "--search-template":
                let template = try value(argument)
                guard template.contains("%s"), let url = URL(string: template.replacingOccurrences(of: "%s", with: "q")),
                      AddressInput.isWebAddress(url) else {
                    throw UsageError(description: "--search-template must be an http(s) URL containing %s")
                }
                options.searchTemplate = template
            case "--background-check":
                options.backgroundCheckReceipt = path(try value(argument))
            case "--screenshot":
                options.screenshot = path(try value(argument))
            case "--library-screenshot":
                options.libraryScreenshot = path(try value(argument))
            case "--discard-profile":
                options.discardProfileAfterCheck = true
            case "--hold":
                options.holdAfterCheck = true
            case "--check-extension":
                options.checkExtension = path(try value(argument))
            case "--command-bar":
                options.commandBarQuery = try value(argument)
            case "--find":
                options.findQuery = try value(argument)
            case "--split":
                options.splitView = true
            case "--await-element":
                options.awaitElement = try value(argument)
            case "--check-proxy":
                guard let port = UInt16(try value(argument)), port > 0 else {
                    throw UsageError(description: "--check-proxy needs a port number")
                }
                options.checkProxyPort = port
            case "--app-icon":
                let stored = try value(argument)
                let choice = AppIcon.Choice(stored: stored)
                guard choice.stored == stored else {
                    throw UsageError(description: "--app-icon must be seasonal or one of \(AppIcon.allCases.map(\.id).joined(separator: ", "))")
                }
                options.appIconChoice = choice
            case "--app-icon-date":
                guard let date = day(try value(argument)) else {
                    throw UsageError(description: "--app-icon-date must be a day written YYYY-MM-DD")
                }
                options.appIconDate = date
            case "--app-icon-region":
                let region = try value(argument).uppercased()
                guard region.count == 2, region.allSatisfy({ $0.isASCII && $0.isLetter }) else {
                    throw UsageError(description: "--app-icon-region must be a two-letter region code such as AU")
                }
                options.appIconRegion = region
            case "-NSDocumentRevisionsDebugMode", "-ApplePersistenceIgnoreState":
                // Injected by Xcode and debugging tools; carries one value.
                index += 1
            default:
                if argument.hasPrefix("-psn_") { break }
                if argument.hasPrefix("-") { throw UsageError(description: "unknown option \(argument)") }
                guard let url = URL(string: argument), AddressInput.isWebAddress(url) else {
                    throw UsageError(description: "only http and https URLs with a host can be opened: \(argument)")
                }
                options.startURLs.append(url)
            }
            index += 1
        }
        if (explicitDataDir || options.backgroundCheckReceipt != nil) && !explicitArcDir { options.arcDirectory = nil }
        if options.backgroundCheckReceipt != nil {
            // A background check must never touch the person's real profile or Downloads.
            guard explicitDataDir else {
                throw UsageError(description: "--background-check requires --data-dir")
            }
            if !explicitDownloads {
                options.downloadsDirectory = options.dataDirectory.appending(path: "Downloads", directoryHint: .isDirectory)
            }
        } else if options.screenshot != nil || options.libraryScreenshot != nil || options.discardProfileAfterCheck || options.holdAfterCheck
                    || options.checkExtension != nil || options.commandBarQuery != nil
                    || options.findQuery != nil || options.splitView || options.checkProxyPort != nil
                    || options.awaitElement != nil || options.appIconChoice != nil || options.appIconDate != nil || options.appIconRegion != nil {
            throw UsageError(description: "--screenshot, --library-screenshot, --discard-profile, --hold, --check-extension, --command-bar, --find, --split, --check-proxy, --await-element, --app-icon, --app-icon-date and --app-icon-region only apply to --background-check")
        }
        if options.splitView, options.startURLs.count < 2 {
            throw UsageError(description: "--split needs two URLs to show side by side")
        }
        return options
    }
}
