// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The picture files of easels: `Profiles/<profile>/Easels/<easel>/<item>.png` in the data directory, so a
/// deleted profile's folder takes them with it. The library names the items; these files only hold their pixels.
/// Every picture is decoded and written again as a PNG, so bytes a person pasted or dropped are never kept as
/// they came.
@MainActor
struct EaselStorage {
    /// The longest side a stored picture keeps; larger ones are scaled down when they are added.
    static let maximumPixelSide: CGFloat = 2560

    let profilesDirectory: URL

    /// Where an easel's pictures are, by name only; every read, write and removal goes through `managedFolder`.
    func folder(profile: ProfileID, easel: NodeID) -> URL {
        profilesDirectory.appending(path: "\(profile.rawValue.uuidString)/Easels/\(easel.rawValue.uuidString)",
                                    directoryHint: .isDirectory)
    }

    /// Writes a picture for an item about to be added. Returns false when the image has no pixels or the file
    /// could not be written; nothing is left behind then.
    func write(_ png: Data, profile: ProfileID, easel: NodeID, item: EaselItemID) -> Bool {
        guard let folder = managedFolder(profile: profile, easel: easel, creating: true) else { return false }
        // An atomic write leaves the target as it was when it fails, so there is nothing of ours to remove.
        return (try? png.write(to: folder.appending(path: EaselItem.fileName(for: item), directoryHint: .notDirectory),
                               options: .atomic)) != nil
    }

    func image(profile: ProfileID, easel: NodeID, item: EaselItemID) -> NSImage? {
        guard let folder = managedFolder(profile: profile, easel: easel, creating: false) else { return nil }
        let file = folder.appending(path: EaselItem.fileName(for: item), directoryHint: .notDirectory)
        guard Self.isRegularFile(file) else { return nil }
        return NSImage(contentsOf: file)
    }

    /// Deletes what a command removed: an item's file, or a whole easel's pictures and then its folder.
    func remove(_ files: Set<EaselFiles>) {
        for entry in files {
            guard let folder = managedFolder(profile: entry.profileID, easel: entry.easelID, creating: false) else { continue }
            if let item = entry.itemID {
                Self.removePicture(folder.appending(path: EaselItem.fileName(for: item), directoryHint: .notDirectory))
            } else {
                Self.removePictures(in: folder) { _ in true }
            }
        }
    }

    /// Removes pictures the library no longer names: those of an easel gone from its profile (a crash between
    /// the commit and the deletion), and those in a present easel's folder that are not one of its items (an item
    /// whose adding failed after its file was written). A folder left empty goes too. Run at launch. The folders of
    /// `setAside` profiles, which only a library set aside after it failed to open names, are left as they are, and so
    /// are `setAsidePictures`, the pictures present when it was set aside (`<profile>/Easels/<easel>/<item>.png`).
    func sweep(keeping state: BrowserState, setAside: Set<ProfileID> = [], setAsidePictures: Set<String> = []) {
        let manager = FileManager.default
        var wanted: [ProfileID: [NodeID: Set<String>]] = [:]
        for node in state.nodes.values where node.kind == .easel {
            guard let profile = state.profileID(of: node.container) else { continue }
            wanted[profile, default: [:]][node.id] = []
        }
        for item in state.easelItems.values {
            guard let name = item.fileName, let profile = state.profileID(ofNode: item.easelID) else { continue }
            wanted[profile, default: [:]][item.easelID, default: []].insert(name)
        }
        guard Self.isRealDirectory(profilesDirectory),
              let profiles = try? manager.contentsOfDirectory(at: profilesDirectory, includingPropertiesForKeys: nil) else { return }
        for profileFolder in profiles {
            guard let profile = UUID(uuidString: profileFolder.lastPathComponent).map(ProfileID.init),
                  !setAside.contains(profile) else { continue }
            let easelsFolder = profileFolder.appending(path: "Easels", directoryHint: .isDirectory)
            guard Self.isRealDirectory(profileFolder), Self.isRealDirectory(easelsFolder),
                  let easels = try? manager.contentsOfDirectory(at: easelsFolder, includingPropertiesForKeys: nil) else { continue }
            let present = wanted[profile] ?? [:]
            for easelFolder in easels {
                guard let easel = UUID(uuidString: easelFolder.lastPathComponent).map(NodeID.init),
                      Self.isRealDirectory(easelFolder) else { continue }
                let names = present[easel] ?? []
                let path = "\(profileFolder.lastPathComponent)/Easels/\(easelFolder.lastPathComponent)/"
                Self.removePictures(in: easelFolder) { !names.contains($0) && !setAsidePictures.contains(path + $0) }
            }
        }
    }

