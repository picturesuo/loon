// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonRuntime
import XCTest
@testable import LoonBrowser

/// The app icon in the shell (docs/macos.md, "App icon"), as asked for: the icon follows the seasons, Beanie is
/// the bundle's icon, and Loon > App Icon, under About Loon, lets a person pin any of the eight. Nothing is
/// shown: the menu is read and its items are sent as a click would send them, and the Dock tile is replaced by
/// a recorder except where a test says so.
@MainActor
final class AppIconShellTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    /// What the rule reads from the system, as a test sets it.
    private var today = AppIconShellTests.date(2026, 10, 15)
    private var region: String? = "US"
    /// Every image a controller put in the Dock tile's place, oldest first.
    private var applied: [NSImage] = []
    @MainActor private final class Recorder { var changes = 0 }
    private let recorder = Recorder()
    /// How many times a controller said the app's icon image changed.
    private var changes: Int { recorder.changes }
    private var observer: NSObjectProtocol?

    override func setUp() async throws {
        try await super.setUp()
        NSApplication.shared.setActivationPolicy(.prohibited)
        suiteName = "loon-app-icon-tests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let recorder = self.recorder
        observer = NotificationCenter.default.addObserver(forName: AppIconController.didChangeNotification, object: nil,
                                                          queue: nil) { _ in
            // Posted on the main thread by the controller.
            MainActor.assumeIsolated { recorder.changes += 1 }
        }
    }

    override func tearDown() async throws {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        defaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    static func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    /// macOS/App/Icons in the source these tests were built from, or nil in a source copy without the artwork.
    static var artwork: URL? {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../App/Icons", directoryHint: .isDirectory)
            .standardizedFileURL
        return FileManager.default.fileExists(atPath: url.appending(path: "beanie.png").path(percentEncoded: false)) ? url : nil
    }

    /// A controller on this test's preferences, date and region, whose Dock tile is the recorder.
    private func makeController(icons: URL? = AppIconShellTests.artwork, choice: AppIcon.Choice? = nil,
                                stores: Bool = true) -> AppIconController {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let controller = AppIconController(
            defaults: stores ? defaults : nil, choice: choice, iconsDirectory: icons,
            environment: .init(now: { [unowned self] in self.today }, calendar: { utc },
                               regionCode: { [unowned self] in self.region }))
        controller.applyImage = { [unowned self] in self.applied.append($0) }
        return controller
    }

    private func submenu(_ controller: AppIconController) throws -> NSMenu {
        let menu = try XCTUnwrap(controller.makeMenuItem().submenu)
        controller.menuNeedsUpdate(menu)
        return menu
    }

    /// Sends a menu item as a click on it does.
    private func click(_ title: String, in menu: NSMenu, file: StaticString = #filePath, line: UInt = #line) throws {
        let item = try XCTUnwrap(menu.item(withTitle: title), "\(title) menu item", file: file, line: line)
        XCTAssertTrue(item.isEnabled, "\(title) is enabled", file: file, line: line)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item), file: file, line: line)
    }

    private func checked(_ menu: NSMenu) -> [String] { menu.items.filter { $0.state != .off }.map(\.title) }

    // MARK: The menu

    func testAppIconSubmenuSitsDirectlyUnderAboutAndAboutGoesThroughTheIconsOwner() throws {
        let controller = makeController()
        let app = try XCTUnwrap(MainMenu.make(appIcon: controller).items.first?.submenu)
        XCTAssertEqual(Array(app.items.map(\.title).prefix(3)), ["About Loon", "App Icon", ""])
        XCTAssertTrue(app.items[2].isSeparatorItem)
        let picker = try XCTUnwrap(app.items[1].submenu)
        controller.menuNeedsUpdate(picker)
        XCTAssertEqual(picker.items.first?.title, "Follow the Seasons")
        // About shows the icon the app shows now, so it goes through the icon's owner.
        XCTAssertTrue(app.items[0].target === controller)
        XCTAssertEqual(app.items[0].action, #selector(AppIconController.showAboutPanel(_:)))
    }

    /// Help > Acknowledgements opens the About panel, where the bundle's credits show, by the same path as About Loon.
    func testHelpAcknowledgementsOpensTheAboutPanelAsAboutLoonDoes() throws {
        let controller = makeController()
        let menu = MainMenu.make(appIcon: controller)
        let about = try XCTUnwrap(menu.items.first?.submenu?.item(withTitle: "About Loon"))
        let acknowledgements = try XCTUnwrap(menu.item(withTitle: "Help")?.submenu?.item(withTitle: "Acknowledgements"))
        XCTAssertTrue(acknowledgements.target === controller)
        XCTAssertTrue(acknowledgements.target === about.target)
        XCTAssertEqual(acknowledgements.action, about.action)
        XCTAssertTrue(acknowledgements.keyEquivalent.isEmpty, "Acknowledgements takes no shortcut")
    }

    func testMenuListsFollowTheSeasonsThenTheEightIconsWithTheirPictures() throws {
        let menu = try submenu(makeController(choice: .seasonal))
        XCTAssertEqual(menu.items.map(\.title),
                       ["Follow the Seasons", "Now: Autumn", "", "Spring", "Summer", "Autumn", "Winter",
                        "Classic", "Beanie", "Sailor", "Stargazer"])
        XCTAssertTrue(menu.items[2].isSeparatorItem)
        XCTAssertEqual(menu.items.compactMap { $0.representedObject as? String },
                       ["seasonal", "spring", "summer", "autumn", "winter", "classic", "beanie", "sailor", "stargazer"])
        for item in menu.items where !item.isSeparatorItem && !item.title.hasPrefix("Now:") {
            XCTAssertTrue(item.isEnabled, item.title)
            XCTAssertNotNil(item.action, item.title)
            XCTAssertTrue(item.keyEquivalent.isEmpty, "\(item.title) takes no shortcut")
        }
        guard Self.artwork != nil else { return }
        XCTAssertNil(menu.item(withTitle: "Follow the Seasons")?.image)
        for icon in AppIcon.allCases {
            let image = try XCTUnwrap(menu.item(withTitle: icon.displayName)?.image, icon.displayName)
            XCTAssertEqual(image.size, NSSize(width: 16, height: 16), icon.displayName)
            XCTAssertEqual(image.representations.map(\.pixelsWide), [32], "drawn for a Retina menu")
        }
        let pictures = try AppIcon.allCases.map { try XCTUnwrap(menu.item(withTitle: $0.displayName)?.image?.tiffRepresentation) }
        XCTAssertEqual(Set(pictures).count, 8, "each item's picture is its own icon's")
    }

    func testNowLineNamesTodaysIconAndShowsOnlyWhileFollowingTheSeasons() throws {
        let controller = makeController(choice: .seasonal)
        var menu = try submenu(controller)
        let now = try XCTUnwrap(menu.items.first { $0.title.hasPrefix("Now:") })
        XCTAssertEqual(menu.index(of: now), 1, "directly under Follow the Seasons")
        XCTAssertFalse(now.isEnabled)
        XCTAssertNil(now.action)

        // The line follows the date and the region without waiting for a notification.
        today = Self.date(2026, 12, 10)
        controller.menuNeedsUpdate(menu)
        XCTAssertEqual(menu.items[1].title, "Now: Winter")
        region = "AU"
        controller.menuNeedsUpdate(menu)
        XCTAssertEqual(menu.items[1].title, "Now: Summer")

        try click("Beanie", in: menu)
        menu = try submenu(controller)
        XCTAssertFalse(menu.items.contains { $0.title.hasPrefix("Now:") }, "no Now line while an icon is pinned")
        try click("Follow the Seasons", in: menu)
        XCTAssertEqual(try submenu(controller).items[1].title, "Now: Summer")
    }

    func testOneCheckmarkAtATimeAndChoosingStoresTheChoiceAndAppliesIt() throws {
        let controller = makeController()
        XCTAssertNil(defaults.string(forKey: "appIconChoice"), "nothing is stored until something is chosen")
        // The owner asked for the loon in the hat from the start.
        XCTAssertEqual(controller.choice, .pinned(.beanie), "Beanie is the default")
        XCTAssertEqual(checked(try submenu(controller)), ["Beanie"])

        for icon in AppIcon.allCases {
            try click(icon.displayName, in: try submenu(controller))
            XCTAssertEqual(defaults.string(forKey: "appIconChoice"), icon.id)
            XCTAssertEqual(controller.choice, .pinned(icon))
            XCTAssertEqual(controller.icon, icon, "applies at once")
            XCTAssertEqual(checked(try submenu(controller)), [icon.displayName], "one checkmark, on the pinned icon")
        }
        try click("Follow the Seasons", in: try submenu(controller))
        XCTAssertEqual(defaults.string(forKey: "appIconChoice"), "seasonal")
        XCTAssertEqual(controller.icon, .autumn)
        XCTAssertEqual(checked(try submenu(controller)), ["Follow the Seasons"])
    }

    func testStoredChoiceIsReadAtLaunchAndAnUnknownOneShowsBeanie() throws {
        defaults.set("sailor", forKey: "appIconChoice")
        let pinned = makeController()
        XCTAssertEqual(pinned.icon, .sailor)
        XCTAssertEqual(checked(try submenu(pinned)), ["Sailor"])

        defaults.set("toque", forKey: "appIconChoice")
        let unknown = makeController()
        XCTAssertEqual(unknown.choice, .pinned(.beanie))
        XCTAssertEqual(unknown.icon, .beanie)
        XCTAssertEqual(defaults.string(forKey: "appIconChoice"), "toque", "reading the preference never rewrites it")
    }

    /// The person's choice lives in the app's standard preferences, which here are the test runner's.
    func testAHiddenRunsChoiceStaysOutOfThePreferences() throws {
        let standard = UserDefaults.standard
        let earlier = standard.object(forKey: "appIconChoice")
        defer {
            if let earlier { standard.set(earlier, forKey: "appIconChoice") } else { standard.removeObject(forKey: "appIconChoice") }
        }
        standard.set("classic", forKey: "appIconChoice")
        let base = ["--background-check", "/tmp/r.json", "--data-dir", "/tmp/loon-x", "--app-icon-date", "2026-10-15",
                    "--app-icon-region", "US"]
        let unset = AppIconController(hiddenRun: try LaunchOptions.parse(base), iconsDirectory: nil)
        XCTAssertEqual(unset.choice, .pinned(.beanie), "the default, not the stored Classic")
        XCTAssertEqual(unset.icon, .beanie)
        let seasonal = AppIconController(hiddenRun: try LaunchOptions.parse(base + ["--app-icon", "seasonal"]), iconsDirectory: nil)
        XCTAssertEqual(seasonal.icon, .autumn)
        let pinned = AppIconController(hiddenRun: try LaunchOptions.parse(base + ["--app-icon", "sailor"]), iconsDirectory: nil)
        XCTAssertEqual(pinned.icon, .sailor, "the given choice, not the stored one")
        pinned.choose(.pinned(.stargazer))
        XCTAssertEqual(pinned.icon, .stargazer)
        XCTAssertEqual(standard.string(forKey: "appIconChoice"), "classic", "choosing in a hidden run stores nothing")
    }

    // MARK: Applying

    func testLaunchAppliesTheResolvedIconAndADayZoneClockOrRegionChangeResolvesItAgain() async throws {
        guard Self.artwork != nil else { throw XCTSkip("this source copy has no icon artwork") }
        let controller = makeController(choice: .seasonal)
        XCTAssertNil(controller.image, "nothing is applied before launch")
        controller.start()
        await controller.settle()
        XCTAssertEqual(controller.icon, .autumn)
        XCTAssertEqual(applied.count, 1)
        XCTAssertEqual(changes, 1)
        // 128 pt at 2x, the largest the Dock and the app switcher draw, and cheap to hand over.
        XCTAssertEqual(applied.last?.size, NSSize(width: 128, height: 128))
        XCTAssertEqual(applied.last?.representations.map(\.pixelsWide), [256])

        // The day changes with no season change: nothing is applied again.
        today = Self.date(2026, 11, 30)
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        await controller.settle()
        XCTAssertEqual(applied.count, 1)

        today = Self.date(2026, 12, 1)
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        XCTAssertEqual(controller.icon, .winter, "resolved as the day changes")
        await controller.settle()
        XCTAssertEqual(applied.count, 2)

        today = Self.date(2027, 3, 1)
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        XCTAssertEqual(controller.icon, .spring)
        await controller.settle()
        XCTAssertEqual(applied.count, 3)

        today = Self.date(2027, 6, 1)
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        XCTAssertEqual(controller.icon, .summer)
        await controller.settle()
        XCTAssertEqual(applied.count, 4)

        region = "NZ"
        NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        XCTAssertEqual(controller.icon, .winter, "June in the Southern Hemisphere")
        await controller.settle()
        XCTAssertEqual(applied.count, 5)
        XCTAssertEqual(changes, 5)
        XCTAssertEqual(Set(applied.map(ObjectIdentifier.init)).count, 5)
    }

    /// Intent: the icon looked wrong when very small, so each size is drawn on its own pixels and every place shows
    /// the nearest drawing; and Loon's Dock tile keeps macOS 26's rim and shadow while Loon runs, its windows not.
    func testEachPlaceDrawsTheNearestDrawingAndOnlyTheDockTileHasAnEdge() async throws {
        guard let artwork = Self.artwork else { throw XCTSkip("this source copy has no icon artwork") }
        func drawing(_ name: String) throws -> [UInt8] {
            let image = try XCTUnwrap(NSImage(contentsOf: artwork.appending(path: "\(name).png")), name)
            return try pixels(of: image, wide: XCTUnwrap(image.representations.first).pixelsWide)
        }
        let controller = makeController(choice: .pinned(.stargazer))
        controller.start()
        await controller.settle()
        let image = try XCTUnwrap(controller.image)
        for width in [64, 68, 128, 224] {
            XCTAssertEqual(try pixels(of: image, wide: width), try drawing("stargazer-\(width)"), "\(width) pixels wide")
        }
        let menu = try XCTUnwrap(submenu(controller).item(withTitle: "Stargazer")?.image)
        XCTAssertEqual(try pixels(of: menu, wide: 32), try drawing("stargazer-32"))
        let loaded = await controller.artwork(.stargazer, points: 76)
        let welcome = try XCTUnwrap(loaded)
        XCTAssertEqual(try pixels(of: welcome, wide: 152), try drawing("stargazer-152"))
        let tile = try XCTUnwrap(applied.last)
        if #available(macOS 26, *) {
            XCTAssertEqual(try pixels(of: tile, wide: 256), try drawing("stargazer-dock"))
        } else {
            XCTAssertEqual(try pixels(of: tile, wide: 256), try drawing("stargazer-256"))
        }
    }

    /// What a view shows of `image` when it covers a square `wide` pixels across.
    private func pixels(of image: NSImage, wide: Int) throws -> [UInt8] {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: wide, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: wide * 4, bitsPerPixel: 32)?.retagging(with: .sRGB))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        context.imageInterpolation = .high
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: wide, height: wide))
        return Array(UnsafeBufferPointer(start: try XCTUnwrap(rep.bitmapData), count: wide * wide * 4))
    }

    func testAPinnedIconIgnoresTheDate() async throws {
        guard Self.artwork != nil else { throw XCTSkip("this source copy has no icon artwork") }
        let controller = makeController()
        controller.start()
        controller.choose(.pinned(.stargazer))
        await controller.settle()
        XCTAssertEqual(applied.count, 1, "the launch's image was overtaken before it was shown")
        for month in 1...12 {
            today = Self.date(2027, month, 1)
            NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
            XCTAssertEqual(controller.icon, .stargazer)
        }
        await controller.settle()
        XCTAssertEqual(applied.count, 1)
        // Back to the seasons: the icon of the date at that moment.
        controller.choose(.seasonal)
        await controller.settle()
        XCTAssertEqual(controller.icon, .winter)
        XCTAssertEqual(applied.count, 2)
    }

    func testOnlyTheLastOfSeveralQuickChoicesIsShown() async throws {
        guard let artwork = Self.artwork else { throw XCTSkip("this source copy has no icon artwork") }
        let controller = makeController()
        controller.start()
        for icon in AppIcon.allCases { controller.choose(.pinned(icon)) }
        await controller.settle()
        XCTAssertEqual(controller.icon, .stargazer)
        XCTAssertEqual(applied.count, 1)
        let stargazer = try XCTUnwrap(NSImage(contentsOf: artwork.appending(path: "stargazer-256.png")))
        XCTAssertEqual(try pixels(of: XCTUnwrap(controller.image), wide: 256), try pixels(of: stargazer, wide: 256),
                       "the shown image is the last choice's artwork")
    }

    func testMissingOrUndecodableArtworkLeavesTheBundleIcon() async throws {
        let empty = FileManager.default.temporaryDirectory.appending(path: "loon-no-icons-\(UUID().uuidString)", directoryHint: .isDirectory)
        let broken = FileManager.default.temporaryDirectory.appending(path: "loon-bad-icons-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: broken) }
        for file in ["autumn", "autumn-dock"] + AppIconController.drawnPixels.map({ "autumn-\($0)" }) {
            try Data("not a png".utf8).write(to: broken.appending(path: "\(file).png"))
        }
        for icons in [empty, broken, nil] as [URL?] {
            defaults.removeObject(forKey: "appIconChoice")
            let controller = makeController(icons: icons, choice: .seasonal)
            controller.start()
            await controller.settle()
            XCTAssertEqual(controller.icon, .autumn, "the choice still resolves")
            XCTAssertNil(controller.image)
            XCTAssertEqual(BackgroundCheck.describeAppIcon(controller)["applied"] as? Bool, false)
        }
        XCTAssertEqual(applied.count, 0)
        XCTAssertEqual(changes, 0)
    }

    // MARK: In the app

    /// The page area's mark is the app's icon and follows it. This test uses the real Dock tile image
    /// (the test runner has no Dock tile) and puts the runner's own icon back.
    func testEmptyPageMarkShowsTheAppsIconAndFollowsAChange() async throws {
        guard Self.artwork != nil else { throw XCTSkip("this source copy has no icon artwork") }
        defer { NSApp.applicationIconImage = nil }
        let controller = makeController(choice: .pinned(.sailor), stores: false)
        controller.applyImage = AppIconController.setDockTileImage
        let before = StartView()
        XCTAssertTrue(before.mark.image === NSApp.applicationIconImage, "until an icon is chosen, the bundle's")
        controller.start()
        await controller.settle()
        let sailor = try XCTUnwrap(controller.image)
        XCTAssertTrue(before.mark.image === sailor, "a view made before the change follows it")
        let after = StartView(appIcon: controller)
        XCTAssertTrue(after.mark.image === sailor, "a view made now shows the artwork, not the Dock tile's image")

        controller.choose(.pinned(.beanie))
        await controller.settle()
        let beanie = try XCTUnwrap(controller.image)
        XCTAssertFalse(beanie === sailor)
        XCTAssertTrue(before.mark.image === beanie)
        XCTAssertTrue(after.mark.image === beanie)
    }

    func testAnOpenAboutPanelsIconFollowsAChange() throws {
        // A stand-in for the standard About panel, never shown: one image view among other views.
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        let view = NSImageView(image: NSImage(size: NSSize(width: 64, height: 64)))
        let box = NSView()
        box.addSubview(view)
        panel.contentView?.addSubview(NSTextField(labelWithString: "Loon"))
        panel.contentView?.addSubview(box)
        let new = NSImage(size: NSSize(width: 64, height: 64))
        AppIconController.show(new, inAboutPanel: panel)
        XCTAssertTrue(view.image === new)
    }

    // MARK: Hidden runs

    func testHiddenRunOptionsFixTheChoiceDateAndRegion() throws {
        let base = ["--background-check", "/tmp/r.json", "--data-dir", "/tmp/loon-x"]
        let plain = try LaunchOptions.parse(base)
        XCTAssertNil(plain.appIconChoice)
        XCTAssertNil(plain.appIconDate)
        XCTAssertNil(plain.appIconRegion)

        let fixed = try LaunchOptions.parse(base + ["--app-icon", "sailor", "--app-icon-date", "2026-10-15", "--app-icon-region", "au"])
        XCTAssertEqual(fixed.appIconChoice, .pinned(.sailor))
        XCTAssertEqual(fixed.appIconRegion, "AU")
        let local = Calendar(identifier: .gregorian)
        let parts = local.dateComponents([.year, .month, .day, .hour], from: try XCTUnwrap(fixed.appIconDate))
        XCTAssertEqual([parts.year, parts.month, parts.day, parts.hour], [2026, 10, 15, 12], "noon of that day, here")
        XCTAssertEqual(try LaunchOptions.parse(base + ["--app-icon", "seasonal"]).appIconChoice, .seasonal)
        XCTAssertEqual(try LaunchOptions.parse(base + ["--app-icon-date", "2024-02-29"]).appIconDate.map {
            local.dateComponents([.month, .day], from: $0).day
        }, 29)

        for bad in [["--app-icon", "toque"], ["--app-icon", "Beanie"], ["--app-icon"], ["--app-icon-date", "15/10/2026"],
                    ["--app-icon-date", "2026-13-01"], ["--app-icon-date", "2025-02-29"], ["--app-icon-date", "2026-10-15T08:00"],
                    ["--app-icon-date"], ["--app-icon-region", "Australia"], ["--app-icon-region", "A1"], ["--app-icon-region"]] {
            XCTAssertThrowsError(try LaunchOptions.parse(base + bad), "\(bad)")
        }
    }

    func testHiddenRunsControllerUsesTheGivenDateRegionAndChoiceAndReportsWhatItShowed() async throws {
        let base = ["--background-check", "/tmp/r.json", "--data-dir", "/tmp/loon-x"]
        func receipt(_ arguments: [String], icons: URL?) async throws -> [String: Any] {
            let controller = AppIconController(hiddenRun: try LaunchOptions.parse(base + arguments), iconsDirectory: icons)
            controller.applyImage = { [unowned self] in self.applied.append($0) }
            controller.start()
            await controller.settle()
            return BackgroundCheck.describeAppIcon(controller)
        }
        let south = try await receipt(["--app-icon-date", "2026-12-10", "--app-icon-region", "AU", "--app-icon", "seasonal"], icons: nil)
        XCTAssertEqual(south["choice"] as? String, "seasonal")
        XCTAssertEqual(south["icon"] as? String, "summer")
        XCTAssertEqual(south["southern"] as? Bool, true)
        XCTAssertEqual(south["applied"] as? Bool, false, "no artwork was given to this controller")
        XCTAssertNotNil(south["file"], "the bundle's icon is still reported")
        let pinned = try await receipt(["--app-icon-date", "2026-12-10", "--app-icon-region", "US", "--app-icon", "sailor"], icons: nil)
        XCTAssertEqual(pinned["choice"] as? String, "sailor")
        XCTAssertEqual(pinned["icon"] as? String, "sailor")
        XCTAssertEqual(pinned["southern"] as? Bool, false)

        guard let icons = Self.artwork else { return }
        let shown = try await receipt(["--app-icon-date", "2026-04-12", "--app-icon-region", "US", "--app-icon", "seasonal"], icons: icons)
        XCTAssertEqual(shown["icon"] as? String, "spring")
        XCTAssertEqual(shown["applied"] as? Bool, true)
    }
}
