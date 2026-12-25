// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import WebKit

/// Keep clicks in AppKit, including over links, controls and embedded frames.
final class BoostZap: NSView {
    weak var editor: BoostEditor?
    private var request = 0
    private(set) var highlight = NSRect.zero { didSet { needsDisplay = true } }
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited], owner: self))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        // The tracking area runs under the Boost panel too, which covers this part of the page.
        if let panel = editor?.viewIfLoaded, panel.bounds.contains(panel.convert(event.locationInWindow, from: nil)) {
            request += 1
            highlight = .zero
            return
        }
        pick(convert(event.locationInWindow, from: nil), hide: false)
    }
    override func mouseExited(with event: NSEvent) { request += 1; highlight = .zero }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pick(convert(event.locationInWindow, from: nil), hide: true)
    }
    override func cancelOperation(_ sender: Any?) { editor?.stopZap() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancelOperation(nil) } else { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !highlight.isEmpty else { return }
        NSColor.systemBlue.withAlphaComponent(0.18).setFill()
        highlight.fill()
        NSColor.systemBlue.setStroke()
        let line = NSBezierPath(rect: highlight.insetBy(dx: 1, dy: 1))
        line.lineWidth = 2
        line.stroke()
    }

    func pick(_ point: NSPoint, hide: Bool) {
        guard let editor, let page = editor.pane?.shownTab?.webView, let site = editor.boost?.site else { return }
        request += 1
        let ticket = request
        let scale = page.pageZoom * page.magnification
        page.callAsyncJavaScript(Self.hitTest, arguments: ["x": point.x / scale, "y": point.y / scale,
                                                         "site": site, "hide": hide], in: nil, in: .defaultClient) { [weak self] result in
            guard let self, let editor = self.editor, editor.zap === self else { return }
            let hit = try? result.get() as? [String: Any]
            if hide, let selector = hit?["selector"] as? String {
                self.highlight = .zero
                editor.hide(selector)
            } else if ticket == self.request {
                guard let rect = hit?["rect"] as? [Double], rect.count == 4 else { self.highlight = .zero; return }
                self.highlight = NSRect(x: rect[0] * scale, y: rect[1] * scale, width: rect[2] * scale, height: rect[3] * scale)
            }
        }
    }

    private static let hitTest = #"""
    if (location.hostname.replace(/^www\./, '') !== site || !/^https?:$/.test(location.protocol)) return null;
    const target = document.elementFromPoint(x + visualViewport.offsetLeft, y + visualViewport.offsetTop);
    if (!target || target === document.body || target === document.documentElement) return null;
    const box = target.getBoundingClientRect();
    if (!hide) return {rect: [box.left - visualViewport.offsetLeft, box.top - visualViewport.offsetTop, box.width, box.height]};
    const stable = s => s && !/(?:\d{5}|[0-9a-f]{8}|^(?:css-|jsx-|ember\d|react-|active$|selected$|hover$))/i.test(s);
    const unique = s => document.querySelectorAll(s).length === 1 && target.matches(s);
    let path = '';
    for (let node = target; node; node = node.parentElement) {
      const tag = CSS.escape(node.localName);
      const names = [];
      if (stable(node.id)) names.push('#' + CSS.escape(node.id));
      if (tag.includes('-')) names.push(tag);
      const classes = Array.from(node.classList).filter(stable).slice(0, 4).map(c => '.' + CSS.escape(c));
      names.push(...classes);
      if (classes.length > 1) names.push(classes.join(''));
      names.push(tag);
      for (const name of names) if (unique(name + path)) return {selector: name + path};
      if (!node.parentElement) return null;
      const siblings = Array.from(node.parentElement.children);
      let part = names.find(name => siblings.filter(el => el.matches(name)).length === 1);
      if (!part) {
        const peers = siblings.filter(el => el.localName === node.localName);
        part = names[0] + ':nth-of-type(' + (peers.indexOf(node) + 1) + ')';
      }
      path = ' > ' + part + path;
    }
    return null;
    """#
}
