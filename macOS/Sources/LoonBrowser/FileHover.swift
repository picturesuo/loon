// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ImageIO
import QuickLookThumbnailing

/// A new file's picture on its way into the File Library: a screenshot's or a finished download's. It rises over the
/// strip's File Library button, stays its `duration`, then shrinks into the button. The file is already listed; only
/// the button's dot waits for it. It comes up unasked where the pointer may be about to click, so it takes no click
/// and no keyboard, and it goes in at once when the pointer comes onto it.
@MainActor
final class FileHover: NSImageView {
    nonisolated static let side: CGFloat = 120
    /// A file type's icon, for a download that has no picture of its own.
    static let iconSide: CGFloat = 72
    static let aboveButton: CGFloat = 8
    /// How much higher than the one before it a picture sits while both hover, so each shows.
    static let pileStep: CGFloat = 10
    /// The highest step: a burst of downloads piles no higher than this, each newer one on top.
    static let pileTop = 3
    static let landDuration: TimeInterval = 0.3
    static let landingAnimationKey = "file.landing"
    /// About a second, as asked of screenshots.
    static let screenshotDuration: TimeInterval = 1
    /// A few seconds, as asked of downloads.
    static let downloadDuration: TimeInterval = 3
    let id: UUID
    let step: Int
    let duration: TimeInterval
    private var timer: Timer?
    private weak var button: NSView?
    private var landed: (@MainActor () -> Void)?
    private var goingIn = false

    init(id: UUID, step: Int, duration: TimeInterval) {
        self.id = id
        self.step = step
        self.duration = duration
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("file.hover")
        setAccessibilityElement(false)
        wantsLayer = true
        shadow = Theme.cardShadow(alpha: 0.3, blur: 8, y: -2)
        translatesAutoresizingMaskIntoConstraints = false
        // A window sends tracking to its owner whatever `hitTest` answers.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
    override func mouseEntered(with event: NSEvent) { goIn() }

    /// Reads a small framed picture of `file` off the main thread. A picture file gives its own; with `anyFile`, any
    /// other file gives what Quick Look makes of it, such as a document's first page, or else its type's icon.
    /// Otherwise a file that is no picture gives none.
    static func read(_ file: URL, scale: CGFloat, anyFile: Bool, then: @escaping @MainActor @Sendable (NSImage?) -> Void) {
        let deliver: @Sendable (CGImage?) -> Void = { picture in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let picture {
                        let image = NSImage(cgImage: picture, size: NSSize(width: CGFloat(picture.width) / scale, height: CGFloat(picture.height) / scale))
                        // A small picture is drawn up to an icon's size, so it can still be seen at a glance.
                        return then(ShelfRowView.framedThumbnail(image, box: max(image.size.width, image.size.height, iconSide)))
                    }
                    guard anyFile else { return then(nil) }
                    let icon = NSWorkspace.shared.icon(forFile: file.path(percentEncoded: false))
                    icon.size = NSSize(width: iconSide, height: iconSide)
                    then(icon)
                }
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                           kCGImageSourceThumbnailMaxPixelSize: Int(side * scale)] as CFDictionary
            if let picture = CGImageSourceCreateWithURL(file as CFURL, nil).flatMap({ CGImageSourceCreateThumbnailAtIndex($0, 0, options) }) {
                return deliver(picture)
            }
            guard anyFile else { return deliver(nil) }
            let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: side, height: side), scale: scale,
                                                       representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in deliver(representation?.cgImage) }
        }
    }

    /// Puts `picture` over `button`, under `newer` (a picture of a later file read first), and goes in after `duration`.
    /// With the pointer already where it would show, it does not come out at all and goes in at once.
    func rise(_ picture: NSImage, over button: NSView, in root: NSView, below newer: NSView?,
              landed: @escaping @MainActor () -> Void) {
        image = picture
        self.button = button
        self.landed = landed
        root.addSubview(self, positioned: newer == nil ? .above : .below, relativeTo: newer)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: button.leadingAnchor),
            bottomAnchor.constraint(equalTo: button.topAnchor, constant: -Self.aboveButton - CGFloat(step) * Self.pileStep),
        ])
        root.layoutSubtreeIfNeeded()
        if let window, convert(bounds, to: nil).contains(RecentFilesController.pointerOverride?(window) ?? window.mouseLocationOutsideOfEventStream) {
            return finish()
        }
        animateRising()
        after(duration) { [weak self] in self?.goIn() }
    }

    /// Shrinks into the button now: its time is up, or the pointer came onto it.
    func goIn() {
        guard landed != nil, !goingIn else { return }
        goingIn = true
        timer?.invalidate()
        guard let button, !Motion.reduced else { return finish() }
        land(in: button)
        after(Self.landDuration) { [weak self] in self?.finish() }
    }

    private func finish() {
        let landed = landed
        self.landed = nil
        landed?()
    }

    /// Shrinks the picture into the middle of the button, fading as it gets there.
    private func land(in button: NSView) {
        guard let layer else { return }
        let from = convertToLayer(NSPoint(x: bounds.midX, y: bounds.midY))
        let to = convertToLayer(convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), from: button))
        let anchor = CGPoint(x: layer.bounds.width * layer.anchorPoint.x, y: layer.bounds.height * layer.anchorPoint.y)
        // A layer scales about its anchor, which is not its middle here, so the move also makes up for that.
        let scale = 0.1
        let shrink = CABasicAnimation(keyPath: "transform")
        shrink.toValue = CATransform3DConcat(
            CATransform3DMakeScale(scale, scale, 1),
            CATransform3DMakeTranslation(to.x - anchor.x - scale * (from.x - anchor.x), to.y - anchor.y - scale * (from.y - anchor.y), 0))
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.6, 1]
        let group = CAAnimationGroup()
        group.animations = [shrink, fade]
        group.duration = Self.landDuration
        group.timingFunction = CAMediaTimingFunction(name: .easeIn)
        // It stays shrunk until it is taken away, or it would show whole again for a frame.
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        layer.add(group, forKey: Self.landingAnimationKey)
    }

    private func after(_ delay: TimeInterval, _ next: @escaping @MainActor () -> Void) {
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in MainActor.assumeIsolated { next() } }
    }

    func dismiss() {
        timer?.invalidate()
        landed = nil
        removeFromSuperview()
    }
}

