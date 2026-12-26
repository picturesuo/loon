// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import UniformTypeIdentifiers

extension BrowserApplication {
    /// Opens the Boost links and `.loonboost` files among `urls`, each asking first in the window the person is
    /// using; returns the rest.
    func openSharedBoosts(_ urls: [URL]) -> [URL] {
        let (boosts, others) = (urls.filter(SharedBoost.isBoostAddress), urls.filter { !SharedBoost.isBoostAddress($0) })
        for url in boosts { askToAdd(from: url, in: nil) }
        return others
    }

    /// Reads the Boost `url` holds and asks, in a sheet on `window` (the key window when nil), whether to add it.
    /// Nothing is added without the Add click; a Boost Loon refuses gets a sheet saying why, with only OK.
    @discardableResult
    func askToAdd(from url: URL, in window: NSWindow?) -> BoostAddPrompt {
        let result: Result<SharedBoost, SharedBoost.Problem>
        if url.isFileURL {
            result = Result { () throws(SharedBoost.Problem) -> SharedBoost in try SharedBoost(data: Self.readBoostFile(url)) }
        } else {
            result = Result { () throws(SharedBoost.Problem) -> SharedBoost in try SharedBoost(link: url) }
        }
        let library = boostLibrary
        let shownOn = window ?? NSApp.keyWindow ?? library.frontWindow?.window
        // The library keeps the Boost, but the outcome shows where the question was asked: in a browser window's
        // sidebar, private ones included, or in a sheet on a little or web app window, which has no sidebar.
        let browserWindow = (windows + library.windows + library.privateBrowsers.flatMap(\.windows))
            .first { $0.window === shownOn }
        let prompt = BoostAddPrompt(result) { [weak library, weak browserWindow, weak shownOn] shared in
            guard let library else { return }
            let boost = shared.boost(source: .shared)
            @MainActor func tell(_ text: String, _ style: NoticeView.Style) {
                if let browserWindow {
                    browserWindow.sidebar.showNotice(text, style: style)
                } else if let shownOn {
                    let alert = NSAlert()
                    alert.alertStyle = style == .info ? .informational : .warning
                    alert.messageText = text
                    // Behind a sheet already on the window, the outcome waits its turn there.
                    alert.beginSheetModal(for: shownOn)
                } else {
                    library.frontWindow?.sidebar.showNotice(text, style: style)
                }
            }
            do {
                _ = try library.tryPerform([.addBoost(boost)], refresh: false)
                tell("Added “\(BoostAddPrompt.oneLine(boost.name))”. It changes \(boost.site) now.", .info)
            } catch {
                if let browserWindow { library.report(error, in: browserWindow) } else { tell(Self.describe(error), .error) }
            }
        }
        library.boostPrompts.append(prompt)
        prompt.ended = { [weak library, weak prompt] in library?.boostPrompts.removeAll { $0 === prompt } }
        if !library.isHidden { prompt.show(on: shownOn) }
        return prompt
    }

    /// A `.loonboost` file's bytes, read only up to one byte past the limit. Anything but a plain file, such as a
    /// pipe that never ends, is refused.
    static func readBoostFile(_ url: URL) throws(SharedBoost.Problem) -> Data {
        // Nonblocking, so opening a pipe with no writer returns at once; the type is read from the opened
        // descriptor, so a file swapped for a pipe after any earlier look is still refused.
        let descriptor = open(url.path(percentEncoded: false), O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw .notABoost }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw .notABoost }
        guard let data = try? handle.read(upToCount: SharedBoost.fileLimit + 1) else { throw .notABoost }
        guard data.count <= SharedBoost.fileLimit else { throw .tooLarge }
        return data
    }
}

/// The question a shared Boost asks before it joins the library: its name, site, who made it, what it hides, its
/// looks and its full CSS, with Add and Cancel. A Boost Loon refuses gets the reason and OK.
@MainActor
final class BoostAddPrompt {
    let alert = NSAlert()
    let shared: SharedBoost?
    private let add: (SharedBoost) -> Void
    var ended: (() -> Void)?
    private(set) var answered = false

