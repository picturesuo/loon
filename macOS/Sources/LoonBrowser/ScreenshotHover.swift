// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ImageIO

/// A new screenshot's picture on its way into the File Library: it rises over the strip's File Library button, stays
/// `hoverDuration`, then shrinks into the button. The file is already listed; only the button's dot waits for it.
/// Clicks go through to what it covers, since it comes up unasked under a pointer that may be about to click.
@MainActor
final class ScreenshotHover: NSImageView {
    nonisolated static let side: CGFloat = 120
    static let aboveButton: CGFloat = 8
    /// How much higher than the one before it a picture sits while both hover, so each shows.
    static let pileStep: CGFloat = 10
    static let landDuration: TimeInterval = 0.3
    static let landingAnimationKey = "screenshot.landing"
    static let hoverDuration: TimeInterval = 1
    let id: UUID
    let step: Int
    private var timer: Timer?

    /// One at a time, in the order the screenshots were taken, so a newer picture always goes over an older one.
    private static let reading = DispatchQueue(label: "Loon.ScreenshotHover", qos: .userInitiated)

    init(id: UUID, step: Int) {
        self.id = id
        self.step = step
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("screenshot.hover")
        setAccessibilityElement(false)
        wantsLayer = true
        shadow = NSShadow()
        layer?.shadowOpacity = 0.3
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Reads a small picture of `file` off the main thread, or none for a file that is no picture.
    static func read(_ file: URL, scale: CGFloat, then: @escaping @MainActor @Sendable (NSImage?) -> Void) {
        reading.async {
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                           kCGImageSourceThumbnailMaxPixelSize: Int(side * scale)] as CFDictionary
            let picture = CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    then(picture.map { NSImage(cgImage: $0, size: NSSize(width: CGFloat($0.width) / scale, height: CGFloat($0.height) / scale)) })
                }
            }
        }
    }

    func rise(_ picture: NSImage, over button: NSView, in root: NSView, landed: @escaping @MainActor () -> Void) {
        image = ShelfRowView.framedThumbnail(picture, box: max(picture.size.width, picture.size.height))
        root.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: button.leadingAnchor),
            bottomAnchor.constraint(equalTo: button.topAnchor, constant: -Self.aboveButton - CGFloat(step) * Self.pileStep),
        ])
        root.layoutSubtreeIfNeeded()
        animateRising(reduceMotion: ShelfController.reduceMotion)
        after(Self.hoverDuration) { [weak self, weak button] in
            guard let self, let button, !ShelfController.reduceMotion else { return landed() }
            self.land(in: button)
            self.after(Self.landDuration, landed)
        }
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
        removeFromSuperview()
    }
}

extension BrowserWindowController {
    /// Whether the strip's File Library button can be seen: the sidebar, or its peek, is out and shows the tabs.
    private var showsTray: Bool {
        (!sidebarItem.isCollapsed || peek.isShown) && !sidebar.spaceBar.trayButton.isHiddenOrHasHiddenAncestor
    }

    /// A screenshot joined the File Library: its picture hovers over the button before the dot says so. With the button
    /// out of sight, or the file already seen in the open list or Library, nothing hovers.
    func hover(_ screenshot: Screenshot) {
        guard showsTray, unseenDownloads.contains(screenshot.id) else { return }
        let hover = ScreenshotHover(id: screenshot.id, step: hoveringScreenshots.last.map { $0.step + 1 } ?? 0)
        hoveringScreenshots.append(hover)
        updateTray()
        ScreenshotHover.read(screenshot.file, scale: window?.backingScaleFactor ?? 2) { [weak self, weak hover] picture in
            guard let self, let hover, self.hoveringScreenshots.contains(hover) else { return }
            guard let picture, self.showsTray else { return self.landed(hover) }
            hover.rise(picture, over: self.sidebar.spaceBar.trayButton, in: self.sidebar.contentView) { [weak self, weak hover] in
                if let hover { self?.landed(hover) }
            }
        }
    }

    private func landed(_ hover: ScreenshotHover) {
        hover.dismiss()
        hoveringScreenshots.removeAll { $0 === hover }
        updateTray()
    }
}
