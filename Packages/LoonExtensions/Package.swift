// swift-tools-version: 6.0
// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import PackageDescription

let package = Package(
    name: "LoonExtensions",
    platforms: [.macOS("15.4")],
    products: [
        .library(name: "LoonExtensions", targets: ["LoonExtensions"]),
    ],
    targets: [
        .target(name: "LoonExtensions"),
        .testTarget(
            name: "LoonExtensionsTests",
            dependencies: ["LoonExtensions"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
