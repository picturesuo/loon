// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ImageIO
import LoonRuntime

/// The icon the running app shows (docs/macos.md, "App icon"). It owns the app-wide choice, resolves it
/// with `AppIcon`'s rule at launch and whenever the choice, the day, the time zone, the clock or the
/// region changes, and puts that icon's bundled artwork in the Dock tile. The bundle's own icon
/// (Beanie), which Finder and the Dock show while Loon is not running, is never changed.
@MainActor
final class AppIconController: NSObject, NSMenuDelegate {
    /// Posted, with the controller as its object, after the app's icon image changed.
    static let didChangeNotification = Notification.Name("LoonAppIconDidChange")

    /// The app's own: the choice in its preferences, the artwork in its bundle.
    static let shared = AppIconController()

    /// What the rule reads from the system. A hidden run and the tests fix them.
    struct Environment {
        var now: () -> Date = { Date() }
        var calendar: () -> Calendar = { .autoupdatingCurrent }
        var regionCode: () -> String? = { Locale.current.region?.identifier }
    }

    /// The Dock tile's image is 256 pt at 2x. AppKit redraws whatever it is given at twice its point size
    /// on the main thread, which took about 10 ms at this size and 40 to 240 ms for the 1024 pixel artwork
    /// at 512 or 1024 pt; the Dock and the app switcher draw an icon at 128 pt at most.
    static let tilePoints: CGFloat = 256
    static let menuImagePoints: CGFloat = 16

    private(set) var choice: AppIcon.Choice
    /// The icon the choice resolves to now.
    private(set) var icon: AppIcon
    /// The artwork the app shows, or nil while it still shows its bundle's icon: before the first image
    /// is ready, and for good in a build without the artwork.
    private(set) var image: NSImage?
    /// The icon `image` is the artwork of. It differs from `icon` while that one's artwork is being read,
    /// and for good when it is missing.
    private(set) var shownIcon: AppIcon?
    /// Puts an image in the Dock tile. Tests record it instead.
    var applyImage: @MainActor (NSImage) -> Void = AppIconController.setDockTileImage

    /// nil keeps the choice in memory only, as a hidden run must.
    private let defaults: UserDefaults?
    private let iconsDirectory: URL?
    private let environment: Environment
    /// The icon whose artwork was last asked for: shown, or still being read.
    private var requested: AppIcon?
    private var imageLoad: Task<Void, Never>?
    /// Counts the artwork reads, so only the latest one's image is shown.
    private var imageLoads = 0
    private var menuImages: [AppIcon: NSImage] = [:]
    private var menuImageLoad: Task<Void, Never>?
    /// Whether the menu was made: a hidden run has no menu, so it reads no menu images.
    private var hasMenu = false
    private weak var aboutPanel: NSWindow?

    /// `choice` nil reads the stored one. `iconsDirectory` holds `<icon id>.png` for each icon.
    init(defaults: UserDefaults? = .standard, choice: AppIcon.Choice? = nil,
         iconsDirectory: URL? = AppIconController.bundledIcons, environment: Environment = Environment()) {
        self.defaults = defaults
        self.iconsDirectory = iconsDirectory
        self.environment = environment
        let choice = choice ?? AppIcon.Choice(stored: defaults?.string(forKey: AppIcon.Choice.key))
        self.choice = choice
        icon = Self.resolve(choice, in: environment)
        super.init()
    }

    /// A hidden run's: the choice, date and region its options give (the default icon, now and the system's
    /// region otherwise), never the person's preference, which it neither reads nor writes.
    convenience init(hiddenRun options: LaunchOptions, iconsDirectory: URL? = AppIconController.bundledIcons) {
        var environment = Environment()
        if let date = options.appIconDate { environment.now = { date } }
        if let region = options.appIconRegion { environment.regionCode = { region } }
        self.init(defaults: nil, choice: options.appIconChoice ?? .default, iconsDirectory: iconsDirectory,
                  environment: environment)
    }

