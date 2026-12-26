// swift-tools-version:6.0
// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import PackageDescription

// The Chromium Embedded Framework distribution `scripts/fetch-cef.sh` links here: its headers, and the C++ wrapper
// library the bridge and the helper link statically. The framework itself is loaded at run time, never linked.
let cefFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(".cef").path
// CEF's own build settings for code that includes its headers and links its wrapper.
let cefCxxSettings: [CXXSetting] = [
    .headerSearchPath("../../.cef"),
    .unsafeFlags(["-fobjc-arc", "-fno-rtti", "-fno-exceptions", "-Wno-deprecated-declarations"]),
]
let cefLinkerSettings: [LinkerSetting] = [
    .unsafeFlags(["-L\(cefFolder)/build/libcef_dll_wrapper"]),
    .linkedLibrary("cef_dll_wrapper"),
]

let package = Package(
    name: "Loon",
    // WKWebExtension, which the extension host is built on, needs macOS 15.4.
    platforms: [.macOS("15.4")],
    products: [
        .executable(name: "Loon", targets: ["Loon"]),
        .library(name: "LoonBrowser", targets: ["LoonBrowser"]),
        .executable(name: "LoonHelper", targets: ["LoonHelper"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0"),
        .package(path: "../Packages/LoonCore"),
        .package(path: "../Packages/LoonExtensions"),
        .package(path: "../Packages/LoonRuntime"),
    ],
    targets: [
        .target(
            name: "LoonBrowser",
            dependencies: [
                .product(name: "LoonCore", package: "LoonCore"),
                .product(name: "LoonExtensions", package: "LoonExtensions"),
                .product(name: "LoonRuntime", package: "LoonRuntime"),
                .product(name: "LoonWebKit", package: "LoonRuntime"),
                .product(name: "Sparkle", package: "Sparkle"),
                "LoonChromium",
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .target(
            name: "LoonChromium",
            cxxSettings: cefCxxSettings,
            linkerSettings: cefLinkerSettings + [.linkedFramework("AppKit"), .linkedFramework("CoreServices")]
        ),
        // Every Chromium child process runs this program; the app bundles it as Loon Helper and its variants.
        .executableTarget(
            name: "LoonHelper",
            cxxSettings: cefCxxSettings + [.headerSearchPath("../LoonChromium")],
            linkerSettings: cefLinkerSettings
        ),
        .executableTarget(name: "Loon", dependencies: ["LoonBrowser"], linkerSettings: [
            .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
        ]),
        .testTarget(
            name: "LoonBrowserTests",
            dependencies: ["LoonBrowser", .product(name: "LoonCore", package: "LoonCore"),
                           .product(name: "LoonCoreTestSupport", package: "LoonCore"),
                           .product(name: "LoonExtensions", package: "LoonExtensions"),
                           .product(name: "LoonRuntime", package: "LoonRuntime"),
                           .product(name: "LoonWebKit", package: "LoonRuntime")],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6],
    cxxLanguageStandard: .cxx20
)
