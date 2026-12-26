// Scratch, never committed: the same clicks timed in the old and the new code.
import AppKit
import LoonCore
import QuartzCore
import XCTest
@testable import LoonBrowser

@MainActor
final class MotionProfileTests: ShellTestCase {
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
        /// Each act is done twice with the motion and twice without, in turn, so both see the same machine.
        func time(_ names: [String], _ n: Int, _ act: (Int) throws -> Void) async throws {
            var back: [String: [Double]] = [:], seen = back, steps: [String: [Double]] = [:], step = 0
            for i in 0..<n {
                let off = (i / names.count) % 2 == 1, key = names[i % names.count] + (off ? " off" : " on")
                MotionClock.off = off; MotionClock.spent = [:]
                let t0 = CACurrentMediaTime(); try act(i); let t1 = CACurrentMediaTime()
                w.contentView?.layoutSubtreeIfNeeded(); let t2 = CACurrentMediaTime()
                w.displayIfNeeded(); let t3 = CACurrentMediaTime(); CATransaction.flush(); let t4 = CACurrentMediaTime()
                back[key, default: []].append((t1 - t0) * 1000); seen[key, default: []].append((t4 - t0) * 1000)
                var spent = MotionClock.spent
                spent["a layout after"] = (t2 - t1) * 1000; spent["b display"] = (t3 - t2) * 1000; spent["c flush"] = (t4 - t3) * 1000
                for (name, ms) in spent { steps[key + ": " + name, default: []].append(ms) }
                step += 1
                try await pause(700)
            }
            MotionClock.off = false
            for key in back.keys.sorted() { lines.append(String(format: "%@,%.2f,%.2f", key, median(back[key]!), median(seen[key]!))) }
            for key in steps.keys.sorted() { lines.append(String(format: "  %@,%.2f,", key, median(steps[key]!))) }
        }
        try browser.tryPerform([.setFolderExpanded(small, true)])
        try await pause(600)
        // One of each unmeasured first, as the first of a kind warms caches.
        window.closeNode(tabs[59]); try await pause(420)
        try await time(["close another"], 24) { window.closeNode(tabs[$0]) }
        try await time(["folder of 3 closes", "folder of 3 opens"], 60) { window.setFolder(small, expanded: $0 % 2 == 1) }
        window.setFolder(big, expanded: true); try await pause(600)
        try await time(["folder of 30 closes", "folder of 30 opens"], 60) { window.setFolder(big, expanded: $0 % 2 == 1) }
        window.setFolder(big, expanded: false); try await pause(600)
        try await time(["open"], 24) { _ in window.newTab(url: self.server.url("/page/new")) }
        try await time(["close shown"], 24) { _ in window.closeNode(window.selectedNodeID!) }
        print("TIMES " + lines.joined(separator: " | "))
        let out = URL(fileURLWithPath: try XCTUnwrap(env["MOTION_OUT"])).appending(path: "profile.csv")
        let said = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
        try (said + lines.map { "\(env["MOTION_TAG"] ?? "?")," + $0 + "\n" }.joined()).write(to: out, atomically: true, encoding: .utf8)
    }
}
