// Scratch, never committed: the same clicks timed in the old and the new code.
import AppKit
import LoonCore
import QuartzCore
import XCTest
@testable import LoonBrowser

@MainActor
final class MotionTimesTests: ShellTestCase {
    override var startsWithBlankTab: Bool { false }
    override func tearDown() async throws { window?.window?.orderOut(nil); try await super.tearDown() }
    private func pause(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)); CATransaction.flush() }
    private func median(_ xs: [Double]) -> Double { xs.sorted()[xs.count / 2] }

    func testClicks() async throws {
        let env = ProcessInfo.processInfo.environment
        let a = window.spaceID, p = window.profileID, small = NodeID(), big = NodeID(), marker = NodeID()
        var c: [Command] = []
        func site(_ i: Int) -> URL { URL(string: "https://site\(i % 9).invalid/p\(i)")! }
        for i in 0..<4 { c.append(.openTab(url: site(i), title: "Tile \(i)", at: Location(.favorites(p)))) }
        c.append(.createFolder(id: small, title: "Recipes", at: Location(.kept(p))))
        for i in 0..<3 { c.append(.openTab(url: site(i), title: "Rye bread \(i)", at: Location(.kept(p), parent: small))) }
        c.append(.createFolder(id: big, title: "Reading list", at: Location(.kept(p))))
        for i in 0..<30 { c.append(.openTab(url: site(i), title: "A long read, part \(i): what to see", at: Location(.kept(p), parent: big))) }
        c.append(.openTab(id: marker, url: server.url("/page/m"), title: "Marker", at: Location(.temporary(a))))
        var tabs: [NodeID] = []
        for i in 0..<60 { tabs.append(NodeID()); c.append(.openTab(id: tabs[i], url: site(i), title: "Extra \(i)", at: Location(.temporary(a)))) }
        try browser.tryPerform(c)
        let w = try XCTUnwrap(window.window)
        w.setFrame(NSRect(x: -30000, y: -30000, width: 1200, height: 860), display: false)
        w.alphaValue = 0
        w.orderBack(nil)
        window.select(node: marker)
        try await pause(1200)
        var lines: [String] = []
        func time(_ names: [String], _ n: Int, _ act: (Int) throws -> Void) async throws {
            var back = [[Double]](repeating: [], count: names.count), seen = back
            for i in 0..<n {
                let k = i % names.count
                let t0 = CACurrentMediaTime(); try act(i); let t1 = CACurrentMediaTime()
                w.contentView?.layoutSubtreeIfNeeded(); w.displayIfNeeded(); CATransaction.flush()
                back[k].append((t1 - t0) * 1000); seen[k].append((CACurrentMediaTime() - t0) * 1000)
                try await pause(700)
            }
            for (k, name) in names.enumerated() { lines.append(String(format: "%@,%.2f,%.2f", name, median(back[k]), median(seen[k]))) }
        }
        try browser.tryPerform([.setFolderExpanded(small, true)])
        try await pause(600)
        // One of each unmeasured first, as the first of a kind warms caches.
        window.closeNode(tabs[59]); try await pause(420)
        try await time(["close another"], 16) { window.closeNode(tabs[$0]) }
        try await time(["folder of 3 closes", "folder of 3 opens"], 40) { window.setFolder(small, expanded: $0 % 2 == 1) }
        window.setFolder(big, expanded: true); try await pause(600)
        try await time(["folder of 30 closes", "folder of 30 opens"], 40) { window.setFolder(big, expanded: $0 % 2 == 1) }
        window.setFolder(big, expanded: false); try await pause(600)
        try await time(["open"], 10) { _ in window.newTab(url: self.server.url("/page/new")) }
        try await time(["close shown"], 10) { _ in window.closeNode(window.selectedNodeID!) }
        print("TIMES " + lines.joined(separator: " | "))
        let out = URL(fileURLWithPath: try XCTUnwrap(env["MOTION_OUT"])).appending(path: "clicks.csv")
        let said = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
        try (said + lines.map { "\(env["MOTION_TAG"] ?? "?")," + $0 + "\n" }.joined()).write(to: out, atomically: true, encoding: .utf8)
    }
}