    /// The easel's folder, when it and every folder above it, the profiles folder included, is a real directory,
    /// not a link: pictures are only ever read, written or removed inside managed folders. With `creating`, missing
    /// ones are made (the profiles folder with the folders above it).
    private func managedFolder(profile: ProfileID, easel: NodeID, creating: Bool) -> URL? {
        let manager = FileManager.default
        if creating, (try? manager.attributesOfItem(atPath: profilesDirectory.path(percentEncoded: false))) == nil {
            try? manager.createDirectory(at: profilesDirectory, withIntermediateDirectories: true)
        }
        guard Self.isRealDirectory(profilesDirectory) else { return nil }
        var url = profilesDirectory
        for component in [profile.rawValue.uuidString, "Easels", easel.rawValue.uuidString] {
            url = url.appending(path: component, directoryHint: .isDirectory)
            if Self.isRealDirectory(url) { continue }
            guard creating, (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))) == nil,
                  (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)) != nil
            else { return nil }
        }
        return url
    }

    nonisolated static func isRealDirectory(_ url: URL) -> Bool {
        // attributesOfItem does not follow a final link, so a link to a folder reads as a link, but only without
        // a trailing slash: a folder URL's path ends in one, and with it the link is followed.
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeDirectory
    }

    /// Whether `name` is one an item's picture is saved under: its id and `.png`.
    nonisolated static func isPictureName(_ name: String) -> Bool {
        name.hasSuffix(".png") && UUID(uuidString: String(name.dropLast(4))) != nil
    }

    /// A regular file, not a link to one.
    private static func isRegularFile(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.type] as? FileAttributeType) == .typeRegular
    }

    private static func removePicture(_ url: URL) {
        if isRegularFile(url) { try? FileManager.default.removeItem(at: url) }
    }

    /// Removes the item pictures in `folder` whose names `unwanted` accepts, and the folder when that leaves it
    /// empty. Anything else in it is left alone.
    private static func removePictures(in folder: URL, where unwanted: (String) -> Bool) {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) else { return }
        for name in entries where isPictureName(name) && unwanted(name) {
            removePicture(folder.appending(path: name, directoryHint: .notDirectory))
        }
        if (try? manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false)))?.isEmpty == true {
            try? manager.removeItem(at: folder)
        }
    }

    /// A PNG of `image` with its longest side at most `maximumPixelSide` pixels, or nil when it has no pixels.
    static func png(of image: NSImage) -> Data? {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let source = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        return png(of: source)
    }

    static func png(of source: CGImage) -> Data? {
        let width = CGFloat(source.width), height = CGFloat(source.height)
        guard width >= 1, height >= 1 else { return nil }
        let scale = min(1, maximumPixelSide / max(width, height))
        let size = NSSize(width: max(1, (width * scale).rounded()), height: max(1, (height * scale).rounded()))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        context.imageInterpolation = .high
        context.cgContext.draw(source, in: CGRect(origin: .zero, size: size))
        context.flushGraphics()
        return rep.representation(using: .png, properties: [:])
    }

    private static let imageFileOptions: [NSPasteboard.ReadingOptionKey: Any] = [
        .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: NSImage.imageTypes,
    ]

    /// Whether a pasteboard offers what `image(from:)` reads, without reading it: for a drag still under way.
    static func offersImage(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: imageFileOptions)
            || (!pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
                && NSImage.canInit(with: pasteboard))
    }

    /// The picture a pasteboard holds: image data, or an image file dragged from Finder. Nil when it holds none.
    static func image(from pasteboard: NSPasteboard) -> NSImage? {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: imageFileOptions) as? [URL],
           let image = urls.lazy.compactMap(NSImage.init(contentsOf:)).first(where: { $0.isValid }) {
            return image
        }
        // Finder puts a file's icon beside its address; a file that is not a picture adds nothing, not its icon.
        guard !pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]),
              NSImage.canInit(with: pasteboard), let image = NSImage(pasteboard: pasteboard), image.isValid else { return nil }
        return image
    }
}
