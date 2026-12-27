// swift-tools-version: 6.0
// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import PackageDescription

// The living web app (docs/living.md). It builds apart from the macOS package, so it links none of Loon's shell,
// Chromium, Sparkle or Arc code, and nothing here can end up in a Loon release.
let package = Package(
    name: "Living",
    platforms: [.macOS("15.4")],
    dependencies: [
        .package(path: "../Packages/LoonCore"),
        .package(path: "../Packages/LoonRuntime"),
    ],
    targets: [
        .executableTarget(name: "LoonLiving", dependencies: [
            .product(name: "LoonCore", package: "LoonCore"),
            .product(name: "LoonRuntime", package: "LoonRuntime"),
            .product(name: "LoonWebKit", package: "LoonRuntime"),
        ]),
        .testTarget(name: "LoonLivingTests", dependencies: ["LoonLiving"]),
    ],
    swiftLanguageModes: [.v6]
)
