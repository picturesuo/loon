// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Renders a browser window to PNG without putting it on screen: AppKit draws the chrome
/// offscreen and WebKit supplies a snapshot of the visible page, composited in place.
@MainActor
public enum WindowSnapshot {
    public enum Failure: Error { case noWindow, renderFailed }

    public static func png(of controller: BrowserWindowController,
                           appearance: NSAppearance? = nil) async throws -> Data {
        guard let window = controller.window, let contentView = window.contentView else { throw Failure.noWindow }
        if let appearance { window.appearance = appearance }
        // Include the frame view so the window buttons are in the picture.
        let root = contentView.superview ?? contentView
        root.layoutSubtreeIfNeeded()
        root.displayIfNeeded()

        // Each page on screen: the page shown alone, or the live panes of a split.
        var pages: [(image: NSImage, rect: NSRect, card: NSRect)] = []
        for pane in controller.pageArea.panes {
            guard let page = pane.shownTab?.pageView, page.superview != nil, page.window === window, !page.isHidden else { continue }
            let rect = page.convert(page.bounds, to: root)
            // Waiting for a screen update that a never-shown window does not get can keep the
            // page (and its profile's data store) alive; the last painted frame is enough.
            if let image = try? await page.pagePicture(afterScreenUpdates: false) {
                pages.append((image, rect, pane.view.convert(pane.view.bounds, to: root)))
            }
        }

        // A Peek's page, drawn later over the dimmed page area.
        var linkPeekPage: NSImage?
        if let overlay = controller.linkPeek?.view, !overlay.isHidden, overlay.window === window,
           let page = controller.linkPeek?.tab?.pageView, page.window === window {
            linkPeekPage = try? await page.pagePicture(afterScreenUpdates: false)
        }

        guard let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { throw Failure.renderFailed }
        bitmap.size = root.bounds.size
        root.cacheDisplay(in: root.bounds, to: bitmap)

        // Offscreen caching does not draw the sidebar's material, so its content is rendered on its
        // own over a flat stand-in for the material, in the window's appearance. Screenshots
        // therefore approximate the material, not the layout.
        let sidebarView = controller.sidebar.view
        var sidebarImage: NSBitmapImageRep?
        let sidebarRect = sidebarView.convert(sidebarView.bounds, to: root)
        if !controller.sidebarItem.isCollapsed, sidebarView.window != nil,
           let rep = sidebarView.bitmapImageRepForCachingDisplay(in: sidebarView.bounds) {
            rep.size = sidebarView.bounds.size
            sidebarView.cacheDisplay(in: sidebarView.bounds, to: rep)
            sidebarImage = rep
        }

        var peekImage: NSBitmapImageRep?
        let peekContent = controller.sidebar.library ?? controller.sidebar.contentView!
        let peekRect = controller.peek.hover.panel.convert(controller.peek.hover.panel.bounds, to: root)
        if controller.peek.isShown, let rep = peekContent.bitmapImageRepForCachingDisplay(in: peekContent.bounds) {
            rep.size = peekContent.bounds.size
            peekContent.cacheDisplay(in: peekContent.bounds, to: rep)
            peekImage = rep
        }

        if let graphics = NSGraphicsContext(bitmapImageRep: bitmap) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            func flip(_ rect: NSRect) -> NSRect {
                var rect = rect
                if root.isFlipped { rect.origin.y = root.bounds.height - rect.maxY }
                return rect
            }
            if let sidebarImage {
                let target = flip(sidebarRect)
                window.effectiveAppearance.performAsCurrentDrawingAppearance {
                    NSColor.windowBackgroundColor.setFill()
                    target.fill()
                }
                sidebarImage.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1,
                                  respectFlipped: true, hints: nil)
                // Put the window buttons back on top of the painted column.
                if let close = window.standardWindowButton(.closeButton), let titlebar = close.superview,
                   let rep = titlebar.bitmapImageRepForCachingDisplay(in: titlebar.bounds) {
                    rep.size = titlebar.bounds.size
                    titlebar.cacheDisplay(in: titlebar.bounds, to: rep)
                    rep.draw(in: flip(titlebar.convert(titlebar.bounds, to: root)), from: .zero,
                             operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
            }
            let island = flip(controller.pageArea.grid.convert(controller.pageArea.grid.bounds, to: root))
            let radius = controller.pageArea.grid.layer?.cornerRadius ?? 0
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: island, xRadius: radius, yRadius: radius).addClip()
            for page in pages {
                NSGraphicsContext.saveGraphicsState()
                if controller.pageArea.isSplit {
                    let r = PageAreaController.islandRadius
                    NSBezierPath(roundedRect: flip(page.card), xRadius: r, yRadius: r).addClip()
                }
                page.image.draw(in: flip(page.rect))
                NSGraphicsContext.restoreGraphicsState()
            }
            // Shell overlays sit above the page, so draw them after it: each side's prompt, no-answer bar, find bar, focus outline,
            // Boost panel and saved-password list, then the launcher or the downloads panel over the whole window.
            let paneOverlays: [NSView] = controller.pageArea.panes.flatMap { pane in
                [pane.boostEditor?.zap, pane.progressBar, pane.focusRing, pane.promptBar, pane.noAnswerBar, pane.findBar,
                 pane.boostEditor?.viewIfLoaded,
                 pane.shownTab?.pageView?.superview?.subviews.first { $0 is PasswordList }].compactMap { $0 }
            }
            for overlay in paneOverlays where !overlay.isHidden && overlay.window === window {
                guard let rep = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) else { continue }
                rep.size = overlay.bounds.size
                // Drawn offscreen, a view's own shadow is cut off square at its bounds; the panel's is cast below.
                let ownShadow = overlay.shadow
                if overlay is BoostPanelView { overlay.shadow = nil }
                overlay.cacheDisplay(in: overlay.bounds, to: rep)
                overlay.shadow = ownShadow
                let target = flip(overlay.convert(overlay.bounds, to: root))
                // A layer's shadow is not drawn offscreen; cast the Boost panel's under it.
                if overlay is BoostPanelView, let shadow = ownShadow {
                    window.effectiveAppearance.performAsCurrentDrawingAppearance {
                        NSGraphicsContext.saveGraphicsState()
                        shadow.set()
                        Theme.sheetFill.setFill()
                        NSBezierPath(roundedRect: target, xRadius: BoostPanelView.corner, yRadius: BoostPanelView.corner).fill()
                        NSGraphicsContext.restoreGraphicsState()
                    }
                }
                rep.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            NSGraphicsContext.restoreGraphicsState()
            // A Peek dims the page area and floats its panel over it: the bar from the view, the page from its snapshot,
            // or from the view what stopped a page that has none to show.
            if let overlay = controller.linkPeek?.view, !overlay.isHidden, overlay.window === window {
                let area = flip(overlay.convert(overlay.bounds, to: root))
                let panel = flip(overlay.panel.convert(overlay.panel.bounds, to: root))
                let radius = PageAreaController.islandRadius
                window.effectiveAppearance.performAsCurrentDrawingAppearance {
                    NSColor.black.withAlphaComponent(Theme.isDark(window.effectiveAppearance) ? 0.5 : 0.32).setFill()
                    area.fill(using: .sourceOver)
                    NSGraphicsContext.saveGraphicsState()
                    Theme.cardShadow(alpha: 0.3, blur: 24, y: -6).set()
                    NSColor.windowBackgroundColor.setFill()
                    NSBezierPath(roundedRect: panel, xRadius: radius, yRadius: radius).fill()
                    NSGraphicsContext.restoreGraphicsState()
                }
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: panel, xRadius: radius, yRadius: radius).addClip()
                let pageRect = flip(overlay.pageContainer.convert(overlay.pageContainer.bounds, to: root))
                if overlay.problemView.isHidden {
                    linkPeekPage?.draw(in: pageRect)
                } else {
                    // The fill `ProblemView.updateLayer` gives its layer, which is not drawn offscreen.
                    window.effectiveAppearance.performAsCurrentDrawingAppearance {
                        NSColor.textBackgroundColor.setFill()
                        pageRect.fill()
                    }
                }
                for part in [overlay.bar, overlay.problemView, overlay.noAnswerBar] where !part.isHidden {
                    guard let rep = part.bitmapImageRepForCachingDisplay(in: part.bounds) else { continue }
                    rep.size = part.bounds.size
                    part.cacheDisplay(in: part.bounds, to: rep)
                    rep.draw(in: flip(part.convert(part.bounds, to: root)), from: .zero, operation: .sourceOver,
                             fraction: 1, respectFlipped: true, hints: nil)
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            // The hidden sidebar's peek floats over the page; its glass is not drawn offscreen either, so its content
            // goes over a flat stand-in for the material with the panel's shadow, then the window buttons it carries.
            if controller.peek.isShown, let peekImage = peekImage {
                let panel = flip(peekRect)
                let radius = SidebarPeek.cornerRadius
                window.effectiveAppearance.performAsCurrentDrawingAppearance {
                    NSGraphicsContext.saveGraphicsState()
                    Theme.cardShadow(alpha: 0.25, blur: 24, y: 0).set()
                    NSColor.windowBackgroundColor.setFill()
                    NSBezierPath(roundedRect: panel, xRadius: radius, yRadius: radius).fill()
                    NSGraphicsContext.restoreGraphicsState()
                }
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: panel, xRadius: radius, yRadius: radius).addClip()
                peekImage.draw(in: panel, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
                let inner = SidebarPeek.borderWidth / 2
                let border = NSBezierPath(roundedRect: panel.insetBy(dx: inner, dy: inner),
                                          xRadius: radius - inner, yRadius: radius - inner)
                border.lineWidth = SidebarPeek.borderWidth
                SidebarPeek.borderColor.setStroke()
                border.stroke()
                if let close = window.standardWindowButton(.closeButton), let titlebar = close.superview,
                   let rep = titlebar.bitmapImageRepForCachingDisplay(in: titlebar.bounds) {
                    rep.size = titlebar.bounds.size
                    titlebar.cacheDisplay(in: titlebar.bounds, to: rep)
                    rep.draw(in: flip(titlebar.convert(titlebar.bounds, to: root)), from: .zero,
                             operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
            }
            let windowOverlays = [controller.pageArea.dropPlaceView, controller.pageArea.sizeNotice, controller.commandBar?.shownOverlay, controller.recentTabs.view].compactMap { $0 }
            for overlay in windowOverlays where !overlay.isHidden && overlay.window === window {
                guard let rep = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) else { continue }
                rep.size = overlay.bounds.size
                overlay.cacheDisplay(in: overlay.bounds, to: rep)
                rep.draw(in: flip(overlay.convert(overlay.bounds, to: root)), from: .zero, operation: .sourceOver,
                         fraction: 1, respectFlipped: true, hints: nil)
            }
            graphics.flushGraphics()
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw Failure.renderFailed }
        return data
    }
}
