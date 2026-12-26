// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The import summary's optional "How Did It Go?" button and the one reminder it can set. The button opens a
/// window showing a message Loon fills in: the summary's counts, the reason that brought the person (A, B, C or
/// other) and whether they asked for the reminder. They copy it, or open it in their mail app, and send it
/// themselves. Loon never sends it, makes no request for it, and puts in no name, address, version or other
/// identifier. Ticking the reminder keeps one date in the library; on the first window opened 7 days later the
/// sidebar asks once whether they still use Loon, and that date is forgotten. See docs/privacy.md.
@MainActor
enum ArcMoveCheckIn {
    /// The reasons the Arc posts test, one per post.
    enum Reason: String, CaseIterable {
        case keepProject = "A"
        case pickUp = "B"
        case exportAgain = "C"
        case other = "Other"

        var title: String {
            switch self {
            case .keepProject: "A: keeping a project intact"
            case .pickUp: "B: picking up where I left off"
            case .exportAgain: "C: being able to export again"
            case .other: "Something else"
            }
        }
    }

    static let buttonTitle = "How Did It Go?"
    static let reminderDays = 7
    static let reminderText = "A week ago you moved from Arc to Loon and asked for this one reminder. Do you still use Loon?"
    /// Where Open in Mail addresses the message: Loon's support address, which reaches its maker.
    static let recipient = "support@loonbrowser.com"
    static let subject = "How my move from Arc to Loon went"
    static let reminderSubject = "Still using Loon a week after moving from Arc"
    static let footer = "Loon filled in the lines above and sent nothing. Change anything before you send it."
    static let copiedText = "Copied. Paste it in a reply or message to Loon’s maker; Loon sent nothing."

    /// Test seam: takes the mail link Open in Mail and the reminder's answers would hand macOS, so a test never opens
    /// the person's mail app.
    static var openOverride: ((URL) -> Void)?
    /// Test seam: the time the reminder is set from and checked against.
    static var now: () -> Date = Date.init

    /// The message, in the order the window shows it.
    static func message(counts: String, reason: Reason?, remind: Bool) -> String {
        [counts,
         "What brought me to Loon: \(reason?.title ?? "not picked")",
         "One reminder in \(reminderDays) days asking whether I still use Loon: \(remind ? "yes" : "no")",
         "",
         footer].joined(separator: "\n")
    }

    static func reminderMessage(stillUsing: Bool) -> String {
        "Still using Loon a week after moving from Arc: \(stillUsing ? "yes" : "no")\n\n\(footer)"
    }

    /// A `mailto:` link to `recipient` with `subject` and `body` filled in.
    static func mailURL(to recipient: String, subject: String, body: String) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = recipient
        components.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: body)]
        // URLComponents leaves "+" as it is, which mail apps read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    /// The summary's button, for an import that brought something over. A press hides the summary, so it shows
    /// `summary` again with Undo, `review` and this button for the rest of Undo's time, as Review… does.
    static func action(counts: ArcSidebarImport.Counts, summary: String, review: NoticeView.Action? = nil,
                       in window: BrowserWindowController) -> NoticeView.Action {
        NoticeView.Action(title: buttonTitle) { [weak window] in
            guard let window else { return }
            ArcMoveCheckInController.show(counts: ArcImportController.counts(counts), in: window)
            let again = action(counts: counts, summary: summary, review: review, in: window)
            ArcImportController.showWithUndo(summary, also: [review, again].compactMap(\.self), in: window)
        }
    }

    /// Hands `body` to the person's mail app, or with `mail` false copies it; either way the person sends it.
    static func hand(_ body: String, subject: String, mail: Bool, in window: BrowserWindowController?,
                     application: BrowserApplication) {
        if mail, let url = mailURL(to: recipient, subject: subject, body: body) {
            if let openOverride { openOverride(url) } else { NSWorkspace.shared.open(url) }
            return
        }
        application.pasteboard.declareTypes([.string], owner: nil)
        application.pasteboard.setString(body, forType: .string)
        window?.sidebar.showNotice(copiedText, style: .info, duration: 10)
    }

    /// Keeps the reminder's date, 7 days from now, or forgets it.
    static func setReminder(_ on: Bool, application: BrowserApplication) throws(CoreError) {
        let date = on ? now().addingTimeInterval(TimeInterval(reminderDays) * 24 * 60 * 60) : nil
        try application.store.setArcMoveReminder(date)
    }

    /// Asks once, in `window`'s sidebar, whether the person still uses Loon, when the reminder they asked for is due,
    /// and forgets it, so it is never asked again. A window whose sidebar already shows a notice, such as the Arc
    /// offer, leaves it for the next window, so the one reminder is never covered and lost.
    static func remindIfDue(in window: BrowserWindowController) {
        let application = window.application
        guard let due = application.store.arcMoveReminder, due <= now(), window.sidebar.noticeView.text == nil else { return }
        do { try application.store.setArcMoveReminder(nil) } catch {
            // Left kept, it would ask again at every window; better not to ask at all.
            return
        }
        func answer(_ stillUsing: Bool) -> NoticeView.Action {
            NoticeView.Action(title: stillUsing ? "Yes" : "No") { [weak window] in
                guard let window else { return }
                hand(reminderMessage(stillUsing: stillUsing), subject: reminderSubject, mail: true, in: window,
                     application: window.application)
            }
        }
        window.sidebar.noticeView.show(reminderText, style: .info, duration: nil, choices: [answer(true), answer(false)])
    }
}

