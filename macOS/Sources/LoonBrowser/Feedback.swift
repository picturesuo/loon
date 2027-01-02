// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import IOKit
import LoonCore

/// Help > Send Feedback… and Report a Bug…: one window that sends the person's words, and only the lines they leave
/// ticked, to Loon's service at board.loonbrowser.com, which emails them to Loon's maker with the person's address to
/// reply to and keeps nothing of them. The first time, the person proves their address with a 6-digit code the service
/// emails; the account that makes, the address and the service's key for it, is kept in the library
/// (`LoonStore.feedbackAccount`), so later reports need no code. See docs/privacy.md.
@MainActor
enum Feedback {
    enum Kind: String, CaseIterable {
        case bug, idea, other

        var label: String {
            switch self {
            case .bug: "Bug"
            case .idea: "Idea"
            case .other: "Other"
            }
        }

        var windowTitle: String { self == .bug ? "Report a Bug" : "Send Feedback" }

        var question: String {
            switch self {
            case .bug: "What went wrong?"
            case .idea: "What would make Loon better?"
            case .other: "What would you like to tell us?"
            }
        }
    }

    /// The lines a report can carry besides the person's words, in the order the window shows them.
    enum Line: String, CaseIterable {
        case version, macos, mac, engine, page, picture

        /// The defaults LOON-1070's preview staged: what is about Loon and the Mac starts ticked, the page and its
        /// picture do not.
        var startsTicked: Bool { self != .page && self != .picture }
    }

    /// Tests point it at a local server.
    static var service = URL(string: "https://board.loonbrowser.com")!
    /// The service's limits: the words, each line, and the picture in bytes.
    static let textLimit = 5000
    static let lineLimit = 5000
    static let pictureLimit = 1024 * 1024

    /// Calls `path` on the service with `body` as JSON. Throws when the service cannot be reached.
    static func call(_ path: String, _ body: [String: Any]) async throws -> (Int, [String: Any]) {
        var request = URLRequest(url: service.appending(path: path), timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Fixed, because by default these carry Loon's build, the Darwin version and the Mac's languages, which only a
        // ticked line may send.
        request.setValue("Loon", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, answer)
    }

    /// An ephemeral session still keeps cookies, a cache and credentials in memory until Loon quits; this one keeps none.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        return URLSession(configuration: configuration)
    }()

    /// What the window can offer to send about Loon, this Mac and the browser window it was opened over, each as the
    /// line the window shows and sends. A line with nothing to say is left out.
    struct Facts {
        var lines: [Line: String] = [:]
        var picture: Data?

        @MainActor
        static func read(window: BrowserWindowController?) -> Facts {
            var facts = Facts()
            // Only Loon's own bundle names Loon's version: under tests or `swift run` the main bundle is another program.
            let loon = Bundle.main.bundleIdentifier?.hasPrefix("io.github.picturesuo.loon") == true
            let version = loon ? Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String : nil
            facts.lines[.version] = "Loon version: \(version ?? "a build from source")"
            let system = ProcessInfo.processInfo.operatingSystemVersion
            facts.lines[.macos] = "macOS version: \(system.majorVersion).\(system.minorVersion)"
                + (system.patchVersion == 0 ? "" : ".\(system.patchVersion)")
            facts.lines[.mac] = "Mac: " + (productName()
                ?? [sysctl("hw.model"), sysctl("machdep.cpu.brand_string")].compactMap(\.self).joined(separator: ", "))
            if let tab = window?.selectedTab {
                facts.lines[.engine] = "This window’s engine: \(tab.engine == .chromium ? "Chromium" : "WebKit")"
                if let url = tab.url, !tab.isBlank { facts.lines[.page] = "This page’s address: \(url.absoluteString)" }
            }
            return facts
        }

        /// The name people know their Mac by, such as "MacBook Air (M1, 2020)", which Apple silicon Macs give in the
        /// device tree; nil where it is missing.
        private static func productName() -> String? {
            let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
            guard entry != 0 else { return nil }
            defer { IOObjectRelease(entry) }
            guard let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Data else { return nil }
            let name = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : name
        }