    init(_ result: Result<SharedBoost, SharedBoost.Problem>, add: @escaping (SharedBoost) -> Void) {
        self.add = add
        switch result {
        case .success(let shared):
            self.shared = shared
            alert.messageText = "Add the Boost “\(Self.oneLine(shared.name))” for \(shared.site)?"
            alert.informativeText = "A Boost changes how a site looks. Shared Boosts can’t run code or load anything."
            alert.addButton(withTitle: "Add")
            alert.addButton(withTitle: "Cancel")
            alert.accessoryView = Self.details(of: shared)
        case .failure(let problem):
            shared = nil
            alert.alertStyle = .warning
            alert.messageText = "Loon can’t add this Boost"
            alert.informativeText = problem.message
            alert.addButton(withTitle: "OK")
        }
    }

    func show(on window: NSWindow?) {
        // A window with a sheet already on it queues this one after it, so each question shows where it was asked.
        guard let window else { return answer(alert.runModal()) }
        alert.beginSheetModal(for: window) { [weak self] response in self?.answer(response) }
    }

    /// A name on one line: it may hold line breaks, which would stack a heading past the screen.
    static func oneLine(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// What the Add or Cancel click does, from the sheet or a test.
    func answer(_ response: NSApplication.ModalResponse) {
        guard !answered else { return }
        answered = true
        if response == .alertFirstButtonReturn, let shared { add(shared) }
        ended?()
    }

    /// The rows under the question, in the order a person checks them, and the CSS in full.
    static func details(of shared: SharedBoost) -> NSView {
        var rows = [(String, String)]()
        if !shared.about.isEmpty { rows.append(("About", shared.about)) }
        if !shared.by.isEmpty { rows.append(("By", shared.by)) }
        let look = describe(shared.look)
        if !look.isEmpty { rows.append(("Looks", look)) }
        if !shared.hidden.isEmpty { rows.append(("Hides", shared.hidden.joined(separator: "\n"))) }
        let grid = NSGridView(views: rows.map { title, value in
            let name = NSTextField(labelWithString: title)
            name.font = .systemFont(ofSize: 11, weight: .semibold)
            name.textColor = .secondaryLabelColor
            let text = NSTextField(wrappingLabelWithString: value)
            text.font = title == "Hides" ? .monospacedSystemFont(ofSize: 11, weight: .regular) : .systemFont(ofSize: 12)
            text.isSelectable = true
            text.preferredMaxLayoutWidth = 270
            text.setAccessibilityLabel(title)
            return [name, text]
        })
        var parts = [NSView]()
        // A grid with no rows has no column to place: a Boost with only CSS shows the CSS alone.
        if !rows.isEmpty {
            grid.rowSpacing = 6
            grid.columnSpacing = 10
            grid.column(at: 0).xPlacement = .trailing
            grid.rowAlignment = .firstBaseline
            parts.append(grid)
        }
        if !shared.css.isEmpty {
            let title = NSTextField(labelWithString: "CSS")
            title.font = .systemFont(ofSize: 11, weight: .semibold)
            title.textColor = .secondaryLabelColor
            let scroll = NSTextView.scrollableTextView()
            scroll.borderType = .bezelBorder
            scroll.autohidesScrollers = true
            let text = scroll.documentView as! NSTextView
            text.string = shared.css
            text.isEditable = false
            text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            text.textContainerInset = NSSize(width: 4, height: 4)
            text.setAccessibilityLabel("Boost CSS")
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.heightAnchor.constraint(equalToConstant: min(140, max(54, CGFloat(shared.css.split(separator: "\n").count) * 15 + 14))).isActive = true
            parts += [title, scroll]
            scroll.widthAnchor.constraint(equalToConstant: 320).isActive = true
        }
        let stack = NSStackView(views: parts)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        if !rows.isEmpty { stack.setCustomSpacing(12, after: grid) }
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: 320).isActive = true
        stack.layoutSubtreeIfNeeded()
        let size = stack.fittingSize
        guard size.height > maximumDetailsHeight else {
            stack.frame.size = size
            return stack
        }
        // Up to 100 hidden parts and long notes would push Add and Cancel off the screen; past this height the
        // details scroll, all of them still there to read.
        stack.translatesAutoresizingMaskIntoConstraints = true
        stack.frame.size = size
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: size.width + 16, height: maximumDetailsHeight))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let flipped = FlippedView(frame: NSRect(origin: .zero, size: size))
        flipped.addSubview(stack)
        scroll.documentView = flipped
        scroll.setAccessibilityLabel("Boost details")
        return scroll
    }

    /// The tallest the details under the question grow before they scroll.
    static let maximumDetailsHeight: CGFloat = 360

    /// A generic family, the only kind of font a shared Boost carries, as a person reads it.
    static func fontName(_ font: String) -> String {
        switch font {
        case "serif": "Serif"
        case "sans-serif": "Sans serif"
        case "monospace": "Monospace"
        case "ui-serif": "System serif"
        case "ui-sans-serif": "System sans serif"
        case "ui-monospace": "System monospace"
        case "ui-rounded": "System rounded"
        case "system-ui": "System font"
        default: font
        }
    }

    /// The look settings in words, such as "Serif, 16 px, Amber tint".
    static func describe(_ look: Boost.Look) -> String {
        var words = [String]()
        if let font = look.font { words.append(fontName(font)) }
        if let size = look.textSize { words.append("\(Int(size)) px") }
        if let tint = look.tint {
            words.append((Boost.tints.first { $0.color == tint }?.name ?? tint) + " tint")
        }
        return words.joined(separator: ", ")
    }
}

