// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CryptoKit
import LoonCore

/// A ready-made Boost that ships inside Loon as a `.loonboost` file in the app's `Boosts` folder. It stays out of
/// the library, and so off, until someone turns it on; then it joins the library under `id`, the same id every
/// time, so it is never added twice and the list knows it is in use.
struct BoostPreset: Equatable {
    let file: String
    let shared: SharedBoost
    let id: UUID

    /// The presets in `folder`, in file name order. They are Loon's own, so their look may name Loon's fonts,
    /// which a shared Boost may not; a file that fails the other looks-only checks is left out.
    static func load(from folder: URL?) -> [BoostPreset] {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return [] }
        return files.filter { $0.pathExtension == SharedBoost.fileExtension }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url), let shared = try? SharedBoost(data: data, fonts: .loons) else { return nil }
                let name = url.deletingPathExtension().lastPathComponent
                return BoostPreset(file: name, shared: shared, id: id(for: name))
            }
    }

    /// A fixed id from the preset's file name: the first 16 bytes of its SHA-256, marked as a name-based UUID.
    static func id(for file: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("io.github.picturesuo.loon.boost-preset.\(file)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

extension BrowserApplication {
    /// The ready-made Boosts, which Settings and the site controls offer.
    var presets: [BoostPreset] { boostLibrary.boostPresets }

    /// The ready-made Boosts not in the library: the ones Settings lists as off, and site controls offer.
    var presetsToOffer: [BoostPreset] {
        let kept = Set(boostLibrary.state.boosts.map(\.id))
        return presets.filter { !kept.contains($0.id) }
    }

    /// Turns `preset` on: adds it to the library on, or switches its copy there back on.
    @discardableResult
    func turnOn(_ preset: BoostPreset, in window: BrowserWindowController?) -> Bool {
        let library = boostLibrary
        if library.state.boosts.contains(where: { $0.id == preset.id }) {
            return library.perform([.switchBoost(preset.id, enabled: true)], in: window, refresh: false) != nil
        }
        return library.perform([.addBoost(preset.shared.boost(id: preset.id, source: .preset))], in: window, refresh: false) != nil
    }
}
