// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// File > Import from Arc, the launcher's Import from Arc and the sidebar's one-time offer: one click brings Arc's
/// profiles, spaces, favorites, pinned tabs, folders, Today tabs, split views, archived tabs, visited sites and, after
/// one macOS Keychain prompt, sign-ins and saved passwords over from Arc's own folder, with no preview, then says what
/// came over and offers Undo for 30 seconds. Reading and planning run off the main thread; only the commit blocks it. See docs/import.md.
@MainActor
extension ArcImportController {
    /// What one click came to, for tests and receipts.
    enum FolderOutcome: Equatable {
        case imported(ArcSidebarImport.Counts)
        /// Everything was already in Loon.
        case nothingNew
        /// Nothing was read or written; the text says why.
        case refused(String)
        /// The library could not save it; nothing was written.
        case failed(String)
        /// Another import is still running.
        case busy
    }

    static let offerTitle = "Moving from Arc?"
    static let offerMessage = "Bring your spaces, tabs and favorites over in one click."
    static let offerText = "\(offerTitle) \(offerMessage)"
    /// The summary card's title after an import that brought something over.
    static let summaryTitle = "Arc is here"
    static let savingText = "Arc is saving its sidebar; try again in a moment."
    /// How long the summary offers Undo.
    static var undoSeconds: TimeInterval = 30

    /// Whether an import from Arc's folder is running, either way in; one waits for the other.
    static var isImporting = false
    /// The last outcome of a click, for tests and receipts, and the Undo it offers while `undoEnds` has not passed.
    private(set) static var lastFolderOutcome: FolderOutcome?
    private(set) static var lastUndo: ArcSidebarImport.Undo?
    /// When the last import's Undo stops being offered.
    private(set) static var undoEnds: Date?
    /// The last import's summary drawn as a card, and the text it stands for, so the summary shown again (after
    /// Review… or How Did It Go?) is the same card.
    private(set) static var lastSummaryCard: (text: String, card: NoticeView.Card)?
    /// The cookies and passwords the last import added, which its Undo removes first; dropped once Undo ends, so
    /// nothing of them is held past it.
    private static var lastSignInUndo = SignInUndo()
    /// What the last click did with Arc's sign-ins, for tests.
    private(set) static var lastSignInOutcome: SignInOutcome?
    /// Test seam: picks the folder when macOS refuses Loon's reading of Arc's, instead of an Open panel; nil cancels.
    static var chooseArcFolderOverride: (() -> URL?)?
    /// Test seam: how long to wait before reading a sidebar Arc was saving a second time.
    static var savingRetryDelay: Duration = .seconds(1)

    /// Forgets the last outcome and Undo, so a test reads only its own click's.
    static func resetForTesting() {
        lastFolderOutcome = nil
        undoSeconds = 30
        lastUndo = nil
        undoEnds = nil
        lastExtensionFindings = nil
        lastSignInUndo = SignInUndo()
        lastSignInOutcome = nil
        lastPasswordOutcome = nil
    }

    /// Shows the offer in `window` once per library: only while Arc's sidebar file is there and the library has
    /// neither brought Arc over nor turned the offer down.
    static func offerIfNeeded(in window: BrowserWindowController) {
        let application = window.application
        guard !application.welcomeDue, !application.store.answeredArcOffer,
              !application.windows.contains(where: { $0 !== window && $0.sidebar.noticeView.text == offerText }),
              arcIsHere(for: application)
        else { return }
        let card = NoticeView.Card(mark: .offer, title: offerTitle, message: offerMessage)
        window.sidebar.noticeView.show(card: card, text: offerText, choices: [
            NoticeView.Action(title: "Bring Over") { [weak window] in
                guard let window else { return }
                Task { await bringOver(in: window) }
            },
            NoticeView.Action(title: "Not Now") { [weak window] in
                guard let window else { return }
                do { try window.application.store.declineArcOffer() } catch { window.application.report(error, in: window) }
            },
        ])
    }

    /// Whether there is an Arc sidebar to bring over, or one macOS has to be asked for.
    static func arcIsHere(for application: BrowserApplication) -> Bool {
        application.arcDirectory.map { ArcSidebarImport.hasSidebar(folder: $0) } ?? false
    }