    static var bundledIcons: URL? { Bundle.main.resourceURL?.appending(path: "Icons", directoryHint: .isDirectory) }

    static func setDockTileImage(_ image: NSImage) { NSApp.applicationIconImage = image }

    /// Whether the rule counts the region as the Southern Hemisphere now.
    var isSouthern: Bool { AppIcon.isSouthern(regionCode: environment.regionCode()) }

    private static func resolve(_ choice: AppIcon.Choice, in environment: Environment) -> AppIcon {
        AppIcon.icon(for: choice, on: environment.now(), calendar: environment.calendar(),
                     isSouthern: AppIcon.isSouthern(regionCode: environment.regionCode()))
    }

    // MARK: Applying

    /// Shows the resolved icon and keeps it current. Called once, at launch, after the first window is
    /// made: the artwork is read in the background, and showing it takes the main thread about 10 ms.
    func start() {
        let center = NotificationCenter.default
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange,
                     NSLocale.currentLocaleDidChangeNotification] {
            center.addObserver(self, selector: #selector(systemChanged(_:)), name: name, object: nil)
        }
        refresh()
        if hasMenu { loadMenuImages() }
    }

    /// The system posts a day change on whichever thread it likes.
    @objc nonisolated private func systemChanged(_ notification: Notification) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { refresh() }
        } else {
            Task { @MainActor in self.refresh() }
        }
    }

    /// Stores the choice and shows its icon at once.
    func choose(_ choice: AppIcon.Choice) {
        self.choice = choice
        defaults?.set(choice.stored, forKey: AppIcon.Choice.key)
        refresh()
    }

    /// Resolves the choice again. When that gives another icon, its artwork is read and scaled off the
    /// main thread and then shown; a missing or unreadable image changes nothing, so the app keeps the
    /// icon it shows (its bundle's, until a first image was shown).
    func refresh() {
        icon = Self.resolve(choice, in: environment)
        guard icon != requested else { return }
        requested = icon
        guard let url = iconsDirectory?.appending(path: "\(icon.id).png") else { return }
        imageLoads += 1
        let load = imageLoads
        let wanted = icon
        imageLoad = Task { [weak self] in
            let image = await AppIconController.image(at: url, points: AppIconController.tilePoints, priority: .userInitiated)
            // A later choice or date may have asked for another icon meanwhile.
            guard let self, let image, self.imageLoads == load else { return }
            self.show(image, of: wanted)
        }
    }

    /// Returns once the artwork the last `refresh` asked for is shown, or was found missing, and the menu
    /// images being read are in.
    func settle() async {
        await imageLoad?.value
        await menuImageLoad?.value
    }

    private func show(_ image: NSImage, of icon: AppIcon) {
        self.image = image
        shownIcon = icon
        applyImage(image)
        if let aboutPanel, aboutPanel.isVisible { Self.show(image, inAboutPanel: aboutPanel) }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// The artwork at `url` decoded and scaled to a square of `pixels`, or nil when there is no image there.
    nonisolated static func bitmap(at url: URL, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let artwork = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(artwork, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        return context.makeImage()
    }

    /// The artwork at `url` as an image of `points` at 2x, decoded on a background thread.
    private static func image(at url: URL, points: CGFloat, priority: TaskPriority) async -> NSImage? {
        await Task.detached(priority: priority) { bitmap(at: url, pixels: Int(points * 2)) }.value.map { image($0, points: points) }
    }

    private static func image(_ bitmap: CGImage, points: CGFloat) -> NSImage {
        NSImage(cgImage: bitmap, size: NSSize(width: points, height: points))
    }

    // MARK: The menu

    /// The application menu's "App Icon" submenu. Its items are made when it opens.
    func makeMenuItem() -> NSMenuItem {
        let menu = NSMenu(title: "App Icon")
        menu.autoenablesItems = false
        menu.delegate = self
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        hasMenu = true
        return item
    }

    /// Follow the Seasons with today's icon under it, then the eight icons; a checkmark on the choice.
    func menuNeedsUpdate(_ menu: NSMenu) {
        // Today's icon, even if the day changed while the Mac slept through the notification.
        refresh()
        menu.removeAllItems()
        func item(_ title: String, _ choice: AppIcon.Choice) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(chooseFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.stored
            item.state = choice == self.choice ? .on : .off
            return item
        }
        menu.addItem(item("Follow the Seasons", .seasonal))
        if choice == .seasonal {
            let now = NSMenuItem(title: "Now: \(icon.displayName)", action: nil, keyEquivalent: "")
            now.attributedTitle = NSAttributedString(string: now.title,
                                                     attributes: [.font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize)])
            now.isEnabled = false
            menu.addItem(now)
        }
        menu.addItem(.separator())
        for icon in AppIcon.allCases {
            let entry = item(icon.displayName, .pinned(icon))
            entry.image = menuImage(for: icon)
            menu.addItem(entry)
        }
    }

    /// The submenu holds no shortcut, so a key press never needs its items made.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool {
        false
    }

    @objc private func chooseFromMenu(_ sender: NSMenuItem) {
        guard let stored = sender.representedObject as? String else { return }
        choose(AppIcon.Choice(stored: stored))
    }

    /// The icon's artwork at menu size; read here only when the menu opens before `loadMenuImages` got to it.
    private func menuImage(for icon: AppIcon) -> NSImage? {
        if let image = menuImages[icon] { return image }
        guard let url = iconsDirectory?.appending(path: "\(icon.id).png"),
              let bitmap = Self.bitmap(at: url, pixels: Int(Self.menuImagePoints * 2)) else { return nil }
        let image = Self.image(bitmap, points: Self.menuImagePoints)
        menuImages[icon] = image
        return image
    }

    /// `icon`'s artwork as an image of `points`, read in the background; nil in a build without it.
    func artwork(_ icon: AppIcon, points: CGFloat) async -> NSImage? {
        guard let url = iconsDirectory?.appending(path: "\(icon.id).png") else { return nil }
        return await Self.image(at: url, points: points, priority: .userInitiated)
    }

    /// Reads the eight menu images in the background, so the submenu opens without decoding artwork.
    private func loadMenuImages() {
        guard menuImageLoad == nil, let iconsDirectory else { return }
        menuImageLoad = Task { [weak self] in
            for icon in AppIcon.allCases {
                let image = await AppIconController.image(at: iconsDirectory.appending(path: "\(icon.id).png"),
                                                          points: AppIconController.menuImagePoints, priority: .utility)
                guard let self else { return }
                if let image, self.menuImages[icon] == nil { self.menuImages[icon] = image }
            }
        }
    }

    // MARK: About

    /// The standard About panel with the icon the app shows now. Its default is the bundle's icon, which
    /// does not follow the Dock tile.
    @objc func showAboutPanel(_ sender: Any?) {
        let known = Set(NSApp.windows.map(ObjectIdentifier.init))
        NSApp.orderFrontStandardAboutPanel(options: image.map { [.applicationIcon: $0] } ?? [:])
        // AppKit hands out no reference to the panel; it is the window this call added, and is reused.
        if let panel = NSApp.windows.first(where: { !known.contains(ObjectIdentifier($0)) }) { aboutPanel = panel }
    }

    /// Shows `image` in an About panel that is already open; its one image view is the app's icon.
    static func show(_ image: NSImage, inAboutPanel panel: NSWindow) {
        func imageViews(in view: NSView) -> [NSImageView] {
            ((view as? NSImageView).map { [$0] } ?? []) + view.subviews.flatMap(imageViews)
        }
        panel.contentView.map(imageViews)?.forEach { $0.image = image }
    }
}
