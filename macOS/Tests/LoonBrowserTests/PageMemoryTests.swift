// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Darwin
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// What sleeping background pages saves, on synthetic offline pages: 4 text pages and 4 script-heavy ones, 1 on screen. Memory is each process's physical
/// footprint: the test process, the page processes WebKit names for its pages, its graphics process and the
/// network process it started. Sizes hold for these pages on one Mac, so the tests run only with
/// `LOON_MEMORY_OUT` set, which also receives every sample.
@MainActor
final class PageMemoryTests: ShellTestCase {
    private var out: URL!
    private var samples: [[String: Any]] = []
    private var timings: [String: [Double]] = [:]
    private var testName = ""
    private var started = Date()
    private var clock = Date(timeIntervalSinceReferenceDate: 800_000_000)
    /// Every page process this test's pages used: a slept page's process is counted until it exits.
    private var seenContent: Set<pid_t> = []
    private var pool: NSObject?
    private var activity: NSObjectProtocol?

    override var startsWithBlankTab: Bool { false }

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["LOON_MEMORY_OUT"], !path.isEmpty else {
            throw XCTSkip("set LOON_MEMORY_OUT to measure page memory")
        }
        // WebKit keeps a test's website data under the home folder: only a disposable one, as scripts/test.sh sets.
        // scripts/test.sh's home path can hold a double slash (TMPDIR ends in one), which NSHomeDirectory() drops.
        guard let home = environment["CFFIXED_USER_HOME"],
              URL(filePath: home).standardizedFileURL.path == URL(filePath: NSHomeDirectory()).standardizedFileURL.path,
              Bundle.main.bundleIdentifier != "io.github.picturesuo.loon" else {
            throw XCTSkip("run through scripts/test.sh, which gives the test a disposable home")
        }
        // Page processes are found through WebKit's private identifiers, which a later WebKit may drop.
        guard WKWebView.instancesRespond(to: NSSelectorFromString("_webProcessIdentifier")) else {
            throw XCTSkip("this WebKit does not name its page processes")
        }
        out = URL(filePath: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        testName = String(name.split(separator: " ").last?.dropLast() ?? "test")
        started = Date().addingTimeInterval(-0.5)
        // A hidden test app is otherwise napped, which stretches its waits.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: "page memory")
        try await super.setUp()
        browser.pageSleep.now = { [unowned self] in self.clock }
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        layout()
    }

    override func tearDown() async throws {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        // XCTest still tears down a test whose setUp skipped before the shell started; there is nothing to close.
        guard server != nil else { return }
        browser?.pageSleep.pressureChanged(underPressure: false)
        try await super.tearDown()
    }

    // MARK: The acceptance table

    /// Before: 456 MB and 8 page processes, and 60 s idle frees nothing. After: at most 120 MB and 1 page process
    /// within 45 s of a pressure warning. A slept page comes back with its address, history and scroll, ready
    /// within 300 ms, and switching between loaded pages stays at most 10 ms median.
    func testPressureSleepsBackgroundPagesAndTheyComeBack() async throws {
        let tabs = try await loadEightPages()
        let before = try await states(of: tabs)
        let loaded = snapshot("8 loaded, 1 on screen")
        XCTAssertEqual(loaded.pageProcesses, 8)
        timings["warm_switch_before"] = try await warmSwitches(tabs)
        clock += 3 * 60
        let start = ContinuousClock.now
        browser.pageSleep.pressureChanged(underPressure: true)
        var reading = loaded
        while ContinuousClock.now - start < .seconds(45) {
            try await pause(1)
            reading = snapshot("pressure +\(Int((ContinuousClock.now - start).components.seconds))s")
            if reading.pageProcesses == 1 && reading.totalMB <= 120 { break }
        }
        browser.pageSleep.pressureChanged(underPressure: false)
        XCTAssertEqual(reading.pageProcesses, 1, "one page process left within 45 s")
        XCTAssertLessThanOrEqual(reading.totalMB, 120, "at most 120 MB within 45 s")
        XCTAssertTrue(browser.liveTabs[tabs[0].nodeID] === tabs[0], "the page on screen stayed")

        var returns: [Double] = []
        for tab in tabs.dropFirst() {
            let begin = ContinuousClock.now
            window.select(node: tab.nodeID)
            layout()
            let fresh = try XCTUnwrap(window.selectedTab)
            XCTAssertFalse(fresh === tab, "\(tab.title) slept")
            try await wait("\(tab.title) to be ready", timeout: 30) { self.isReady(fresh) }
            returns.append(milliseconds(ContinuousClock.now - begin))
            let old = try XCTUnwrap(before[tab.nodeID])
            let now = try await state(of: fresh)
            XCTAssertEqual(now["url"] as? String, old["url"] as? String, "same address")
            XCTAssertEqual(now["historyLength"] as? Int, old["historyLength"] as? Int, "same history")
            XCTAssertEqual(now["scrollY"] as? Int, old["scrollY"] as? Int, "same scroll position")
        }
        timings["return_to_slept_page"] = returns
        XCTAssertLessThanOrEqual(median(returns), 300, "a slept page is ready again within 300 ms")
        snapshot("8 loaded again")
        let after = try await warmSwitches(window.tabs.filter { $0.webView != nil })
        timings["warm_switch_after"] = after
        XCTAssertLessThanOrEqual(median(after), 10, "switching between loaded pages stays at most 10 ms median")
        write()
    }

