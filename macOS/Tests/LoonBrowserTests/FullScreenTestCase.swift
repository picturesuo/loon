// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Loon's own part and the engine's part of full screen are the real ones. macOS's part, which takes over the display, is
/// a stand-in that only says the window is in or out, and every window stays off the displays and unseen. AppKit's own
/// tracking is told where the pointer is.
@MainActor
class FullScreenTestCase: ShellTestCase {
    static var pointer = NSPoint(x: 640, y: 420)
    private var replaced: [(Method, IMP)] = []
    private(set) var site: FixtureServer!
    var nsWindow: NSWindow { window.window! }
    var peek: SidebarPeek { window.peek }
    var area: NSView { window.content.webContainer }

    /// A player with a silent film and its own full screen button, `film` being the file's address.
    private static func page(film: String) -> String { """
        <!doctype html><title>Video</title><meta charset=utf-8>
        <style>body{margin:0}#player,#player video{width:100%;height:80vh;background:#000}#player:fullscreen video{height:100%}</style>
        <div id=player><video id=video src="\(film)" muted autoplay loop playsinline></video></div>
        <button id=full onclick="player.requestFullscreen()">Full screen</button>
        """ }

    /// A player with a silent moving picture and its own full screen button.
    private static let drawnPage = """
        <!doctype html><title>Video</title><meta charset=utf-8>
        <style>body{margin:0}#player,#player video{width:100%;height:80vh;background:#000}#player:fullscreen video{height:100%}</style>
        <canvas id=film width=640 height=360 hidden></canvas>
        <div id=player><video id=video muted playsinline></video></div>
        <button id=full onclick="player.requestFullscreen()">Full screen</button>
        <script>
        const pen = film.getContext('2d'); let t = 0;
        setInterval(() => { t += 1; pen.fillStyle = '#123'; pen.fillRect(0, 0, 640, 360);
            pen.fillStyle = '#fc6'; pen.beginPath(); pen.arc(320 + 200 * Math.cos(t / 20), 180, 60, 0, 7); pen.fill() }, 40);
        video.srcObject = film.captureStream(25);
        </script>
        """

