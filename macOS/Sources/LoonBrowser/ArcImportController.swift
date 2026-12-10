// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import UniformTypeIdentifiers

/// File > Import Arc Export File…: reads the file Arc saves from Settings > Advanced > Export Data, shows
/// what it holds and what Loon will add, and only after the person agrees adds it to the window's
/// profile in one change. It reads only the file the person picks, for a Mac without Arc's own folder
/// (File > Import from Arc reads that folder: `ArcFolderImport.swift`); nothing in it is opened or
/// loaded. See docs/import.md.
@MainActor
enum ArcImportController {
    /// What one import attempt came to, for tests and receipts.
    enum Outcome: Equatable {
        case imported(links: Int, folders: Int)
        case nothingToAdd
        case cancelled
        /// The file was refused or could not be read; the text says why. Nothing was written.
        case refused(String)
        /// The library could not save the import; nothing was written.
        case failed(String)
    }

    /// The question asked before anything is written.
    struct Preview: Equatable {
        var title: String
        var message: String
        var canImport: Bool
    }

    /// Test seam: returns the file to import instead of showing the open panel; nil cancels.
    static var chooseFileOverride: (() -> URL?)?
    /// Test seam: answers the preview (true imports) instead of a dialog. Hidden runs without it
    /// import nothing.
    static var previewHandler: ((Preview) -> Bool)?
    /// The last preview asked and the last outcome, for tests and receipts.
    private(set) static var lastPreview: Preview?
    private(set) static var lastOutcome: Outcome?

    static let panelMessage = "Choose the file Arc saved with Settings > Advanced > Export Data (usually “Arc Data Export.md”)."

    /// From this many new folders and tabs the preview says the import takes a few seconds: it is one change, written
    /// and shown before Loon responds again (about 2.5 s for 10,000 links on an M1 MacBook Air, 0.1 s for 1,000).
    static let slowImportItems = 5_000

