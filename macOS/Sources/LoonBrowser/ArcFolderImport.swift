// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// File > Import from Arc, the launcher's Import from Arc and the sidebar's one-time offer: one click brings Arc's
/// profiles, spaces, favorites, pinned tabs, folders, Today tabs, split views, archived tabs, visited sites and, after
/// one macOS Keychain prompt, sign-ins over from Arc's own folder, with no preview, then says what came over and offers
/// Undo for 30 seconds. Reading and planning run off the main thread; only the commit blocks it. See docs/import.md.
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

    static let offerText = "Bring over your Arc spaces, tabs and favorites"
    static let savingText = "Arc is saving its sidebar; try again in a moment."
    /// How long the summary offers Undo.
    static let undoSeconds: TimeInterval = 30

    private static var isImporting = false
    /// The last outcome of a click, for tests and receipts, and the Undo it offers while `undoEnds` has not passed.
    private(set) static var lastFolderOutcome: FolderOutcome?
    private(set) static var lastUndo: ArcSidebarImport.Undo?
    /// When the last import's Undo stops being offered.
    private(set) static var undoEnds: Date?
    /// The cookies the last import set, which its Undo removes first; dropped once Undo ends, so no sign-in is held
    /// past it.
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
        lastUndo = nil
        undoEnds = nil
        lastExtensionFindings = nil
        lastSignInUndo = SignInUndo()
        lastSignInOutcome = nil
    }

    /// Shows the offer in `window` once per library: only while Arc's sidebar file is there and the library has
    /// neither brought Arc over nor turned the offer down.
    static func offerIfNeeded(in window: BrowserWindowController) {
        let application = window.application
        guard let folder = application.arcDirectory, !application.store.answeredArcOffer,
              !application.windows.contains(where: { $0 !== window && $0.sidebar.noticeView.text == offerText }),
              FileManager.default.fileExists(atPath: folder.appending(path: ArcSidebarImport.sidebarFile).path(percentEncoded: false))
        else { return }
        window.sidebar.noticeView.show(offerText, style: .info, choices: [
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

    /// Reads Arc's folder, brings everything new over into the window's profile in one change, shows the first
    /// imported space and the summary with Undo.
    @discardableResult
    static func bringOver(in window: BrowserWindowController) async -> FolderOutcome {
        guard !isImporting else { return .busy }
        isImporting = true
        defer { isImporting = false }
        // A new import's notice takes the place of the last one's, Undo included.
        lastUndo = nil
        undoEnds = nil
        lastSignInUndo = SignInUndo()
        let outcome = await run(in: window)
        lastFolderOutcome = outcome
        return outcome
    }

    private static func run(in window: BrowserWindowController) async -> FolderOutcome {
        let application = window.application
        guard var folder = application.arcDirectory else {
            return refuse("Loon can’t find Arc’s folder on this Mac. If you saved Arc’s export file, choose File > Import Arc Export File…",
                          in: window)
        }
        let library: ArcSidebarImport.Library
        do {
            library = try await read(folder)
        } catch .notReadable {
            // Arc rewrites the whole file when it saves; a moment later it is complete again.
            try? await Task.sleep(for: savingRetryDelay)
            do { library = try await read(folder) } catch { return refuse(describe(error), in: window) }
        } catch .accessDenied {
            guard let chosen = await chooseFolder(folder, in: window) else {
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
        let (signIns, signInsInChromium) = await readSignIns(Set(library.profiles), into: profile, folder: folder,
                                                             application: application)
        let settings = spaceSettings()
        let reserved = application.store.pendingProfileRemovals
        let snapshot = application.state
        let read = library
        let planned = await Task.detached(priority: .userInitiated) { () -> ArcSidebarImport.Plan? in
            try? ArcSidebarImport.plan(read, into: profile, state: snapshot, reservedProfiles: reserved, spaceSettings: settings)
        }.value
        do {
            var plan: ArcSidebarImport.Plan
            if let planned, application.state == snapshot {
                plan = planned
            } else {
                // The library changed while the plan was made: plan again against it as it is now.
                plan = try ArcSidebarImport.plan(library, into: profile, state: application.state,
                                                 reservedProfiles: application.store.pendingProfileRemovals,
                                                 spaceSettings: spaceSettings())
            }
            guard !plan.commands.isEmpty else {
                if !plan.siteVisits.isEmpty { try application.tryPerformArcImport(plan) }
                let (signInOutcome, signInUndo) = await addSignIns(signIns, into: profile, application: application)
                lastSignInOutcome = signInOutcome
                if !signInUndo.isEmpty {
                    // Only sign-ins came over: Undo removes them and changes nothing else.
                    startUndo(ArcSidebarImport.Undo(selectedSpaceID: application.state.selectedSpaceID), signIns: signInUndo)
                }
                let findings = await findExtensions(in: folder, library: library, into: profile, application: application)
                let text = "Everything in Arc’s sidebar is already in Loon." + signInSentence(signInOutcome)
                    + chromiumSignInsSentence(signInsInChromium) + extensionsSentence(findings)
                let review = reviewAction(findings, in: window, summary: signInUndo.isEmpty ? nil : text)
                if !signInUndo.isEmpty {
                    showWithUndo(text, also: review, in: window)
                } else if let review {
                    window.sidebar.noticeView.show(text, style: .info, duration: undoSeconds, choices: [review])
                } else {
                    window.sidebar.showNotice(text, style: .info)
                }
                return .nothingNew
            }
            try application.tryPerformArcImport(plan)
            // Sign-ins are set after the sidebar is in, so the profiles it made are there to receive them.
            let (signInOutcome, signInUndo) = await addSignIns(signIns, into: profile, application: application)
            lastSignInOutcome = signInOutcome
            application.fetchIconsOfAddedRows(in: window.context)
            if let first = plan.firstSpaceID { window.show(space: first) }
            startUndo(plan.undo, signIns: signInUndo)
            // Extensions are read after the sidebar is in, so the profiles it made are there to receive them.
            let findings = await findExtensions(in: folder, library: library, into: profile, application: application)
            let text = summary(plan, state: application.state, profile: profile) + signInSentence(signInOutcome)
                + chromiumSignInsSentence(signInsInChromium)
                + extensionsSentence(findings)
            if let review = reviewAction(findings, in: window, summary: text) {
                showWithUndo(text, also: review, in: window)
            } else {
                showWithUndo(text, in: window)
            }
            return .imported(plan.counts)
        } catch {
            application.report(error, in: window)
            return .failed(BrowserApplication.describe(error))
        }
    }

    /// Offers `undo` and `signIns` for the next 30 seconds, then drops the sign-ins it holds.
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

    /// " " and the summary's sentence on sign-ins, or nothing when Arc had none.
    private static func signInSentence(_ outcome: SignInOutcome) -> String {
        signInSummary(outcome).map { " " + $0 } ?? ""
    }

    /// Shows `text` with Undo for what is left of its 30 seconds, or `atLeast` seconds when that is longer, and
    /// `also` beside it. A choice hides the whole notice, so a notice shown while Undo lasts keeps offering it until
    /// then. False when Undo has ended.
    @discardableResult
    static func showWithUndo(_ text: String, style: NoticeView.Style = .info, also: NoticeView.Action? = nil,
                             atLeast: TimeInterval = 0, in window: BrowserWindowController) -> Bool {
        guard let undo = lastUndo, let undoEnds, undoEnds.timeIntervalSinceNow > 0.5 else { return false }
        let signIns = lastSignInUndo
        let action = NoticeView.Action(title: "Undo") { [weak window] in
            guard let window else { return }
            Task { await self.undo(undo, signIns: signIns, in: window) }
        }
        let remaining = max(undoEnds.timeIntervalSinceNow, atLeast)
        if let also {
            window.sidebar.noticeView.show(text, style: style, duration: remaining, choices: [action, also])
        } else {
            window.sidebar.showNotice(text, style: style, duration: remaining, action: action)
        }
        return true
    }

    /// Takes back everything one import added: first the sign-ins it set, while their profiles are still there, then
    /// the rest in one change. Visited sites stay.
    static func undo(_ undo: ArcSidebarImport.Undo, signIns: SignInUndo = SignInUndo(),
                     in window: BrowserWindowController) async {
        let application = window.application
        await removeSignIns(signIns, application: application)
        do {
            try application.tryPerform(undo.commands(for: application.state))
            lastUndo = nil
            undoEnds = nil
            lastSignInUndo = SignInUndo()
            window.show(space: application.state.spaces[undo.selectedSpaceID] != nil ? undo.selectedSpaceID : application.state.selectedSpaceID)
            window.sidebar.showNotice("Removed what Loon brought over from Arc. Visited sites stay; History > Clear Site Suggestions clears them.",
                                      style: .info)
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

    /// An Open panel on Arc's folder: choosing it there gives Loon macOS's leave to read it.
    private static func chooseFolder(_ folder: URL, in window: BrowserWindowController) async -> URL? {
        if let chooseArcFolderOverride { return chooseArcFolderOverride() }
        guard !window.application.isHidden, let nsWindow = window.window, nsWindow.isVisible else { return nil }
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

    /// New spaces take the next accents in turn, as File > New Space does, unless Arc's theme gives one.
    private static func spaceSettings() -> @Sendable (Int) -> SpaceSettings {
        let presets = Theme.accentPresets
        return { position in
            var settings = SpaceSettings()
            let accent = presets[position % presets.count]
            settings.accent = accent
            settings.tint = RGBAColor(red: accent.red, green: accent.green, blue: accent.blue, alpha: 0)
            return settings
        }
    }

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

    /// "Brought over 3 spaces, 3 favorites, 11 tabs and 6 folders, and 3 archived tabs from Arc.", then what was
    /// skipped and why.
    static func summary(_ plan: ArcSidebarImport.Plan, state: BrowserState, profile: ProfileID) -> String {
        let c = plan.counts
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
        if easels > 0 { text += " Save easels in Arc with Library > Easels > Export All Easels." }
        if c.olderArchived > 0 { text += " Only the newest \(ArcSidebarImport.maximumArchiveEntries.formatted()) archived tabs came over." }
        if let space = state.spaces[ArcImport.spaceID(in: profile)] {
            text += " The “\(space.name)” space from an earlier export-file import is still there; delete it if you don’t need it."
        }
        return text
    }

    private static func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n.formatted()) \(n == 1 ? one : many)" }
}
