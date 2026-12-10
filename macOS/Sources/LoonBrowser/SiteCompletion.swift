// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// Completes a visited site inline in a text field while it is edited: typing "you" makes the field read
/// "youtube.com" with "tube.com" selected, so typing on replaces it and Backspace removes it. The address
/// field and the launcher (also as the split picker) each own one. Nothing is fetched; the site comes from
/// the profile's site memory in the store (`SiteMemory`).
@MainActor
final class InlineSiteCompletion {
    /// The profile the field belongs to now.
    var profile: () -> ProfileID? = { nil }
    /// The visited site the typed text is the start of, in `profile`.
    var lookup: (String, ProfileID) -> SiteCompletion? = { _, _ in nil }
    /// Whether `profile` still remembers a site (`SiteVisit.site`).
    var remembers: (String, ProfileID) -> Bool = { _, _ in false }
    /// What the person typed, without the completed part.
    private(set) var typed = ""
    /// The completion the field shows, or showed before the person moved past it.
    private(set) var completion: SiteCompletion?
    /// The profile `completion` was found in: it stands only while the field still belongs to that profile,
    /// even when the field's next profile remembers the same site and would rank another first.
    private var owner: ProfileID?
    /// Set by a deletion key that will change the text, so the edit it makes completes nothing.
    private var deleting = false

    func reset(typed text: String = "") {
        typed = text
        completion = nil
        owner = nil
        deleting = false
    }

    /// Offered each key command of the field editor before it acts. A deletion is noted only when it will
    /// change the text: one that changes nothing sends no text change to consume the note, and the next
    /// letter typed would wrongly complete nothing.
    func noteCommand(_ selector: Selector, in editor: NSTextView) {
        let name = NSStringFromSelector(selector)
        guard name.hasPrefix("delete") else { return }
        let selection = editor.selectedRange(), length = (editor.string as NSString).length
        let backward = name.contains("Backward") || name.contains("Beginning")
        deleting = selection.length > 0 || (backward ? selection.location > 0 : selection.location < length)
    }

    /// Call after each edit of the field. Remembers the typed text and, when the edit typed at the end of
    /// the text and did not delete, adds the completion after it, selected.
    func textDidChange(in field: NSTextField) {
        let wasDeleting = deleting
        deleting = false
        completion = nil
        owner = nil
        guard let editor = field.currentEditor() as? NSTextView else {
            typed = field.stringValue
            return
        }
        let text = editor.string
        typed = text
        let length = (text as NSString).length
        let selection = editor.selectedRange()
        guard !wasDeleting, !editor.hasMarkedText(), selection.length == 0, selection.location == length,
              let profile = profile(), let found = lookup(text, profile) else { return }
        completion = found
        owner = profile
        guard !found.suffix.isEmpty else { return }
        // A programmatic replacement sends no text change, so this edit is not taken for typing.
        editor.replaceCharacters(in: NSRange(location: length, length: 0), with: found.suffix)
        editor.setSelectedRange(NSRange(location: length, length: (found.suffix as NSString).length))
    }

    /// Whether the field still reads the completion (in any capitals), whether or not its site still stands.
    /// ⌘↩ asks here: what was typed is searched even when the shown site was forgotten meanwhile.
    func shows(_ text: String) -> Bool {
        guard let completion else { return false }
        return text.lowercased() == completion.text.lowercased()
    }

    /// The completed site while the field still reads its completion, belongs to the profile it was found in
    /// and that profile still remembers the site; nil once the text changed some other way, the site was
    /// forgotten (cleared, or pushed out by newer sites) or the field now belongs to another profile. A site
    /// that merely stopped ranking first stays, so what the person sees is what Return opens. Every way of
    /// opening the site asks here.
    func site(for text: String) -> SiteCompletion? {
        guard let completion, let owner, shows(text), profile() == owner,
              remembers(completion.site.site, owner) else { return nil }
        return completion
    }

    /// Takes back a completion `site(for:)` no longer stands behind, leaving the field reading what was
    /// typed with the caret at its end. True when the field changed.
    @discardableResult
    func revalidate(in field: NSTextField) -> Bool {
        guard let completion else { return false }
        let shown = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
        guard site(for: shown) == nil else { return false }
        self.completion = nil
        owner = nil
        guard shown.lowercased() == completion.text.lowercased() else { return false }
        if let editor = field.currentEditor() as? NSTextView {
            // A programmatic replacement sends no text change, as when the completion was added.
            editor.replaceCharacters(in: NSRange(location: 0, length: (editor.string as NSString).length), with: typed)
            editor.setSelectedRange(NSRange(location: (typed as NSString).length, length: 0))
        } else {
            field.stringValue = typed
        }
        return true
    }
}
