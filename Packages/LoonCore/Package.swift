// swift-tools-version: 6.0
// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import PackageDescription

let package = Package(
    name: "LoonCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "LoonCore", targets: ["LoonCore"]),
    ],
    targets: [
        // Durable, engine-independent browser state. Links only system libraries: SQLite, and
        // CryptoKit for the Arc import's stable IDs.
        .target(name: "LoonCore"),
        // Seeded random command generation shared by the property tests and the kill test helper.
        .target(name: "LoonCoreTestSupport", dependencies: ["LoonCore"]),
        // Child process the crash-durability test SIGKILLs mid-write.
        .executableTarget(name: "loon-core-stress", dependencies: ["LoonCore", "LoonCoreTestSupport"]),
        .testTarget(
            name: "LoonCoreTests",
            dependencies: ["LoonCore", "LoonCoreTestSupport", "loon-core-stress"]
        ),
    ]
)