extension BrowserWindowController {
    /// Whether the strip's File Library button can be seen: the sidebar, or its peek, is out and shows the tabs, and no
    /// page in full screen covers the window.
    private var showsTray: Bool {
        (!sidebarItem.isCollapsed || peek.isShown) && !sidebar.spaceBar.trayButton.isHiddenOrHasHiddenAncestor && fullScreenPage == nil
    }

    /// A screenshot joined the File Library: its picture hovers over the button before the dot says so.
    func hover(_ screenshot: Screenshot) {
        hoverFile(screenshot.id, file: screenshot.file, for: FileHover.screenshotDuration, anyFile: false)
    }

    /// A download finished and is new in this window: its picture, or its type's icon, hovers over the button before
    /// the dot says so. A download that failed or was cancelled saved no file and shows nothing.
    func hover(_ download: DownloadCenter.Item) {
        guard let file = download.destination else { return }
        hoverFile(download.id, file: file, for: FileHover.downloadDuration, anyFile: true)
    }

    /// With the button out of sight, or the file already seen in the open list or Library, nothing hovers.
    private func hoverFile(_ id: UUID, file: URL, for duration: TimeInterval, anyFile: Bool) {
        guard showsTray, unseenDownloads.contains(id), !hoveringFiles.contains(where: { $0.id == id }) else { return }
        let step = hoveringFiles.last.map { min($0.step + 1, FileHover.pileTop) } ?? 0
        let hover = FileHover(id: id, step: step, duration: duration)
        hoveringFiles.append(hover)
        updateTray()
        FileHover.read(file, scale: window?.backingScaleFactor ?? 2, anyFile: anyFile) { [weak self, weak hover] picture in
            guard let self, let hover, self.hoveringFiles.contains(hover) else { return }
            guard let picture, self.showsTray else { return self.landed(hover) }
            let newer = self.hoveringFiles.drop { $0 !== hover }.dropFirst().first { $0.superview != nil }
            hover.rise(picture, over: self.sidebar.spaceBar.trayButton, in: self.sidebar.contentView, below: newer) { [weak self, weak hover] in
                if let hover { self?.landed(hover) }
            }
        }
    }

    private func landed(_ hover: FileHover) {
        hover.dismiss()
        hoveringFiles.removeAll { $0 === hover }
        updateTray()
    }
}