/// The window "How Did It Go?" opens: the message as it will be sent, a reason to pick, the reminder box (off) and
/// buttons that hand the message over. Nothing leaves the window until the person presses Copy Message or Open in
/// Mail.
@MainActor
final class ArcMoveCheckInController: NSWindowController, NSWindowDelegate {
    private(set) static var current: ArcMoveCheckInController?

    @discardableResult
    static func show(counts: String, in window: BrowserWindowController) -> ArcMoveCheckInController {
        current?.close()
        let controller = ArcMoveCheckInController(counts: counts, browserWindow: window)
        current = controller
        if !window.application.isHidden { controller.showWindow(nil) }
        return controller
    }

    static var introText: String {
        "Loon fills in this message. You read it and send it yourself: Loon sends nothing, and the message holds only "
            + "the lines below. Open in Mail addresses it to \(ArcMoveCheckIn.recipient) in your mail app."
    }

    let counts: String
    private weak var browserWindow: BrowserWindowController?
    let application: BrowserApplication
    let reasonPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    let reminderBox = NSButton(checkboxWithTitle: "Remind me once in \(ArcMoveCheckIn.reminderDays) days to say whether I still use Loon",
                               target: nil, action: nil)
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    let copyButton = NSButton(title: "Copy Message", target: nil, action: nil)
    let mailButton = NSButton(title: "Open in Mail", target: nil, action: nil)
    let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)

    init(counts: String, browserWindow: BrowserWindowController) {
        self.counts = counts
        self.browserWindow = browserWindow
        application = browserWindow.application
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "How Did the Move Go?"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        build()
        update()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var reason: ArcMoveCheckIn.Reason? {
        let index = reasonPopUp.indexOfSelectedItem - 1
        return ArcMoveCheckIn.Reason.allCases.indices.contains(index) ? ArcMoveCheckIn.Reason.allCases[index] : nil
    }

    var message: String {
        ArcMoveCheckIn.message(counts: counts, reason: reason, remind: reminderBox.state == .on)
    }

    /// Picks `reason` as a person would, or the "Choose…" row for nil.
    func pick(_ reason: ArcMoveCheckIn.Reason?) {
        reasonPopUp.selectItem(at: reason.flatMap { ArcMoveCheckIn.Reason.allCases.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        update()
    }

    private func build() {
        let intro = NSTextField(wrappingLabelWithString: Self.introText)
        intro.font = .systemFont(ofSize: 12)
        intro.textColor = .secondaryLabelColor

        let reasonLabel = NSTextField(labelWithString: "What brought you to Loon?")
        reasonPopUp.addItem(withTitle: "Choose…")
        reasonPopUp.addItems(withTitles: ArcMoveCheckIn.Reason.allCases.map(\.title))
        reasonPopUp.target = self
        reasonPopUp.action = #selector(changed)
        let reasonRow = NSStackView(views: [reasonLabel, reasonPopUp])
        reasonRow.spacing = 8

        reminderBox.state = .off
        reminderBox.target = self
        reminderBox.action = #selector(changed)

        messageLabel.font = .systemFont(ofSize: 12)
        messageLabel.isSelectable = true
        let box = NSBox()
        box.titlePosition = .noTitle
        box.contentView = messageLabel
        box.contentViewMargins = NSSize(width: 10, height: 8)

        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        cancelButton.keyEquivalent = "\u{1b}"
        copyButton.target = self
        copyButton.action = #selector(copyMessage)
        mailButton.target = self
        mailButton.action = #selector(openInMail)
        mailButton.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancelButton, copyButton, mailButton])
        buttons.spacing = 8

        let stack = NSStackView(views: [intro, reasonRow, reminderBox, box, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(stack)
        window?.contentView = root
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: 480),
            intro.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            box.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
        ])
        intro.preferredMaxLayoutWidth = 440
        messageLabel.preferredMaxLayoutWidth = 420
    }

    @objc private func changed() { update() }

    private func update() {
        messageLabel.stringValue = message
    }

    @objc func copyMessage() { send(mail: false) }
    @objc func openInMail() { send(mail: true) }

    @objc func cancel() { close() }

    private func send(mail: Bool) {
        do {
            try ArcMoveCheckIn.setReminder(reminderBox.state == .on, application: application)
        } catch {
            application.report(error, in: browserWindow)
            return
        }
        ArcMoveCheckIn.hand(message, subject: ArcMoveCheckIn.subject, mail: mail, in: browserWindow, application: application)
        close()
    }

    func windowWillClose(_ notification: Notification) {
        if Self.current === self { Self.current = nil }
    }

    override func close() {
        super.close()
        if Self.current === self { Self.current = nil }
    }
}
