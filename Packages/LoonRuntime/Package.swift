// swift-tools-version: 6.0
// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import PackageDescription

let package = Package(
    name: "LoonRuntime",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "LoonRuntime", targets: ["LoonRuntime"]),
        .library(name: "LoonWebKit", targets: ["LoonWebKit"]),
    ],
    dependencies: [
        .package(path: "../LoonCore"),
    ],
    targets: [
        // Pure session-state cores, one file per machine (docs/state-machines.md), and the pure layout
        // functions the shell's views apply. Foundation, CoreGraphics' value types and LoonCore only: no
        // AppKit, no WebKit, no clocks and no randomness.
        .target(name: "LoonRuntime", dependencies: [.product(name: "LoonCore", package: "LoonCore")]),
        // The WebKit page rules Loon and Loon Living share.
        .target(name: "LoonWebKit", dependencies: ["LoonRuntime"]),
        .testTarget(name: "LoonRuntimeTests", dependencies: ["LoonRuntime"]),
    ]
)