        private static func sysctl(_ name: String) -> String? {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
            var bytes = [CChar](repeating: 0, count: size)
            guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
            return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    /// A JPEG of `png` no larger than the service takes, made smaller until it fits; nil if it cannot be made.
    static func jpeg(_ png: Data) -> Data? {
        guard var image = NSBitmapImageRep(data: png) else { return nil }
        for _ in 0..<4 {
            for quality in [0.8, 0.6, 0.4] {
                if let data = image.representation(using: .jpeg, properties: [.compressionFactor: quality]),
                   data.count <= pictureLimit { return data }
            }
            guard let half = image.halved() else { return nil }
            image = half
        }
        return nil
    }

    /// The person's own words for a service answer that is not a success.
    static func problem(_ status: Int, _ answer: [String: Any]) -> String {
        if status == 429 {
            let until = (answer["until"] as? String).flatMap { untilFormat.date(from: $0) }
            let time = until.map { $0.formatted(Date.FormatStyle(date: .omitted, time: .shortened, calendar: .autoupdatingCurrent,
                                                                timeZone: .autoupdatingCurrent)) }
            return "Loon’s service takes no more today." + (time.map { " Try again after \($0)." } ?? " Try again tomorrow.")
        }
        if status == 410 { return "That code has run out. Send a new code." }
        if status == 400, answer["error"] as? String == "code" {
            let left = answer["left"] as? Int ?? 0
            return left > 0 ? "That code isn’t right. \(left == 1 ? "1 try" : "\(left) tries") left." : "That code isn’t right. Send a new code."
        }
        if status == 400, answer["error"] as? String == "email" { return emailProblem }
        return unreachable
    }

    private static let untilFormat: ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format
    }()

    static let unreachable = "Loon couldn’t reach its service. Check your connection and try again."
    static let emailProblem = "That doesn’t look like an email address."
}

private extension NSTextField {
    /// The text of a line that shows only while it has some, so an empty one leaves no gap.
    var message: String {
        get { stringValue }
        set {
            stringValue = newValue
            isHidden = newValue.isEmpty
            window?.fitContent()
        }
    }
}

private extension NSWindow {
    /// Sizes the window to its content, keeping its top edge where it is.
    func fitContent() {
        guard let root = contentView else { return }
        root.layoutSubtreeIfNeeded()
        var frame = frameRect(forContentRect: NSRect(origin: .zero, size: root.fittingSize))
        frame.origin = NSPoint(x: self.frame.minX, y: self.frame.maxY - frame.height)
        setFrame(frame, display: true)
    }
}

private extension NSBitmapImageRep {
    func halved() -> NSBitmapImageRep? {
        let width = pixelsWide / 2, height = pixelsHigh / 2
        guard width > 0, height > 0, let cg = cgImage,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage().map(NSBitmapImageRep.init(cgImage:))
    }
}

/// The window both Help items open. Its screens: write (kind, words, the ticked lines, and the email the first time or
/// Sending as after), code (the emailed 6 digits), sent, and delete (Delete My Account's question).
@MainActor
final class FeedbackWindowController: NSWindowController, NSWindowDelegate {
    enum Screen { case write, code, sent, delete }

    private(set) static var current: FeedbackWindowController?

    /// Opens the window for `kind` over `window`. An open one holding unsent words is brought forward with `kind` picked;
    /// any other is replaced, so the lines and picture are of the page now in front.
    @discardableResult
    static func show(_ kind: Feedback.Kind, application: BrowserApplication, over window: BrowserWindowController?) -> FeedbackWindowController {
        if let current {
            if current.screen != .sent, !current.words.isEmpty {
                current.pick(kind)
                if !application.isHidden { current.showWindow(nil) }
                return current
            }
            current.close()
        }
        let controller = FeedbackWindowController(kind: kind, application: application, browserWindow: window)
        current = controller
        if !application.isHidden { controller.showWindow(nil) }
        return controller
    }

