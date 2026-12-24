// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The repository's scripts/check-proxy.py, run for one test on a loopback port of its choosing.
final class CheckProxy {
    let port: UInt16
    private let process = Process()
    private let folder: URL

    /// `resolve` maps a name to the address, or address and port, the proxy connects to, so a test can name loopback servers
    /// by names only the proxy can reach.
    init(allow hosts: [String], resolve: [String: String] = [:]) throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "check-proxy-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "scripts/check-proxy.py")
        let portFile = folder.appending(path: "port")
        process.executableURL = URL(filePath: "/usr/bin/python3")
        // path() percent-encodes, so "Application Support" would reach Python as "Application%20Support".
        process.arguments = ["-I", script.path(percentEncoded: false)] + hosts.flatMap { ["--allow", $0] }
            + resolve.sorted { $0.key < $1.key }.flatMap { ["--resolve", "\($0.key)=\($0.value)"] }
            + ["--log", folder.appending(path: "requests.log").path(percentEncoded: false),
               "--port-file", portFile.path(percentEncoded: false)]
        try process.run()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, process.isRunning {
            if let text = try? String(contentsOf: portFile, encoding: .utf8), let port = UInt16(text) {
                self.port = port
                return
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        let exited = !process.isRunning
        process.terminate()
        throw CocoaError(.executableLoad, userInfo: [NSLocalizedDescriptionKey:
            exited ? "check-proxy.py exited with status \(process.terminationStatus) before writing its port" : "check-proxy.py wrote no port within 10 s"])
    }

    /// One line per request, in the order the proxy decided them.
    var lines: [String] {
        ((try? String(contentsOf: folder.appending(path: "requests.log"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    func stop() {
        guard process.isRunning else { return }
        process.terminate()
        process.waitUntilExit()
    }

    deinit {
        stop()
        try? FileManager.default.removeItem(at: folder)
    }
}
