// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Network

/// A loopback-only HTTP/1.1 server for deterministic engine tests.
///
/// It serves a fixed route table, closes every connection after one response,
/// and records each request path so tests can observe what the engine actually
/// fetched (for example, that a blocking rule kept a request off the wire).
final class LocalHTTPServer: @unchecked Sendable {
    struct Response: Sendable {
        var status: Int = 200
        var contentType: String = "text/html; charset=utf-8"
        var body: Data
        var headers: [String: String] = [:]

        static func html(_ string: String) -> Response {
            Response(body: Data(string.utf8))
        }

        static func javascript(_ string: String) -> Response {
            Response(contentType: "text/javascript; charset=utf-8", body: Data(string.utf8))
        }
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "loon.tests.http")
    private let lock = NSLock()
    private var routes: [String: Response]
    private var requested: [String] = []

    init(routes: [String: Response]) throws {
        self.routes = routes
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        parameters.acceptLocalOnly = true
        listener = try NWListener(using: parameters)
    }

    /// Starts listening and returns the base URL, for example `http://127.0.0.1:53123`.
    func start() async throws -> URL {
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = LockedFlag()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    if resumed.set() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if resumed.set() { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
            listener.start(queue: queue)
        }
        return URL(string: "http://127.0.0.1:\(port)")!
    }

    func stop() {
        listener.cancel()
    }

    func setRoute(_ path: String, _ response: Response) {
        lock.withLock { routes[path] = response }
    }

    /// Paths (without query) requested so far, in arrival order.
    var requestedPaths: [String] {
        lock.withLock { requested }
    }

    func requestCount(for path: String) -> Int {
        requestedPaths.filter { $0 == path }.count
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
                self.respond(to: head, on: connection)
            } else if isComplete || error != nil || buffer.count > 1_000_000 {
                connection.cancel()
            } else {
                self.receive(on: connection, buffer: buffer)
            }
        }
    }

    private func respond(to head: String, on connection: NWConnection) {
        let requestLine = head.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let parts = requestLine.split(separator: " ")
        let target = parts.count > 1 ? String(parts[1]) : "/"
        let path = String(target.split(separator: "?", maxSplits: 1).first ?? "/")
        let response: Response = lock.withLock {
            requested.append(path)
            return routes[path] ?? Response(status: 404, contentType: "text/plain", body: Data("not found".utf8))
        }
        var header = "HTTP/1.1 \(response.status) \(response.status == 200 ? "OK" : "Error")\r\n"
        header += "Content-Type: \(response.contentType)\r\n"
        header += "Content-Length: \(response.body.count)\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "Connection: close\r\n"
        for (name, value) in response.headers { header += "\(name): \(value)\r\n" }
        header += "\r\n"
        var payload = Data(header.utf8)
        payload.append(response.body)
        connection.send(content: payload, completion: .contentProcessed { _ in connection.cancel() })
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    /// Returns true only for the first caller.
    func set() -> Bool {
        lock.withLock {
            defer { value = true }
            return !value
        }
    }
}