    let application: BrowserApplication
    private(set) var kind: Feedback.Kind
    private(set) var screen: Screen = .write
    private(set) var facts: Feedback.Facts
    /// Whether the window was opened over a browser window, the one its picture would show.
    let offersPicture: Bool
    /// Finishes when the window's picture is made; tests wait on it.
    private(set) var pictureTask: Task<Void, Never>?

    let kindControl = NSSegmentedControl(labels: Feedback.Kind.allCases.map(\.label), trackingMode: .selectOne, target: nil, action: nil)
    let questionLabel = NSTextField(labelWithString: "")
    let textView = NSTextView()
    private(set) var tickBoxes: [Feedback.Line: NSButton] = [:]
    let thumbnail = NSButton()
    /// The page's whole address, which can be longer than the window: it scrolls.
    let pageAddressView = NSTextView()
    private var picturePopover: NSPopover?
    let emailField = NSTextField()
    let emailRows = NSStackView()
    let accountRow = NSStackView()
    let sendingAsLabel = NSTextField(labelWithString: "")
    let deleteAccountButton = NSButton(title: "Delete My Account…", target: nil, action: nil)
    let errorLabel = NSTextField(wrappingLabelWithString: "")
    let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    let sendButton = NSButton(title: "Send", target: nil, action: nil)

    let codeIntro = NSTextField(wrappingLabelWithString: "")
    let codeField = NSTextField()
    let newCodeButton = NSButton(title: "Send a New Code", target: nil, action: nil)
    let codeErrorLabel = NSTextField(wrappingLabelWithString: "")
    let backButton = NSButton(title: "Back", target: nil, action: nil)
    let confirmButton = NSButton(title: "Confirm and Send", target: nil, action: nil)

    let sentLabel = NSTextField(wrappingLabelWithString: "")
    let doneButton = NSButton(title: "Done", target: nil, action: nil)

    let deleteLabel = NSTextField(wrappingLabelWithString: "")
    let deleteErrorLabel = NSTextField(wrappingLabelWithString: "")
    let keepButton = NSButton(title: "Cancel", target: nil, action: nil)
    let reallyDeleteButton = NSButton(title: "Delete", target: nil, action: nil)

    private var screens: [Screen: NSView] = [:]
    /// The address a code was last sent to, which Confirm proves.
    private(set) var codeAddress: String?