    /// Asks for Arc's export, then imports it into the window's profile.
    static func begin(in window: BrowserWindowController) {
        if let chooseFileOverride {
            if let url = chooseFileOverride() { importFile(at: url, in: window) } else { lastOutcome = .cancelled }
            return
        }
        guard !window.application.isHidden, let nsWindow = window.window, nsWindow.isVisible else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.plainText] + [UTType(filenameExtension: "md")].compactMap { $0 }
        panel.title = "Import from Arc"
        panel.message = panelMessage
        panel.prompt = "Choose"
        panel.beginSheetModal(for: nsWindow) { [weak window] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url, let window else {
                    lastOutcome = .cancelled
                    return
                }
                importFile(at: url, in: window)
            }
        }
    }

    /// Reads, previews and, if the person agrees, imports one file. The file is only read.
    @discardableResult
    static func importFile(at url: URL, in window: BrowserWindowController) -> Outcome {
        let outcome = run(url, in: window)
        lastOutcome = outcome
        return outcome
    }

    private static func run(_ url: URL, in window: BrowserWindowController) -> Outcome {
        let name = url.lastPathComponent
        let refusal = "Loon can’t import “\(name)”"
        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            // One byte past the limit is enough to refuse a larger file without reading all of it.
            data = try handle.read(upToCount: ArcImport.maximumFileSize + 1) ?? Data()
        } catch {
            let reason = "It couldn’t be read (\(error.localizedDescription)). Nothing was imported."
            inform(refusal, reason, in: window)
            return .refused(reason)
        }
        let export: ArcImport.Export
        do {
            export = try ArcImport.parse(data)
        } catch {
            let reason = describe(error) + " Nothing was imported. " + panelMessage
            inform(refusal, reason, in: window)
            return .refused(reason)
        }
        let plan: ArcImport.Plan
        do {
            plan = try makePlan(export, in: window)
        } catch {
            let reason = BrowserApplication.describe(error)
            inform(refusal, reason, in: window)
            return .failed(reason)
        }
        let preview = preview(of: export, plan: plan, fileName: name, state: window.state)
        lastPreview = preview
        guard preview.canImport else {
            inform(preview.title, preview.message, in: window)
            return .nothingToAdd
        }
        guard ask(preview, in: window) else { return .cancelled }
        do {
            // Planned again against the library as it is now, in case anything changed meanwhile.
            let current = try makePlan(export, in: window)
            try window.application.tryPerform(current.commands)
            window.application.fetchIconsOfAddedRows(in: window.context)
            // A newer export can add only to folders the person moved to other spaces: show where most went.
            var shown = current.spaceID, most = 0
            for (space, count) in spaces(receiving: current) where count > most { (shown, most) = (space, count) }
            window.show(space: shown)
            window.sidebar.showNotice(result(of: current, export: export, state: window.state), style: .info)
            return .imported(links: current.linksToAdd, folders: current.foldersToAdd)
        } catch {
            window.application.report(error, in: window)
            return .failed(BrowserApplication.describe(error))
        }
    }

    /// A new import space gets the next accent, as File > New Space does, and an import symbol.
    private static func makePlan(_ export: ArcImport.Export, in window: BrowserWindowController) throws(CoreError) -> ArcImport.Plan {
        let count = window.state.spaces(in: window.profileID).count
        var settings = SpaceSettings()
        let accent = Theme.accentPresets[count % Theme.accentPresets.count]
        settings.accent = accent
        settings.tint = RGBAColor(red: accent.red, green: accent.green, blue: accent.blue, alpha: 0)
        return try ArcImport.plan(export, into: window.profileID, state: window.state,
                                  spaceIcon: "square.and.arrow.down", spaceSettings: settings)
    }

    // MARK: Text

    static func preview(of export: ArcImport.Export, plan: ArcImport.Plan, fileName: String, state: BrowserState) -> Preview {
        let added = phrase(plan.linksToAdd, "link", "links", plan.foldersToAdd, "folder", "folders")
        guard !plan.isEmpty else {
            var message: String
            if export.linkCount == 0 {
                message = "“\(fileName)” has no web links Loon can import."
            } else if plan.inAnotherProfile > 0 {
                message = "Everything in “\(fileName)” is already in Loon, or its folder is now in another profile."
            } else {
                message = "Everything in “\(fileName)” is already in Loon."
            }
            if let skipped = skippedText(export.skipped) { message += "\n\n" + skipped }
            return Preview(title: "Nothing to import", message: message, canImport: false)
        }

        var paragraphs: [String] = []
        let profile = state.profiles[plan.profileID]?.name ?? "this"
        if plan.createsSpace {
            paragraphs.append("Loon will add \(added) to a new space named “\(ArcImport.spaceName)” in the “\(profile)” profile.")
        } else {
            let space = state.spaces[plan.spaceID]?.name ?? ArcImport.spaceName
            paragraphs.append("Loon will add \(added) next to what an earlier import from Arc added, in “\(space)” or wherever you moved its folders.")
        }
        var notes: [String] = []
        if plan.alreadyImported > 0 {
            notes.append("\(phrase(plan.alreadyImported, "link or folder", "links and folders")) from this file \(plan.alreadyImported == 1 ? "is" : "are") already in Loon and won’t be added again.")
        }
        if plan.inAnotherProfile > 0 {
            notes.append("\(phrase(plan.inAnotherProfile, "item is", "items are")) left out because \(plan.inAnotherProfile == 1 ? "its" : "their") folder is now in another profile.")
        }
        if plan.removedUserInfo > 0 {
            notes.append("\(phrase(plan.removedUserInfo, "address includes", "addresses include")) a user name or password, which Loon leaves out.")
        }
        if export.untitledFolderCount > 0 {
            notes.append("\(phrase(export.untitledFolderCount, "heading has", "headings have")) no name and \(export.untitledFolderCount == 1 ? "becomes a folder" : "become folders") named “\(ArcImport.untitledFolderName)”.")
        }
        if !notes.isEmpty { paragraphs.append(notes.joined(separator: " ")) }
        if plan.linksToAdd + plan.foldersToAdd >= slowImportItems {
            paragraphs.append("Adding this many can take a few seconds, and Loon won’t respond until it’s done.")
        }
        paragraphs.append("Each heading becomes a folder and each link a kept tab, in the file’s order, so a Favorites section stays a folder rather than becoming Loon favorites. No page opens until you click it.")
        paragraphs.append("Arc’s export holds only links: passwords, history, cookies, sign-ins, Easels and Boosts aren’t in it. File > Import from Arc brings more over from Arc’s own folder on this Mac.")
        if let skipped = skippedText(export.skipped) { paragraphs.append(skipped) }
        paragraphs.append("Arc doesn’t publish this file’s exact layout, so Loon reads it as a Markdown list of links. Check the result.")
        // Deleting the Arc space is no undo: its folders may have moved elsewhere, and it may hold other items.
        paragraphs.append("There’s no automatic undo: to remove what Loon adds, delete the imported folders and tabs where they are. "
                          + "Deleting a space deletes everything in it.")
        let title = plan.createsSpace ? "Import \(added) from Arc?" : "Import \(added) more from Arc?"
        return Preview(title: title, message: paragraphs.joined(separator: "\n\n"), canImport: true)
    }

    /// The spaces a plan adds to, in the order of the file, with how many folders and tabs each receives.
    static func spaces(receiving plan: ArcImport.Plan) -> [(space: SpaceID, count: Int)] {
        var spaces: [(space: SpaceID, count: Int)] = []
        for case let .appendNodes(nodes) in plan.commands {
            for node in nodes {
                guard let space = node.location.container.spaceID else { continue }
                if let index = spaces.firstIndex(where: { $0.space == space }) { spaces[index].count += 1 } else { spaces.append((space, 1)) }
            }
        }
        return spaces
    }

    static func result(of plan: ArcImport.Plan, export: ArcImport.Export, state: BrowserState) -> String {
        let spaces = spaces(receiving: plan).map { "“\(state.spaces[$0.space]?.name ?? ArcImport.spaceName)”" }
        var text = "Imported \(phrase(plan.linksToAdd, "link", "links", plan.foldersToAdd, "folder", "folders")) from Arc into "
            + "\(ListFormatter.localizedString(byJoining: spaces))."
        if plan.alreadyImported > 0 {
            text += " \(phrase(plan.alreadyImported, "link or folder", "links and folders")) \(plan.alreadyImported == 1 ? "was" : "were") already in Loon."
        }
        if plan.inAnotherProfile > 0 {
            text += " \(phrase(plan.inAnotherProfile, "item was", "items were")) left out because \(plan.inAnotherProfile == 1 ? "its" : "their") folder is now in another profile."
        }
        if !export.skipped.isEmpty {
            text += " Skipped \(phrase(export.skipped.count, "line that isn’t a web link", "lines that aren’t web links"))."
        }
        return text
    }

    /// The skipped lines, the first five by number and reason.
    private static func skippedText(_ skipped: [ArcImport.SkippedLine]) -> String? {
        guard !skipped.isEmpty else { return nil }
        let listed = skipped.prefix(5).map { line -> String in
            let reason = switch line.reason {
            case .text: "text"
            case .notALink: "not a link"
            case .unsupportedScheme(let scheme): "\(scheme): link"
            case .invalidAddress: "incomplete address"
            }
            return "line \(line.line) (\(reason))"
        }
        var text = "Skipped \(phrase(skipped.count, "line that isn’t a web link", "lines that aren’t web links")): "
            + ListFormatter.localizedString(byJoining: listed)
        if skipped.count > 5 { text += ", and \(skipped.count - 5) more" }
        return text + "."
    }

    static func describe(_ rejection: ArcImport.Rejection) -> String {
        switch rejection {
        case .tooLarge: "It is larger than 4 MB, far larger than a list of links."
        case .notText: "It isn’t a text file."
        case .notUTF8: "It isn’t UTF-8 text."
        case .lineTooLong(let line): "Line \(line) is longer than 64 KB."
        case .tooManyLinks: "It has more than \(ArcImport.maximumLinks.formatted()) links."
        case .frontMatter: "It starts with a metadata block, which a list of links doesn’t have."
        case .codeBlock(let line): "Line \(line) starts a code block, which a list of links doesn’t have."
        case .table(let line): "Line \(line) is part of a table, which a list of links doesn’t have."
        case .html(let line): "Line \(line) is HTML, which a list of links doesn’t have."
        case .nestedTooDeeply(let line): "Line \(line) is nested more than eight levels deep."
        }
    }

    private static func phrase(_ count: Int, _ one: String, _ many: String) -> String {
        "\(count.formatted()) \(count == 1 ? one : many)"
    }

    /// "3 links and 2 folders", leaving out a count of zero unless both are zero.
    private static func phrase(_ first: Int, _ one: String, _ many: String, _ second: Int, _ otherOne: String, _ otherMany: String) -> String {
        switch (first, second) {
        case (_, 0): phrase(first, one, many)
        case (0, _): phrase(second, otherOne, otherMany)
        default: "\(phrase(first, one, many)) and \(phrase(second, otherOne, otherMany))"
        }
    }

    // MARK: Dialogs

    /// The dialog that asks a preview's question.
    static func alert(for preview: Preview) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = preview.title
        alert.informativeText = preview.message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Import")
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    private static func ask(_ preview: Preview, in window: BrowserWindowController) -> Bool {
        if let previewHandler { return previewHandler(preview) }
        guard !window.application.isHidden else { return false }
        return alert(for: preview).runModal() == .alertFirstButtonReturn
    }

    private static func inform(_ title: String, _ message: String, in window: BrowserWindowController) {
        guard !window.application.isHidden else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