    /// Why Arc cannot be brought over, for the welcome's Arc choice; nil when it can. Neither says Arc itself is
    /// missing: Loon looks only for its saved tabs, and a library that is not the person's own looks for nothing.
    static func whyNoArc(for application: BrowserApplication) -> String? {
        if application.arcDirectory == nil { return "Only your main library brings Arc over" }
        return arcIsHere(for: application) ? nil : "No saved Arc tabs on this Mac"
    }

    /// What an import says in a library with no Arc folder (`BrowserApplication.arcDirectory`).
    static let separateLibraryText = "Loon brings Arc over only into your main library, and this is a separate one. Nothing was imported."

    /// Undo for the last import while it is offered, as the summary's Undo button does; false once it has ended.
    @discardableResult
    static func undoLastImport(in window: BrowserWindowController) async -> Bool {
        guard let undo = lastUndo, let undoEnds, undoEnds.timeIntervalSinceNow > 0 else { return false }
        await self.undo(undo, signIns: lastSignInUndo, in: window)
        return true
    }

    /// Reads Arc's folder, brings everything new over into the window's profile in one change and shows the summary
    /// with Undo. The window stays on the space it was on, Home on a first run.
    @discardableResult
    static func bringOver(in window: BrowserWindowController) async -> FolderOutcome {
        guard !isImporting else { return .busy }
        isImporting = true
        defer { isImporting = false }
        // A new import's notice takes the place of the last one's, Undo included.
        lastUndo = nil
        undoEnds = nil
        lastSummaryCard = nil
        lastSignInUndo = SignInUndo()
        let outcome = await run(in: window)
        lastFolderOutcome = outcome
        return outcome
    }