    init(kind: Feedback.Kind, application: BrowserApplication, browserWindow: BrowserWindowController?) {
        self.kind = kind
        self.application = application
        facts = .read(window: browserWindow)
        offersPicture = browserWindow != nil
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 400),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        build()
        pick(kind)
        show(.write)
        window.center()
        if let browserWindow {
            pictureTask = Task { [weak self, weak browserWindow] in
                guard let browserWindow, let png = try? await WindowSnapshot.png(of: browserWindow) else { return }
                self?.takePicture(Feedback.jpeg(png))
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static let width: CGFloat = 480
    private static let inner = width - 40

    // MARK: What is sent

    /// The lines that go with the words: exactly those ticked, as the window shows them. The picture goes on its own.
    var tickedLines: [String] {
        // The page line is shown as its tick box's title and its address below it; it is sent as one line.
        Feedback.Line.allCases.filter { $0 != .picture && tickBoxes[$0]?.state == .on }.compactMap { facts.lines[$0] }
    }

    var sendsPicture: Bool { tickBoxes[.picture]?.state == .on && facts.picture != nil }

    var words: String { textView.string.trimmingCharacters(in: .whitespacesAndNewlines) }

    func reportBody(_ account: FeedbackAccount) -> [String: Any] {
        var body: [String: Any] = ["email": account.email, "key": account.key, "kind": kind.rawValue, "text": words, "lines": tickedLines]
        if sendsPicture, let picture = facts.picture { body["picture"] = picture.base64EncodedString() }
        return body
    }

    // MARK: Building

    private func build() {
        kindControl.target = self
        kindControl.action = #selector(kindChanged)
        questionLabel.font = .systemFont(ofSize: 13, weight: .semibold)

        textView.isRichText = false
        textView.font = .systemFont(ofSize: 13)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.allowsUndo = true
        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true

        let sentWith = NSTextField(labelWithString: "Sent with it")
        sentWith.font = .systemFont(ofSize: 12, weight: .semibold)
        var tickViews: [NSView] = [sentWith]
        for line in Feedback.Line.allCases {
            let title = switch line {
            case .picture: "A picture of this window, with its tab names and every page it shows"
            case .page: facts.lines[line].map { _ in Self.pageTitle }
            default: facts.lines[line]
            }
            guard let title, line != .picture || offersPicture else { continue }
            let box = NSButton(checkboxWithTitle: title, target: nil, action: nil)
            box.state = line.startsTicked ? .on : .off
            box.lineBreakMode = .byWordWrapping
            box.cell?.wraps = true
            box.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            tickBoxes[line] = box
            if line == .picture {
                box.isEnabled = false
                thumbnail.isBordered = false
                thumbnail.title = ""
                thumbnail.imageScaling = .scaleProportionallyUpOrDown
                thumbnail.toolTip = "Show the picture larger"
                thumbnail.target = self
                thumbnail.action = #selector(showPicture)
                thumbnail.wantsLayer = true
                thumbnail.layer?.cornerRadius = 3
                thumbnail.layer?.borderWidth = 1
                thumbnail.layer?.borderColor = NSColor.separatorColor.cgColor
                NSLayoutConstraint.activate([thumbnail.widthAnchor.constraint(equalToConstant: 48),
                                             thumbnail.heightAnchor.constraint(equalToConstant: 30)])
                let row = NSStackView(views: [box, thumbnail])
                row.spacing = 8
                tickViews.append(row)
            } else if line == .page, let page = facts.lines[.page] {
                tickViews.append(box)
                tickViews.append(addressScroll(page.dropFirst(Self.pageTitle.count + 1)))
            } else {
                tickViews.append(box)
                box.widthAnchor.constraint(lessThanOrEqualToConstant: Self.inner).isActive = true
            }
        }
        let nothingElse = NSTextField(labelWithString: "Apart from the picture: no History, no other pages, no passwords.")
        nothingElse.font = .systemFont(ofSize: 11)
        nothingElse.textColor = .secondaryLabelColor
        tickViews.append(nothingElse)
        let ticks = Self.column(tickViews, spacing: 5)

        let emailLabel = NSTextField(labelWithString: "Your email, so Loon’s maker can answer")
        emailLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        emailField.placeholderString = "you@example.com"
        emailField.contentType = .emailAddress
        let hint = Self.note("The first time, we email you a 6-digit code. No password.")
        emailRows.setViews([emailLabel, emailField, hint], in: .leading)
        emailRows.orientation = .vertical
        emailRows.alignment = .leading
        emailRows.spacing = 5

        Self.link(deleteAccountButton, color: .systemRed)
        deleteAccountButton.target = self
        deleteAccountButton.action = #selector(askToDelete)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        accountRow.setViews([sendingAsLabel, spacer, deleteAccountButton], in: .leading)
        accountRow.spacing = 8

        Self.error(errorLabel)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        sendButton.keyEquivalent = "\r"
        sendButton.target = self
        sendButton.action = #selector(send)

        let write = Self.column([kindControl, questionLabel, scroll, ticks, emailRows, accountRow, errorLabel,
                                 Self.buttons([cancelButton, sendButton])], spacing: 12)
        for view in [scroll, emailRows, emailField, accountRow, errorLabel] {
            view.widthAnchor.constraint(equalToConstant: Self.inner).isActive = true
        }
        scroll.heightAnchor.constraint(equalToConstant: 110).isActive = true

        // Code
        let checkMail = NSTextField(labelWithString: "Check your email")
        checkMail.font = .systemFont(ofSize: 15, weight: .semibold)
        codeField.placeholderString = "6-digit code"
        codeField.font = .monospacedDigitSystemFont(ofSize: 20, weight: .regular)
        codeField.alignment = .center
        codeField.contentType = .oneTimeCode
        codeField.widthAnchor.constraint(equalToConstant: 160).isActive = true
        Self.link(newCodeButton, color: .linkColor)
        newCodeButton.target = self
        newCodeButton.action = #selector(sendNewCode)
        Self.error(codeErrorLabel)
        backButton.target = self
        backButton.action = #selector(back)
        backButton.keyEquivalent = "\u{1b}"
        confirmButton.target = self
        confirmButton.action = #selector(confirm)
        confirmButton.keyEquivalent = "\r"
        let code = Self.column([checkMail, codeIntro, codeField, newCodeButton, codeErrorLabel,
                                Self.buttons([backButton, confirmButton])], spacing: 12)

        // Sent
        let sentTitle = NSTextField(labelWithString: "Sent")
        sentTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        doneButton.target = self
        doneButton.action = #selector(done)
        doneButton.keyEquivalent = "\r"
        let sent = Self.column([sentTitle, sentLabel, Self.buttons([doneButton])], spacing: 12)

        // Delete
        let deleteTitle = NSTextField(labelWithString: "Delete your Loon account?")
        deleteTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        Self.error(deleteErrorLabel)
        keepButton.target = self
        keepButton.action = #selector(keep)
        keepButton.keyEquivalent = "\u{1b}"
        reallyDeleteButton.target = self
        reallyDeleteButton.action = #selector(deleteAccount)
        reallyDeleteButton.hasDestructiveAction = true
        reallyDeleteButton.bezelColor = .systemRed
        let delete = Self.column([deleteTitle, deleteLabel, deleteErrorLabel, Self.buttons([keepButton, reallyDeleteButton])], spacing: 12)

        for label in [codeIntro, sentLabel, deleteLabel, errorLabel, codeErrorLabel, deleteErrorLabel] {
            label.preferredMaxLayoutWidth = Self.inner
        }
        screens = [.write: write, .code: code, .sent: sent, .delete: delete]
    }

    static let pageTitle = "This page’s address:"

    /// The address under its tick box, in full: up to three lines show, and a longer one scrolls.
    private func addressScroll(_ address: Substring) -> NSView {
        let indent: CGFloat = 20, width = Self.inner - indent
        // The text view follows the visible width by autoresizing, which adds each change of that width to its own:
        // it must start exactly as wide as what shows (the scroll view's width less any scroll bar), or every line
        // keeps the difference and runs past the right edge.
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        pageAddressView.string = String(address)
        pageAddressView.font = .systemFont(ofSize: 12)
        pageAddressView.textColor = .secondaryLabelColor
        pageAddressView.isEditable = false
        pageAddressView.isSelectable = true
        pageAddressView.drawsBackground = false
        pageAddressView.textContainerInset = .zero
        pageAddressView.textContainer?.lineFragmentPadding = 0
        pageAddressView.autoresizingMask = [.width]
        pageAddressView.isVerticallyResizable = true
        pageAddressView.isHorizontallyResizable = false
        pageAddressView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        pageAddressView.textContainer?.widthTracksTextView = true
        scroll.documentView = pageAddressView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let shows = scroll.contentSize.width
        pageAddressView.frame = NSRect(x: 0, y: 0, width: shows, height: 0)
        pageAddressView.textContainer?.size = NSSize(width: shows, height: .greatestFiniteMagnitude)
        if let container = pageAddressView.textContainer { pageAddressView.layoutManager?.ensureLayout(for: container) }
        let used = pageAddressView.layoutManager.flatMap { manager in
            pageAddressView.textContainer.map { manager.usedRect(for: $0).height }
        } ?? 15
        let lineHeight = ceil(NSFont.systemFont(ofSize: 12).boundingRectForFont.height)
        let holder = NSView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: width),
            scroll.heightAnchor.constraint(equalToConstant: min(ceil(used), lineHeight * 3)),
            scroll.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: indent),
            scroll.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: holder.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        ])
        return holder
    }

    private static func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    private static func buttons(_ buttons: [NSButton]) -> NSStackView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [spacer] + buttons)
        row.spacing = 8
        row.widthAnchor.constraint(equalToConstant: inner).isActive = true
        return row
    }

    private static func note(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        return label
    }

    private static func error(_ label: NSTextField) {
        label.font = .systemFont(ofSize: 12)
        label.textColor = .systemRed
        label.isHidden = true
    }

    private static func link(_ button: NSButton, color: NSColor) {
        button.isBordered = false
        button.attributedTitle = NSAttributedString(string: button.title, attributes: [
            .foregroundColor: color, .font: NSFont.systemFont(ofSize: 12),
        ])
    }

    // MARK: Showing

    func pick(_ kind: Feedback.Kind) {
        self.kind = kind
        kindControl.selectedSegment = Feedback.Kind.allCases.firstIndex(of: kind) ?? 0
        questionLabel.stringValue = kind.question
        window?.title = kind.windowTitle
    }

    func show(_ screen: Screen) {
        self.screen = screen
        let account = application.store.feedbackAccount
        emailRows.isHidden = account != nil
        accountRow.isHidden = account == nil
        if let account {
            let line = NSMutableAttributedString(string: "Sending as ", attributes: [.font: NSFont.systemFont(ofSize: 12)])
            line.append(NSAttributedString(string: account.email, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]))
            sendingAsLabel.attributedStringValue = line
        }
        let address = account?.email ?? codeAddress ?? emailField.stringValue
        codeIntro.stringValue = "We sent a 6-digit code to \(address). It works for 15 minutes."
        sentLabel.stringValue = "Loon’s maker reads it and answers \(address) from support@loonbrowser.com."
        deleteLabel.stringValue = "Loon’s service forgets \(address) now. Reports you already sent stay with Loon’s maker "
            + "unless you ask at support@loonbrowser.com."
        guard let window, let view = screens[screen] else { return }
        let root = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            view.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            view.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            view.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            root.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        window.contentView = root
        window.fitContent()
        // A selectable text view scrolls to its end when its text is set; the address reads from its start.
        pageAddressView.scroll(.zero)
        switch screen {
        case .write: window.makeFirstResponder(account == nil && !words.isEmpty ? emailField : textView)
        case .code: window.makeFirstResponder(codeField)
        case .sent, .delete: break
        }
    }

    private func takePicture(_ jpeg: Data?) {
        facts.picture = jpeg
        guard let box = tickBoxes[.picture] else { return }
        box.isEnabled = jpeg != nil
        thumbnail.image = jpeg.flatMap(NSImage.init(data:))
        if jpeg == nil { box.title = "A picture of this window (it couldn’t be made)" }
    }

    // MARK: Actions

    @objc private func kindChanged() {
        pick(Feedback.Kind.allCases[max(0, kindControl.selectedSegment)])
    }

    @objc func cancel() { close() }
    @objc func done() { close() }
    @objc func back() { codeErrorLabel.message = ""; show(.write) }
    @objc func keep() { deleteErrorLabel.message = ""; show(.write) }
    @objc func askToDelete() { show(.delete) }

    @objc func showPicture() {
        guard let jpeg = facts.picture, let image = NSImage(data: jpeg), image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(1, 640 / image.size.width, 420 / image.size.height)
        let view = NSImageView(image: image)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.frame = NSRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
        let content = NSViewController()
        content.view = view
        let popover = NSPopover()
        popover.contentViewController = content
        popover.behavior = .transient
        popover.show(from: thumbnail, opening: .right)
        picturePopover = popover
    }

    /// Send: with an account, sends the report; the first time, asks the service to email a code to the address.
    @objc func send() { Task { await sendNow() } }
    @objc func confirm() { Task { await confirmNow() } }
    @objc func sendNewCode() { Task { await askCode(codeAddress ?? emailField.stringValue) } }
    @objc func deleteAccount() { Task { await deleteNow() } }

    func sendNow() async {
        errorLabel.message = ""
        guard !words.isEmpty else { return errorLabel.message = "Write a few words first." }
        guard words.utf16.count <= Feedback.textLimit else {
            return errorLabel.message = "Keep it to 5,000 characters; this has \(words.utf16.count.formatted())."
        }
        guard tickedLines.allSatisfy({ $0.utf16.count <= Feedback.lineLimit }) else {
            return errorLabel.message = "This page’s address is too long to send. Untick it, and copy the part that matters into your words."
        }
        if let account = application.store.feedbackAccount {
            await report(as: account)
        } else {
            await askCode(emailField.stringValue)
        }
    }

    func confirmNow() async {
        codeErrorLabel.message = ""
        let code = codeField.stringValue.filter { !$0.isWhitespace }
        guard let email = codeAddress else { return show(.write) }
        guard code.count == 6, code.allSatisfy(\.isASCII), code.allSatisfy(\.isNumber) else {
            return codeErrorLabel.message = "Type the 6 digits from the email."
        }
        guard let (status, answer) = await busy({ try await Feedback.call("/account/confirm", ["email": email, "code": code]) }) else {
            return codeErrorLabel.message = Feedback.unreachable
        }
        guard status == 200, let key = answer["key"] as? String else {
            return codeErrorLabel.message = Feedback.problem(status, answer)
        }
        let account = FeedbackAccount(email: email, key: key)
        do { try application.store.setFeedbackAccount(account) } catch {
            return codeErrorLabel.message = BrowserApplication.describe(error)
        }
        codeField.stringValue = ""
        // The code is used now, so a report that fails from here is tried again from the write screen, as the account.
        show(.write)
        await report(as: account)
    }

    private func askCode(_ typed: String) async {
        let email = typed.trimmingCharacters(in: .whitespaces)
        let label = screen == .code ? codeErrorLabel : errorLabel
        label.message = ""
        guard email.count <= 254, email.wholeMatch(of: /[^\s@]+@[^\s@.]+(\.[^\s@.]+)+/) != nil else {
            return label.message = Feedback.emailProblem
        }
        guard let (status, answer) = await busy({ try await Feedback.call("/account/code", ["email": email]) }) else {
            return label.message = Feedback.unreachable
        }
        guard status == 200 else { return label.message = Feedback.problem(status, answer) }
        codeAddress = email
        show(.code)
    }

    private func report(as account: FeedbackAccount) async {
        let body = reportBody(account)
        guard let (status, answer) = await busy({ try await Feedback.call("/report", body) }) else {
            return errorLabel.message = Feedback.unreachable
        }
        if status == 401 {
            // The service no longer knows the key: the account was deleted, or proven again on another Mac.
            try? application.store.setFeedbackAccount(nil)
            emailField.stringValue = account.email
            show(.write)
            return await askCode(account.email)
        }
        guard status == 200 else { return errorLabel.message = Feedback.problem(status, answer) }
        textView.string = ""
        show(.sent)
    }

    func deleteNow() async {
        deleteErrorLabel.message = ""
        guard let account = application.store.feedbackAccount else { return show(.write) }
        guard let (status, answer) = await busy({ try await Feedback.call("/account/delete", ["email": account.email, "key": account.key]) }) else {
            return deleteErrorLabel.message = Feedback.unreachable
        }
        // 401: the service has no account for this key any more, so there is nothing left to delete there.
        guard status == 200 || status == 401 else { return deleteErrorLabel.message = Feedback.problem(status, answer) }
        do { try application.store.setFeedbackAccount(nil) } catch {
            return deleteErrorLabel.message = BrowserApplication.describe(error)
        }
        emailField.stringValue = ""
        codeAddress = nil
        show(.write)
    }

    /// Runs one call with the buttons off; nil when the service could not be reached.
    private func busy(_ call: @MainActor () async throws -> (Int, [String: Any])) async -> (Int, [String: Any])? {
        let buttons = [sendButton, confirmButton, newCodeButton, reallyDeleteButton, deleteAccountButton]
        buttons.forEach { $0.isEnabled = false }
        defer { buttons.forEach { $0.isEnabled = true } }
        return try? await call()
    }

    func windowWillClose(_ notification: Notification) {
        pictureTask?.cancel()
        if Self.current === self { Self.current = nil }
    }

    override func close() {
        super.close()
        pictureTask?.cancel()
        if Self.current === self { Self.current = nil }
    }
}