    /// After 30 minutes unseen the same 8 pages come down to at most 120 MB and 1 page process.
    func testPagesUnseenForThirtyMinutesSleep() async throws {
        _ = try await loadEightPages()
        let loaded = snapshot("8 loaded, 1 on screen")
        XCTAssertEqual(loaded.pageProcesses, 8)
        clock += 31 * 60
        browser.pageSleep.sleepUnseenPages()
        let start = ContinuousClock.now
        var reading = loaded
        while ContinuousClock.now - start < .seconds(45) {
            try await pause(1)
            reading = snapshot("unseen check +\(Int((ContinuousClock.now - start).components.seconds))s")
            if reading.pageProcesses == 1 && reading.totalMB <= 120 { break }
        }
        XCTAssertEqual(reading.pageProcesses, 1)
        XCTAssertLessThanOrEqual(reading.totalMB, 120)
        write()
    }

    /// Without pressure or a due timer nothing sleeps: opening, switching, idling and closing 8 pages three times
    /// comes back within 5 MB of the first cycle after each close.
    func testNothingSleepsWithoutATrigger() async throws {
        var closed: [Double] = []
        for cycle in 1...3 {
            let tabs = try await loadEightPages(cycle: cycle)
            snapshot("cycle \(cycle): 8 loaded")
            timings["warm_switch_cycle_\(cycle)"] = try await warmSwitches(tabs)
            for step in 1...4 {
                try await pause(15)
                browser.pageSleep.sleepUnseenPages()
                snapshot("cycle \(cycle): idle \(step * 15)s")
            }
            XCTAssertTrue(tabs.allSatisfy { browser.liveTabs[$0.nodeID] === $0 && $0.webView != nil }, "nothing slept")
            for tab in tabs { window.closeNode(tab.nodeID) }
            layout()
            try await pause(5)
            closed.append(snapshot("cycle \(cycle): closed +5s").totalMB)
        }
        for value in closed.dropFirst() {
            XCTAssertEqual(value, closed[0], accuracy: 5, "within 5 MB of cycle 1 after each close")
        }
        write()
    }

    /// 1,000 saved kept tabs in 50 folders, none shown: at most 6 MB and no page process.
    func testSavedTabsStartNoPage() async throws {
        try await pause(2)
        let empty = snapshot("empty library")
        let space = window.spaceID
        var commands: [Command] = []
        for folderIndex in 0..<50 {
            let folder = NodeID()
            commands.append(.createFolder(id: folder, title: "Folder \(folderIndex)", at: Location(.kept(space))))
            for tabIndex in 0..<20 {
                commands.append(.openTab(id: NodeID(), url: server.url("/memory/light/k\(folderIndex)-\(tabIndex)"),
                                         title: "Kept \(folderIndex)-\(tabIndex)", at: Location(.kept(space), parent: folder)))
            }
        }
        try browser.tryPerform(commands)
        layout()
        try await pause(3)
        let saved = snapshot("1000 saved kept tabs, none shown")
        XCTAssertEqual(saved.pageProcesses, 0)
        XCTAssertLessThanOrEqual(saved.totalMB - empty.totalMB, 6)
        write()
    }

    // MARK: Pages

    /// Opens 8 pages, alternating text and script-heavy ones; on each it scrolls and, on two, follows a link, so
    /// each leaves a scroll position and some a second history entry. The first stays on screen.
    private func loadEightPages(cycle: Int = 0) async throws -> [BrowserTab] {
        var tabs: [BrowserTab] = []
        for index in 0..<8 {
            let kind = index.isMultiple(of: 2) ? "light" : "heavy"
            let tab = try XCTUnwrap(window.newTab(url: server.url("/memory/\(kind)/c\(cycle)-\(index)")))
            try await wait("page \(index) to be ready", timeout: 60) { self.isReady(tab) }
            if index == 2 || index == 3 {
                let count = tab.committedNavigationCount
                try await js("document.getElementById('next').click()", in: tab)
                try await wait("page \(index)'s next page", timeout: 60) { tab.committedNavigationCount > count && self.isReady(tab) }
            }
            try await js("window.scrollTo(0, 2400)", in: tab)
            try await wait("history to save") { tab.sessionStateData != nil }
            tabs.append(tab)
        }
        window.select(node: tabs[0].nodeID)
        layout()
        try await pause(3)
        return tabs
    }

