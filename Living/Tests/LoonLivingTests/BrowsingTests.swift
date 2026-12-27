// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
import AppKit
import Foundation
import Network
import Synchronization
import WebKit
import XCTest
@testable import LoonLiving

/// Browsing in one hidden window, on a made-up library and a server on this Mac: type an address, follow links, go
/// back, and see why a page did not open.
@MainActor
final class BrowsingTests: XCTestCase {
    private var server: PageServer!
    private var file: URL!
    private var library: LivingLibrary!
    private var window: LivingWindowController!

    override func setUp() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        server = try await PageServer()
        file = FileManager.default.temporaryDirectory.appending(path: "living-\(UUID().uuidString)/library.sqlite")
        try open()
    }

    override func tearDown() async throws {
        window.close()
        library.store.close()
        server.stop()
        try FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    private func open() throws {
        library = try LivingLibrary(url: file)
        let page = library.makePage()
        page.onRecord = { [library] in library!.record($0, title: $1) }
        window = makeWindow(page)
    }

    private func makeWindow(_ page: LivingPage) -> LivingWindowController {
        let window = LivingWindowController(page: page, size: NSSize(width: 1000, height: 640)) { [library] in library!.addressInput }
        window.window?.layoutIfNeeded()
        return window
    }

    private func wait(_ what: String, line: UInt = #line, until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !done() {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out: \(what)", line: line) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func visit(_ path: String, title: String, line: UInt = #line) async throws {
        window.open(server.address(path))
        try await wait(title, line: line) { window.page.state.committed?.title == title && !window.page.isLoading }
    }

    func testATypedAddressOpensAndBackAndForwardReturn() async throws {
        XCTAssertFalse(window.page.canGoBack)
        try await visit("/", title: "Garden notes")
        XCTAssertEqual(window.addressField.stringValue, "http://\(server.address("/"))")
        XCTAssertEqual(window.window?.title, "Garden notes")
        try await visit("/seeds", title: "Seeds")
        window.goBack(nil)
        try await wait("back") { window.page.state.committed?.title == "Garden notes" && window.page.canGoForward }
        window.goForward(nil)
        try await wait("forward") { window.page.state.committed?.title == "Seeds" }
        XCTAssertNil(window.problem)
    }

    /// The page and its sign-in are there at the next launch, in this app's own library and data store.
    func testTheNextLaunchOpensTheLastPageStillSignedIn() async throws {
        try await visit("/signin", title: "Signed in")
        window.close()
        library.store.close()
        try open()
        let last = try XCTUnwrap(library.lastPage)
        XCTAssertEqual(last.path(), "/signin")
        try await visit("/whoami", title: "ana")
    }

    func testAPageThatCannotOpenSaysWhyAndBackLeavesIt() async throws {
        try await visit("/", title: "Garden notes")
        window.open("http://127.0.0.1:25/")
        XCTAssertEqual(window.page.failure?.description, "Port 25 is blocked for web pages for security reasons.")
        XCTAssertNotNil(window.problem)
        window.goBack(nil)
        XCTAssertNil(window.problem)
        XCTAssertEqual(window.addressField.stringValue, "http://\(server.address("/"))")

        window.open(server.address("/seeds.zip"))
        try await wait("the refused file") { window.page.failure != nil }
        XCTAssertTrue(window.page.failure!.description.hasPrefix("This link is a file"))

        let closed = server.address("/")
        server.stop()
        window.open(closed)
        try await wait("the lost server") { window.page.failure?.kind == .other }
        XCTAssertNotNil(window.problem)
    }

    /// A new-tab link stays in the one window; a window a script opens keeps its opener and its sign-ins.
    func testNewTabLinksStayAndSignInWindowsReportBack() async throws {
        var popups: [LivingWindowController] = []
        window.page.onPopup = { popups.append(self.makeWindow($0)) }
        try await visit("/signin", title: "Signed in")
        let view = try XCTUnwrap(window.page.webView)
        _ = try await view.evaluateJavaScript("document.getElementById('tab').click(); 0")
        try await wait("the new-tab link") { window.page.state.committed?.title == "Seeds" }
        XCTAssertTrue(popups.isEmpty)

        _ = try await view.evaluateJavaScript("window.open('/popup'); 0")
        try await wait("the popup's word") { window.page.state.committed?.title == "popup says ana" }
        XCTAssertEqual(popups.count, 1)
        popups.forEach { $0.close() }
    }

    /// Pictures of each state for a person to look at; run with LOON_LIVING_PICTURES set to a folder.
    func testPictures() async throws {
        guard let folder = ProcessInfo.processInfo.environment["LOON_LIVING_PICTURES"] else { throw XCTSkip("no folder named") }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.window?.appearance = NSAppearance(named: appearance)
            if name == "light" { try await picture("empty-\(name)", in: folder) }
            try await visit("/", title: "Garden notes")
            try await picture("page-\(name)", in: folder)
            window.open("http://127.0.0.1:25/")
            try await picture("error-\(name)", in: folder)
        }
    }

    private func picture(_ name: String, in folder: String) async throws {
        // One turn of the run loop, so AppKit has laid out what just changed.
        try await Task.sleep(for: .milliseconds(300))
        let content = try XCTUnwrap(window.window?.contentView), root = content.superview ?? content
        root.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
        root.cacheDisplay(in: root.bounds, to: bitmap)
        if let web = window.page.webView, !web.isHidden {
            let configuration = WKSnapshotConfiguration()
            configuration.afterScreenUpdates = false
            let page = try await web.takeSnapshot(configuration: configuration)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            // The page runs under the title bar, which is drawn over it in the window.
            let bar = root.bounds.height - (window.window?.contentLayoutRect.height ?? 0)
            var shown = root.bounds
            shown.size.height -= bar
            page.draw(in: shown, from: NSRect(x: 0, y: 0, width: page.size.width, height: page.size.height), operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
        }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: URL(filePath: folder).appending(path: "living-\(name).png"))
    }
}