    private static func run(in window: BrowserWindowController) async -> FolderOutcome {
        let application = window.application
        guard var folder = application.arcDirectory else { return refuse(separateLibraryText, in: window) }
        let library: ArcSidebarImport.Library
        do {
            library = try await read(folder)
        } catch .notReadable {
            // Arc rewrites the whole file when it saves; a moment later it is complete again.
            try? await Task.sleep(for: savingRetryDelay)
            do { library = try await read(folder) } catch { return refuse(describe(error), in: window) }
        } catch .accessDenied {
            guard let chosen = await chooseFolder(folder, application: application, sheetOn: window.window) else {
                return refuse("macOS didn’t let Loon read Arc’s folder. Nothing was imported.", in: window)
            }
            folder = chosen
            do { library = try await read(folder) } catch { return refuse(describe(error), in: window) }
        } catch {
            return refuse(describe(error), in: window)
        }

        // Asked once Arc's sidebar is read, so a sidebar Loon cannot read never brings the Keychain prompt, and before
        // the library is snapshotted, so pages loading while the prompt waits do not make the sidebar plan again.
        let profile = window.profileID
        let arcRead = await readArc(Set(library.profiles), into: profile, folder: folder, application: application)
        let settings = spaceSettings()
        let icons = spaceIcons()
        let reserved = application.store.pendingProfileRemovals
        let snapshot = application.state
        let starter = StarterSet.removal(of: application.store.starterSet, from: snapshot)
        let read = library
        let planned = await Task.detached(priority: .userInitiated) { () -> ArcSidebarImport.Plan? in
            try? starterSetAside(starter, then: snapshot) { state throws(CoreError) in
                try ArcSidebarImport.plan(read, into: profile, state: state, reservedProfiles: reserved,
                                          spaceSettings: settings, spaceIcon: icons)
            }
        }.value
        do {
            var plan: ArcSidebarImport.Plan
            if let planned, application.state == snapshot {
                plan = planned
            } else {
                // The library changed while the plan was made: plan again against it as it is now.
                let reserved = application.store.pendingProfileRemovals, settings = spaceSettings(), icons = spaceIcons()
                plan = try starterSetAside(StarterSet.removal(of: application.store.starterSet, from: application.state),
                                           then: application.state) { state throws(CoreError) in
                    try ArcSidebarImport.plan(library, into: profile, state: state, reservedProfiles: reserved,
                                              spaceSettings: settings, spaceIcon: icons)
                }
            }
            guard !plan.commands.isEmpty else {
                if !plan.siteVisits.isEmpty { try application.tryPerformArcImport(plan) }
                let (signInOutcome, passwordOutcome, signInUndo) = await addSignInsAndPasswords(arcRead, into: profile,
                                                                                                application: application)
                if !signInUndo.isEmpty {
                    // Only sign-ins or passwords came over: Undo removes them and changes nothing else.
                    startUndo(ArcSidebarImport.Undo(selectedSpaceID: application.state.selectedSpaceID), signIns: signInUndo)
                }
                let findings = await findExtensions(in: folder, library: library, into: profile, application: application)
                let text = "Everything in Arc’s sidebar is already in Loon." + signInSentence(signInOutcome, passwordOutcome)
                    + chromiumSignInsSentence(arcRead.cookiesInChromium) + extensionsSentence(findings)
                let review = reviewAction(findings, in: window, summary: signInUndo.isEmpty ? nil : text)
                lastSummaryCard = (text, summaryCard(text, title: "Already in Loon", counts: nil, signIns: signInOutcome,
                                                     passwords: passwordOutcome))
                if !signInUndo.isEmpty {
                    showWithUndo(text, also: review.map { [$0] } ?? [], in: window)
                } else if let review, let card = lastSummaryCard?.card {
                    window.sidebar.noticeView.show(card: card, text: text, duration: undoSeconds, choices: [], folded: [review])
                } else {
                    window.sidebar.showNotice(text, style: .info)
                }
                return .nothingNew
            }
            try application.tryPerformArcImport(plan)
            // Sign-ins and passwords are added after the sidebar is in, so the profiles it made are there to receive them.
            let (signInOutcome, passwordOutcome, signInUndo) = await addSignInsAndPasswords(arcRead, into: profile,
                                                                                            application: application)
            application.fetchIconsOfAddedRows(in: window.context)
            startUndo(plan.undo, signIns: signInUndo)
            // Extensions are read after the sidebar is in, so the profiles it made are there to receive them.
            let findings = await findExtensions(in: folder, library: library, into: profile, application: application)
            let text = summary(plan, state: application.state, profile: profile) + signInSentence(signInOutcome, passwordOutcome)
                + chromiumSignInsSentence(arcRead.cookiesInChromium)
                + extensionsSentence(findings)
            // Review… shows the summary again with this button, so the button it carries leaves Review… out.
            let review = reviewAction(findings, in: window, summary: text,
                                      keeping: [ArcMoveCheckIn.action(counts: plan.counts, summary: text, in: window)])
            let checkIn = ArcMoveCheckIn.action(counts: plan.counts, summary: text, review: review, in: window)
            lastSummaryCard = (text, summaryCard(text, title: summaryTitle, counts: plan.counts, signIns: signInOutcome,
                                                 passwords: passwordOutcome))
            showWithUndo(text, also: [review, checkIn].compactMap(\.self), in: window)
            return .imported(plan.counts)
        } catch {
            application.report(error, in: window)
            return .failed(BrowserApplication.describe(error))
        }
    }