    private func isReady(_ tab: BrowserTab) -> Bool {
        !tab.isLoading && tab.committedNavigationCount > 0 && tab.title.hasSuffix("ready")
    }

    private func state(of tab: BrowserTab) async throws -> [String: Any] {
        let text = try await js("return window.memoryState()", in: tab) as? String ?? "{}"
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private func states(of tabs: [BrowserTab]) async throws -> [NodeID: [String: Any]] {
        var states: [NodeID: [String: Any]] = [:]
        for tab in tabs { states[tab.nodeID] = try await state(of: tab) }
        return states
    }

    /// Times selecting each loaded page twice: the shell's selection and the window's layout.
    private func warmSwitches(_ tabs: [BrowserTab]) async throws -> [Double] {
        var times: [Double] = []
        for _ in 0..<2 {
            for tab in tabs {
                let begin = ContinuousClock.now
                window.select(node: tab.nodeID)
                layout()
                times.append(milliseconds(ContinuousClock.now - begin))
                try await pause(0.3)
            }
        }
        window.select(node: tabs[0].nodeID)
        layout()
        return times
    }

    // MARK: Measuring

    struct Reading { var totalMB: Double; var pageProcesses: Int }

    @discardableResult
    private func snapshot(_ label: String) -> Reading {
        for tab in browser.liveTabs.values {
            if let pid = Self.privateNumber(tab.webView, "_webProcessIdentifier"), pid > 0 { seenContent.insert(pid_t(pid)) }
        }
        if let current = browser.liveTabs.values.compactMap(\.webView).first?.configuration.processPool { pool = current }
        let pages = seenContent.filter { Self.name($0).contains("WebContent") }
        let pageBytes = pages.compactMap(Self.footprint).reduce(0, +)
        let graphicsBytes = Self.privateNumber(pool, "_gpuProcessIdentifier").flatMap { Self.footprint(pid_t($0)) } ?? 0
        // The network process has no identifier WebKit names: it is the one started since this test began on
        // behalf of the same app as this process.
        let me = Self.responsible(getpid())
        let networkBytes = Self.webKitProcesses().filter {
            Self.name($0).contains("Networking") && Self.responsible($0) == me && (Self.startTime($0) ?? 0) >= started.timeIntervalSince1970
        }.compactMap(Self.footprint).reduce(0, +)
        let appBytes = Self.footprint(getpid()) ?? 0
        let total = Double(appBytes + pageBytes + graphicsBytes + networkBytes) / 1_048_576
        samples.append([
            "label": label, "totalMB": total, "appMB": Double(appBytes) / 1_048_576, "pagesMB": Double(pageBytes) / 1_048_576,
            "graphicsMB": Double(graphicsBytes) / 1_048_576, "networkMB": Double(networkBytes) / 1_048_576,
            "pageProcesses": pages.count, "liveTabs": browser.liveTabs.count,
            "pressureLevel": Self.pressureLevel, "wall": Date().timeIntervalSince1970,
        ])
        print(String(format: "page memory %@ %@: %.1f MB, %d page processes", testName, label, total, pages.count))
        write()
        return Reading(totalMB: total, pageProcesses: pages.count)
    }

    private func write() {
        let report: [String: Any] = ["test": testName, "samples": samples, "timingsMs": timings]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: out.appending(path: "\(testName).json"))
        }
    }

    private func layout() { window.window?.contentView?.layoutSubtreeIfNeeded() }

    private func pause(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }

    private func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return .infinity }
        return sorted.count.isMultiple(of: 2) ? (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2 : sorted[sorted.count / 2]
    }

    // MARK: Processes

    /// A number WebKit keeps behind a private property, read in tests only; nil where it is gone.
    private static func privateNumber(_ object: NSObject?, _ key: String) -> Int? {
        guard let object, object.responds(to: NSSelectorFromString(key)) else { return nil }
        return (object.value(forKey: key) as? NSNumber)?.intValue
    }

    private static func footprint(_ pid: pid_t) -> Int? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? Int(info.ri_phys_footprint) : nil
    }

    private static func name(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        proc_name(pid, &buffer, 256)
        return String(cString: buffer)
    }

    private static func startTime(_ pid: pid_t) -> Double? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6
    }

    private static func webKitProcesses() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        var pids = [pid_t](repeating: 0, count: Int(count) + 128)
        let filled = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        return pids.prefix(Int(max(filled, 0))).filter { $0 > 0 && name($0).hasPrefix("com.apple.WebKit") }
    }

    /// The app macOS holds responsible for `pid`: WebKit's helpers answer to the one that launched the test.
    private static func responsible(_ pid: pid_t) -> pid_t {
        typealias Responsible = @convention(c) (pid_t) -> pid_t
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        else { return -1 }
        return unsafeBitCast(symbol, to: Responsible.self)(pid)
    }

    private static var pressureLevel: Int {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        return Int(level)
    }
}