/// A few pages on 127.0.0.1, one request per connection.
private final class PageServer: Sendable {
    private let listener: NWListener
    private let port: UInt16

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                connection.send(content: Self.answer(String(decoding: data ?? Data(), as: UTF8.self)),
                                completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let waiting = Mutex<CheckedContinuation<UInt16, Error>?>(continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: waiting.withLock { $0.take() }?.resume(returning: listener.port!.rawValue)
                case .failed(let error): waiting.withLock { $0.take() }?.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
        self.listener = listener
        self.port = port
    }

    func stop() { listener.cancel() }
    func address(_ path: String) -> String { "127.0.0.1:\(port)\(path)" }

    private static func answer(_ request: String) -> Data {
        let path = request.split(separator: " ").dropFirst().first ?? "/"
        let user = request.contains("user=ana") ? "ana" : "nobody"
        var headers = "Content-Type: text/html; charset=utf-8"
        let (title, body): (String, String)
        switch path {
        case "/": (title, body) = ("Garden notes", "<p>Beans go in after the last frost. Keep the <a href='/seeds'>seeds</a> dry until then.")
        case "/seeds": (title, body) = ("Seeds", "<p>Beans, peas, squash.")
        case "/signin":
            headers += "\r\nSet-Cookie: user=ana; Max-Age=86400; Path=/"
            (title, body) = ("Signed in", "<a id=tab href='/seeds' target=_blank>Seeds</a>")
        case "/whoami": (title, body) = (user, "")
        case "/popup": (title, body) = ("Popup", "<script>opener.document.title = 'popup says \(user)'</script>")
        case "/seeds.zip":
            headers = "Content-Type: application/zip\r\nContent-Disposition: attachment; filename=seeds.zip"
            (title, body) = ("", "")
        default: (title, body) = ("Not found", "")
        }
        let page = """
            <!doctype html><title>\(title)</title><meta name=color-scheme content='light dark'>
            <style>body{font:17px/1.5 -apple-system;max-width:34em;margin:3em auto}</style><h1>\(title)</h1>\(body)
            """
        return Data("HTTP/1.1 200 OK\r\n\(headers)\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)".utf8)
    }
}