// MARK: Sharing from the editor and Settings

extension Boost {
    /// The file name a shared copy is saved under.
    var shareFileName: String {
        let plain = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(plain).\(SharedBoost.fileExtension)"
    }
}

@MainActor
enum BoostShare {
    /// Copies the Boost's link; says why in a sheet when the Boost uses something only the person's own Boosts may.
    @discardableResult
    static func copyLink(_ boost: Boost, library: BrowserApplication, from window: NSWindow?) -> Bool {
        do {
            let link = try SharedBoost(boost).link()
            library.pasteboard.clearContents()
            library.pasteboard.setString(link.absoluteString, forType: .string)
            library.pasteboard.setString(link.absoluteString, forType: .URL)
            return true
        } catch {
            refuse(boost, error, library: library, on: window)
            return false
        }
    }

    /// Writes the Boost's file to `url`.
    @discardableResult
    static func save(_ boost: Boost, to url: URL, library: BrowserApplication, from window: NSWindow?) -> Bool {
        do {
            return write(try SharedBoost(boost).data(), to: url, library: library)
        } catch {
            refuse(boost, error, library: library, on: window)
            return false
        }
    }

    @discardableResult
    private static func write(_ data: Data, to url: URL, library: BrowserApplication) -> Bool {
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            library.report(error, in: library.frontWindow)
            return false
        }
    }

    /// Asks where to save the Boost's file, then saves it there.
    static func saveWithPanel(_ boost: Boost, library: BrowserApplication, from window: NSWindow?) {
        // The file is made first, so a Boost that cannot be shared says so before a save panel opens for nothing,
        // and the bytes written are the ones checked.
        let data: Data
        do { data = try SharedBoost(boost).data() } catch { return refuse(boost, error, library: library, on: window) }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = boost.shareFileName
        panel.allowedContentTypes = [UTType(filenameExtension: SharedBoost.fileExtension) ?? .json]
        let font = boost.look.font.flatMap { Boost.genericFonts.contains($0) ? nil : $0 }
        panel.message = "Anyone with Loon can open this file to add “\(boost.name)”."
            + (font.map { " Its font, \($0), is shared as \(BoostAddPrompt.fontName(Boost.genericFont(for: $0)).lowercased()), which every Mac has." } ?? "")
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            write(data, to: url, library: library)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    /// Says why `boost` cannot be shared, in a sheet; a hidden run keeps the reason for its checks instead.
    private static func refuse(_ boost: Boost, _ problem: SharedBoost.Problem, library: BrowserApplication, on window: NSWindow?) {
        library.shareRefusal = problem
        guard !library.isHidden else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Loon can’t share “\(boost.name)”"
        alert.informativeText = problem.message
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    /// The Share menu's choices for `boost`: its link on `library`'s pasteboard, or its file where the person saves it.
    static func choices(for boost: @escaping () -> Boost?, library: BrowserApplication, window: @escaping () -> NSWindow?,
                        copied: @escaping () -> Void = {}) -> [SiteSettingRow.Choice] {
        [.init(title: "Copy Link") { [weak library] in
            guard let library, let boost = boost() else { return }
            if copyLink(boost, library: library, from: window()) { copied() }
        },
         .init(title: "Save as File…") { [weak library] in
            guard let library, let boost = boost() else { return }
            if let folder = library.boostSaveFolderOverride {
                save(boost, to: folder.appending(path: boost.shareFileName), library: library, from: window())
            } else {
                saveWithPanel(boost, library: library, from: window())
            }
        }]
    }
}
