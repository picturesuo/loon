// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore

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
    public var downloadsDirectory: URL
    /// Arc's own folder, read only when the person brings Arc over (File > Import from Arc). Nil when the library
    /// is not the person's own (`--data-dir`, a background check) unless `--arc-dir` names one, so a test or
    /// check never reaches the person's Arc data.
    public var arcDirectory: URL?
    public var startURLs: [URL] = []
    public var searchTemplate: String = AddressInput.defaultSearchTemplate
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

    public struct UsageError: Error, CustomStringConvertible, Equatable {
        public var description: String
    }

    public static let usage = """
        usage: Loon [--data-dir DIR] [--arc-dir DIR] [--downloads-dir DIR] [--search-template URL_WITH_%s] [URL ...]
               Loon --background-check RECEIPT.json --data-dir DIR [--screenshot OUT.png] [--library-screenshot OUT.png]
                   [--discard-profile] [--hold] [--check-extension DIR_OR_ZIP] [--command-bar QUERY]
                   [--find QUERY] [--split] [--check-proxy PORT] [--downloads-dir DIR] [URL ...]
        """

    public static func defaults(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> LaunchOptions {
        LaunchOptions(dataDirectory: home.appending(path: StorageNames.libraryFolder, directoryHint: .isDirectory),
                      earlierLibraries: StorageNames.Legacy.libraries(home: home),
                      downloadsDirectory: home.appending(path: "Downloads", directoryHint: .isDirectory),
                      arcDirectory: home.appending(path: "Library/Application Support/Arc", directoryHint: .isDirectory))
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
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--data-dir":
                options.dataDirectory = path(try value(argument)); options.earlierLibraries = StorageNames.Legacy.libraries(home: nil)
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
            case "--check-proxy":
                guard let port = UInt16(try value(argument)), port > 0 else {
                    throw UsageError(description: "--check-proxy needs a port number")
                }
                options.checkProxyPort = port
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
                    || options.findQuery != nil || options.splitView || options.checkProxyPort != nil {
            throw UsageError(description: "--screenshot, --library-screenshot, --discard-profile, --hold, --check-extension, --command-bar, --find, --split and --check-proxy only apply to --background-check")
        }
        if options.splitView, options.startURLs.count < 2 {
            throw UsageError(description: "--split needs two URLs to show side by side")
        }
        return options
    }
}