    override func setUp() async throws {
        try await super.setUp()
        replace("constrainFrameRect:toScreen:", { _, frame, _ in frame } as @convention(block) (NSWindow, NSRect, NSScreen?) -> NSRect)
        replace("isKeyWindow", { _ in true } as @convention(block) (NSWindow) -> Bool)
        replace("isOnActiveSpace", { _ in true } as @convention(block) (NSWindow) -> Bool)
        replace("mouseLocationOutsideOfEventStream", { _ in MainActor.assumeIsolated { Self.pointer } } as @convention(block) (NSWindow) -> NSPoint)
        replace("makeKeyAndOrderFront:", { _, _ in } as @convention(block) (NSWindow, AnyObject?) -> Void)
        // AppKit beeps for a key nothing took.
        replace("noResponderFor:", { _, _ in } as @convention(block) (NSResponder, Selector) -> Void)
        replace("enterFullScreenMode:", { window, _ in
            DispatchQueue.main.async {
                window.delegate?.windowDidEnterFullScreen?(Notification(name: NSWindow.didEnterFullScreenNotification, object: window))
            }
        } as @convention(block) (NSWindow, AnyObject?) -> Void)
        replace("exitFullScreenMode:", { window, _ in
            DispatchQueue.main.async {
                window.delegate?.windowDidExitFullScreen?(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
            }
        } as @convention(block) (NSWindow, AnyObject?) -> Void)
        peek.pressedMouseButtons = { 0 }
        nsWindow.setFrame(NSRect(x: -30000, y: -30000, width: 1440, height: 900), display: false)
        nsWindow.alphaValue = 0
        nsWindow.ignoresMouseEvents = true
        nsWindow.orderBack(nil)
        XCTAssertFalse(NSScreen.screens.contains { $0.frame.intersects(nsWindow.frame) }, "the window stays off every display")
        // Inside the page, so that playing it does not hang on range requests, which `FixtureServer` answers whole.
        let film = try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "Fixtures/film.mp4", withExtension: nil)))
        // Chromium here plays no MP4; it gets the picture the page draws.
        let page = self is ChromiumFullScreenTests ? Self.drawnPage : Self.page(film: "data:video/mp4;base64,\(film.base64EncodedString())")
        site = try FixtureServer(routes: { path in
            path == "/video" ? .init(body: Data(page.utf8)) : path == "/frame" ? .init(body: Data(#"<title>Frame</title><style>body{margin:0}</style><iframe id=frame src=/video allowfullscreen style="border:0;width:100vw;height:90vh"></iframe>A player in a frame"#.utf8))
                : path == "/other" ? .init(body: Data("<title>Other</title>".utf8)) : nil
        })
    }

    override func tearDown() async throws {
        nsWindow.orderOut(nil)
        site.stop()
        try await super.tearDown()
        for (method, old) in replaced.reversed() { method_setImplementation(method, old) }
        replaced = []
    }

    func replace(_ name: String, _ block: Any) {
        guard let method = class_getInstanceMethod(NSWindow.self, NSSelectorFromString(name)) else { return XCTFail("no \(name)") }
        replaced.append((method, method_setImplementation(method, imp_implementationWithBlock(block))))
    }

    func addTitleBarWindow(to window: NSWindow) {
        let bar = FullScreenBarStandIn(over: window)
        window.addChildWindow(bar, ordered: .above)
        XCTAssertEqual(bar.frame.width, window.frame.width)
    }

    func removeTitleBarWindow(from window: NSWindow) {
        for case let bar as FullScreenBarStandIn in window.childWindows ?? [] {
            window.removeChildWindow(bar)
            bar.orderOut(nil)
        }
    }

    /// NSWindow's own `name`, for a stand-in that adds to it.
    func original<Function>(_ name: String, as type: Function.Type) throws -> Function {
        let method = try XCTUnwrap(class_getInstanceMethod(NSWindow.self, NSSelectorFromString(name)))
        return unsafeBitCast(method_getImplementation(method), to: type)
    }

    /// Moves the pointer to `x`, halfway down `target`, and rests there until `done`, for 15 seconds at most.
    // XCTestCase shows its subclasses' members to Objective-C, which cannot take `done` in an async function.
    @nonobjc func rest(at x: CGFloat, in target: NSWindow, until done: () -> Bool) async {
        guard let manager = target.value(forKey: "_trackingAreaManager") as? NSObject else { return XCTFail("no tracking manager") }
        let selector = NSSelectorFromString("_updateActiveTrackingAreasForWindowLocation:modifierFlags:")
        typealias Update = @convention(c) (AnyObject, Selector, NSPoint, UInt) -> Void
        let update = unsafeBitCast(manager.method(for: selector), to: Update.self)
        let clock = SuspendingClock(), end = clock.now.advanced(by: .seconds(15))
        for place in [640, x] {
            Self.pointer = NSPoint(x: place, y: 450)
            repeat {
                update(manager, selector, Self.pointer, 0)
                if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.01), inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
                try? await Task.sleep(for: .milliseconds(10))
            } while place == x && !done() && clock.now < end
        }
    }

    /// The video's window as a person sees it: the page, with the floating sidebar where it is over it.
    func saveVideoPicture(_ name: String, of page: any PageView, picture: NSImage? = nil) async throws {
        guard artifactsDirectory() != nil, let host = page.window?.contentView else { return }
        let picture = if let picture { picture } else { try await page.pagePicture(afterScreenUpdates: true) }
        host.layoutSubtreeIfNeeded()
        // The panel's glass is not drawn off the display, so its content goes over a flat stand-in, as in `WindowSnapshot`.
        let content = window.sidebar.contentView!, frame = content.convert(content.bounds, to: host)
        let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: rep)
        let showsPeek = peek.isShown && content.window === host.window
        let image = NSImage(size: host.bounds.size, flipped: false) { bounds in
            picture.draw(in: bounds)
            guard showsPeek else { return true }
            NSBezierPath(roundedRect: frame, xRadius: SidebarPeek.cornerRadius, yRadius: SidebarPeek.cornerRadius).addClip()
            NSColor.windowBackgroundColor.setFill()
            frame.fill()
            return rep.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        try save(image, as: name)
    }

    func save(_ image: NSImage, as name: String) throws {
        guard let directory = artifactsDirectory() else { return }
        let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appending(path: "\(name).png"))
    }
}