    /// Offers `undo` and `signIns` for the next 30 seconds, then drops the sign-ins and passwords it holds.
    private static func startUndo(_ undo: ArcSidebarImport.Undo, signIns: SignInUndo) {
        lastUndo = undo
        lastSignInUndo = signIns
        let ends = Date(timeIntervalSinceNow: undoSeconds)
        undoEnds = ends
        guard !signIns.isEmpty else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(undoSeconds + 1))
            if undoEnds == ends { lastSignInUndo = SignInUndo() }
        }
    }

    /// Sets the sign-ins and adds the passwords `read` holds, after the sidebar is in, so the profiles it made are
    /// there to receive them.
    private static func addSignInsAndPasswords(_ read: ArcRead, into profile: ProfileID, application: BrowserApplication) async
        -> (SignInOutcome, PasswordOutcome, SignInUndo) {
        var (signIns, undo) = await addSignIns(read.cookies, into: profile, application: application)
        lastSignInOutcome = signIns
        let passwords = await addPasswords(read.passwords, into: profile, application: application, undo: &undo)
        return (signIns, passwords, undo)
    }

    /// " " and the summary's sentences on sign-ins and passwords, or nothing when Arc had neither.
    private static func signInSentence(_ signIns: SignInOutcome, _ passwords: PasswordOutcome) -> String {
        signInAndPasswordSummary(signIns, passwords).map { " " + $0 } ?? ""
    }

    /// Shows `text` with Undo for what is left of its 30 seconds, or `atLeast` seconds when that is longer, and
    /// the `also` buttons beside it. A choice hides the whole notice, so a notice shown while Undo lasts keeps offering it until
    /// then. The import's summary is drawn as its card, with the `also` buttons under Details. False when Undo has ended.
    @discardableResult
    static func showWithUndo(_ text: String, style: NoticeView.Style = .info, also: [NoticeView.Action] = [],
                             atLeast: TimeInterval = 0, in window: BrowserWindowController) -> Bool {
        guard let undo = lastUndo, let undoEnds, undoEnds.timeIntervalSinceNow > 0.5 else { return false }
        let signIns = lastSignInUndo
        let action = NoticeView.Action(title: "Undo") { [weak window] in
            guard let window else { return }
            Task { await self.undo(undo, signIns: signIns, in: window) }
        }
        let remaining = max(undoEnds.timeIntervalSinceNow, atLeast)
        if let summary = lastSummaryCard, summary.text == text {
            window.sidebar.noticeView.show(card: summary.card, text: text, duration: remaining, choices: [action], folded: also)
        } else if !also.isEmpty {
            window.sidebar.noticeView.show(text, style: style, duration: remaining, choices: [action] + also)
        } else {
            window.sidebar.showNotice(text, style: style, duration: remaining, action: action)
        }
        return true
    }

    /// Takes back everything one import added: first the sign-ins and passwords it added, while their profiles are
    /// still there, then the rest in one change. Visited sites stay.
    static func undo(_ undo: ArcSidebarImport.Undo, signIns: SignInUndo = SignInUndo(),
                     in window: BrowserWindowController) async {
        let application = window.application
        let passwordsRemoved = await removeSignIns(signIns, application: application)
        do {
            try application.tryPerform(undo.commands(for: application.state), in: window)
            lastUndo = nil
            undoEnds = nil
            lastSummaryCard = nil
            lastSignInUndo = SignInUndo()
            window.show(space: application.state.spaces[undo.selectedSpaceID] != nil ? undo.selectedSpaceID : application.state.selectedSpaceID)
            let passwords = passwordsRemoved ? ""
                : " Loon couldn’t remove the passwords it brought; delete them in Settings > Passwords."
            window.sidebar.showNotice("Removed what Loon brought over from Arc. Visited sites stay; History > Clear Browsing Data… clears them with Site suggestions ticked."
                                      + passwords, style: .info)
        } catch {
            application.report(error, in: window)
        }
    }

    private static func read(_ folder: URL) async throws(ArcSidebarImport.Rejection) -> ArcSidebarImport.Library {
        let scratch = FileManager.default.temporaryDirectory
        let result = await Task.detached(priority: .userInitiated) { () -> Result<ArcSidebarImport.Library, ArcSidebarImport.Rejection> in
            Result { () throws(ArcSidebarImport.Rejection) in try ArcSidebarImport.read(folder: folder, scratch: scratch) }
        }.value
        return try result.get()
    }

    /// Gives spaces an earlier build brought over without Arc's symbol icon that icon, once per library. Arc's sidebar
    /// is the only record of it, so this reads that one file with no click. Nothing is said when it cannot be read:
    /// the next launch tries again.
    static func fillInSpaceIcons(in application: BrowserApplication) {
        guard let folder = application.arcDirectory, (try? application.store.awaitsArcSpaceIcons()) == true else { return }
        Task { [weak application] in
            let sidebar = await Task.detached(priority: .utility) { try? ArcSidebarImport.readSidebar(folder: folder) }.value
            guard let sidebar, let application, (try? application.store.giveArcSpacesTheirIcons(from: sidebar)) != nil else { return }
            application.refreshWindows()
        }
    }

    /// An Open panel on Arc's folder, as a sheet on `window`: choosing it there gives Loon macOS's leave to read it.
    static func chooseFolder(_ folder: URL, application: BrowserApplication, sheetOn window: NSWindow?) async -> URL? {
        if let chooseArcFolderOverride { return chooseArcFolderOverride() }
        guard !application.isHidden, let nsWindow = window, nsWindow.isVisible else { return nil }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.title = "Import from Arc"
        panel.message = "macOS asks you to choose Arc’s folder before Loon can read it. Choose “Arc” and click Import."
        panel.prompt = "Import"
        return await withCheckedContinuation { continuation in
            panel.beginSheetModal(for: nsWindow) { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
        }
    }

    /// The plan `make` gives for `state` with the untouched starter items of `removal` taken away first, as one batch
    /// with the plan's own commands, and given back by its Undo. A plan that brings nothing takes nothing away.
    nonisolated static func starterSetAside(_ removal: StarterSet.Removal?, then state: BrowserState,
                                            _ make: (BrowserState) throws(CoreError) -> ArcSidebarImport.Plan) throws(CoreError)
        -> ArcSidebarImport.Plan {
        guard let removal else { return try make(state) }
        var plan = try make(state.applying(removal.commands, now: Date()).0)
        guard !plan.commands.isEmpty else { return try make(state) }
        plan.commands = removal.commands + plan.commands
        plan.undo.starterSet = removal
        plan.undo.selectedSpaceID = state.selectedSpaceID
        return plan
    }

    /// New spaces take the next accents in turn, as File > New Space does, unless Arc's theme gives one.
    private static func spaceSettings() -> @Sendable (Int) -> SpaceSettings {
        let presets = (0..<Theme.accentPresets.count).map(Theme.newSpaceSettings(at:))
        return { position in presets[position % presets.count] }
    }

    /// Icons for imported spaces Arc gave no icon Loon can match, in turn, so none is drawn as its name's first letter.
    private static func spaceIcons() -> @Sendable (Int) -> String? {
        let symbols = importedSpaceSymbols
        return { position in symbols[position % symbols.count] }
    }

    static let importedSpaceSymbols = ["briefcase", "star", "leaf", "book", "heart", "paintpalette", "globe",
                                       "cup.and.saucer", "music.note", "hammer"]

    private static func refuse(_ text: String, in window: BrowserWindowController) -> FolderOutcome {
        window.sidebar.showNotice(text, style: .refusal, duration: 10)
        return .refused(text)
    }

    static func describe(_ rejection: ArcSidebarImport.Rejection) -> String {
        switch rejection {
        case .noSidebar: "Arc’s sidebar file isn’t on this Mac, so there’s nothing to bring over. Nothing was imported."
        case .accessDenied: "macOS didn’t let Loon read Arc’s folder. Nothing was imported."
        case .notReadable: savingText
        case .notASidebar: "Arc’s sidebar file isn’t in a form Loon knows. Nothing was imported."
        case .tooLarge: "Arc’s sidebar file is larger than 32 MB, far larger than any sidebar. Nothing was imported."
        case .tooManyItems: "Arc’s sidebar holds more than \(ArcSidebarImport.maximumItems.formatted()) items. Nothing was imported."
        }
    }

    // MARK: Summary

    /// The summary as a card: `title`, a line on sign-ins and passwords, the counts as chips and, under Details, every sentence after
    /// the first. `text` is the whole summary, which the card stands for.
    static func summaryCard(_ text: String, title: String, counts c: ArcSidebarImport.Counts?,
                            signIns: SignInOutcome?, passwords: PasswordOutcome? = nil) -> NoticeView.Card {
        var chips: [String] = []
        if let c {
            let tabs = c.pinnedTabs + c.todayTabs
            if c.profiles > 0 { chips.append(count(c.profiles, "profile", "profiles")) }
            if c.spaces > 0 { chips.append(count(c.spaces, "space", "spaces")) }
            if c.favorites > 0 { chips.append(count(c.favorites, "favorite", "favorites")) }
            if tabs > 0 { chips.append(count(tabs, "tab", "tabs")) }
            if c.folders > 0 { chips.append(count(c.folders, "folder", "folders")) }
            if c.archived > 0 { chips.append(count(c.archived, "archived", "archived")) }
        }
        var message: String?
        func sites(_ n: Int) -> String { n == 1 ? "1 site" : "\(n.formatted()) sites" }
        var came: [String] = []
        if case .imported(let added, _, _, _) = signIns, !added.isEmpty { came.append("Sign-ins for \(sites(added.count))") }
        if case .imported(let added, _, _, _, _, _, _) = passwords, !added.isEmpty {
            came.append("\(came.isEmpty ? "Passwords" : "passwords") for \(sites(added.count))")
        }
        if !came.isEmpty {
            message = came.joined(separator: " and ") + " came too."
        } else if c == nil {
            message = "Everything in Arc’s sidebar is already in Loon."
        } else if chips.isEmpty {
            message = "Arc’s visited sites came over."
        }
        // The first sentence is the counts the chips show, or the line the message gives.
        let rest = text.range(of: ". ").map { String(text[$0.upperBound...]) }?.trimmingCharacters(in: .whitespaces)
        return NoticeView.Card(mark: .done, title: title, message: message, chips: chips,
                               details: rest?.isEmpty == false ? rest : nil)
    }

    /// "Brought over 3 spaces, 3 favorites, 11 tabs and 6 folders, and 3 archived tabs from Arc.", then what was
    /// skipped and why.
    static func summary(_ plan: ArcSidebarImport.Plan, state: BrowserState, profile: ProfileID) -> String {
        let c = plan.counts
        var text = counts(c)
        if c.olderArchived > 0 { text += " Only the newest \(ArcSidebarImport.maximumArchiveEntries.formatted()) archived tabs came over." }
        if let space = state.spaces[ArcImport.spaceID(in: profile)] {
            text += " The “\(space.name)” space from an earlier export-file import is still there; delete it if you don’t need it."
        }
        return text
    }

    /// The summary's sentences of counts: what came over, what was already in Loon and what was skipped, as in
    /// "Brought over 3 spaces, 3 favorites, 11 tabs and 6 folders, and 3 archived tabs from Arc. Skipped 1 easel.".
    /// Numbers and kinds alone, never a name or an address, which is why the "How Did It Go?" message may carry them.
    static func counts(_ c: ArcSidebarImport.Counts) -> String {
        let tabs = c.pinnedTabs + c.todayTabs
        var parts: [String] = []
        if c.profiles > 0 { parts.append(count(c.profiles, "profile", "profiles")) }
        if c.spaces > 0 { parts.append(count(c.spaces, "space", "spaces")) }
        if c.favorites > 0 { parts.append(count(c.favorites, "favorite", "favorites")) }
        if tabs + c.folders > 0 {
            parts.append(c.folders == 0 ? count(tabs, "tab", "tabs")
                         : tabs == 0 ? count(c.folders, "folder", "folders")
                         : "\(count(tabs, "tab", "tabs")) and \(count(c.folders, "folder", "folders"))")
        }
        if c.archived > 0 { parts.append(count(c.archived, "archived tab", "archived tabs")) }
        var text = parts.isEmpty ? "Brought over Arc’s visited sites."
            : "Brought over \(ListFormatter.localizedString(byJoining: parts)) from Arc."
        if c.alreadyImported > 0 { text += " \(count(c.alreadyImported, "item was", "items were")) already in Loon." }
        var skipped: [String] = []
        if c.notWebPages > 0 { skipped.append(count(c.notWebPages, "address that isn’t a web page", "addresses that aren’t web pages")) }
        let easels = c.skippedKinds["easel", default: 0]
        if easels > 0 { skipped.append(count(easels, "easel", "easels")) }
        let other = c.skippedKinds.filter { $0.key != "easel" }.values.reduce(0, +)
        if other > 0 { skipped.append(count(other, "item Loon has no place for", "items Loon has no place for")) }
        if c.skippedProfiles > 0 { skipped.append(count(c.skippedProfiles, "profile Loon is still removing", "profiles Loon is still removing")) }
        if !skipped.isEmpty { text += " Skipped \(ListFormatter.localizedString(byJoining: skipped))." }
        return text
    }

    private static func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n.formatted()) \(n == 1 ? one : many)" }
}
