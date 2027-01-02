// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import Foundation
import ImageIO
import Network
import Security
import Synchronization
import UniformTypeIdentifiers

/// A deterministic HTTP/1.1 server on 127.0.0.1 with fixed pages for shell tests, or, given an identity,
/// an HTTPS one with the routes a test names. One request per connection; every request is recorded with
/// its method, body and headers.
final class FixtureServer: Sendable {
    struct Request: Sendable {
        var path: String
        var query: String?
        var cookie: String?
        var authorization: String?
        var host: String? = nil
        var referer: String? = nil
        var userAgent: String? = nil
        var method = "GET"
        var body = ""
        /// Every header, its name in lowercase.
        var headers: [String: String] = [:]
    }
    typealias Routes = @Sendable (_ path: String) -> Route?
    /// Answers a whole request, for a stand-in service whose answer depends on the body.
    typealias Answer = @Sendable (_ request: Request) -> Route?

    private let listener: NWListener
    private let queue = DispatchQueue(label: "loon.fixture-server")
    final class RequestLog: Sendable {
        let entries = Mutex<[Request]>([])
        /// Responses paused after their first bytes, released by the test (`release`). Stopping and
        /// registering share this lock, so no hold appears after `stop`.
        let held = Mutex(Holds())
        /// Held responses whose client closed the connection before the test released them, with how long
        /// after this connection's first bytes went out the close was seen (nil if they never went out).
        let abandoned = Mutex<[String: Duration?]>([:])
    }
    struct Hold {
        let connection: NWConnection
        let rest: Data
        var sentAt: ContinuousClock.Instant?
    }
    struct Holds {
        var stopped = false
        var entries: [String: Hold] = [:]
    }

    private let log = RequestLog()
    let port: UInt16
    let scheme: String

    /// With `identity`, connections speak TLS. `routes` answers every path, or `answer` every whole request (nil is a
    /// 404); without either, the fixed pages of `route(path:query:cookie:authorization:)` answer. `port` asks for that
    /// port.
    init(identity: SecIdentity? = nil, port: UInt16? = nil, routes: Routes? = nil, answer: Answer? = nil) throws {
        let answer: Answer? = answer ?? routes.map { routes in { @Sendable request in routes(request.path) } }
        let parameters: NWParameters
        if let identity {
            let tls = NWProtocolTLS.Options()
            guard let local = sec_identity_create(identity) else { throw URLError(.clientCertificateRejected) }
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, local)
            parameters = NWParameters(tls: tls)
        } else {
            parameters = .tcp
        }
        scheme = identity == nil ? "http" : "https"
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        let failure = Mutex<NWError?>(nil)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let error): failure.withLock { $0 = error }; ready.signal()
            default: break
            }
        }
        let log = self.log
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            FixtureServer.receive(on: connection, buffer: Data(), log: log, answer: answer)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
        if let error = failure.withLock({ $0 }) { throw error }
        guard let port = listener.port?.rawValue else { throw URLError(.cannotFindHost) }
        self.port = port
    }

    /// Ends the listener and every response still held, so no connection outlives the test. It runs on the
    /// queue every connection callback runs on, so it never falls between a hold's registration and the
    /// handler and header send that follow it.
    func stop() {
        queue.sync {
            listener.cancel()
            let ending = log.held.withLock { held in
                held.stopped = true
                defer { held.entries.removeAll() }
                return held.entries.values.map(\.connection)
            }
            ending.forEach(Self.end)
        }
    }

    private static func end(_ connection: NWConnection) {
        connection.stateUpdateHandler = nil
        connection.cancel()
    }

    var base: URL { URL(string: "\(scheme)://127.0.0.1:\(port)")! }
    func url(_ path: String) -> URL { URL(string: "\(scheme)://127.0.0.1:\(port)\(path)")! }

    var requests: [Request] { log.entries.withLock { $0 } }
    func count(_ path: String) -> Int { requests.filter { $0.path == path }.count }

    /// Whether a response paused under `key` has reached the point where it waits.
    func isHolding(_ key: String) -> Bool { log.held.withLock { $0.entries[key] != nil } }

    /// Whether a response paused under `key` has sent its first bytes, the moment `abandonedAfter` counts from.
    func sentFirstBytes(_ key: String) -> Bool { log.held.withLock { $0.entries[key]?.sentAt != nil } }

    /// Whether the client closed a response paused under `key` before it was released.
    func wasAbandoned(_ key: String) -> Bool { log.abandoned.withLock { $0[key] != nil } }

    /// How long after a response paused under `key` sent its first bytes the client closed it; nil when
    /// it was not abandoned or its first bytes never went out.
    func abandonedAfter(_ key: String) -> Duration? { log.abandoned.withLock { $0[key] ?? nil } }

    /// Sends the rest of a paused response and ends it; false when nothing was paused under `key`, because
    /// it never got there, the client closed it first, or it was already released.
    /// On the connections' queue, like `stop`, so the rest never goes out before the held header.
    @discardableResult func release(_ key: String) -> Bool {
        queue.sync {
            guard let hold = log.held.withLock({ $0.entries.removeValue(forKey: key) }) else { return false }
            let connection = hold.connection
            connection.stateUpdateHandler = nil
            connection.send(content: hold.rest, completion: .contentProcessed { _ in connection.cancel() })
            return true
        }
    }

    // MARK: Connection handling

    private static func receive(on connection: NWConnection, buffer: Data, log: RequestLog, answer: Answer?) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            if let headEnd = buffer.range(of: Data("\r\n\r\n".utf8)),
               buffer.count - headEnd.upperBound >= bodyLength(head: buffer[..<headEnd.lowerBound]) {
                let head = String(decoding: buffer[..<headEnd.lowerBound], as: UTF8.self)
                let body = String(decoding: buffer[headEnd.upperBound...], as: UTF8.self)
                let (response, hold) = handle(head: head, body: body, log: log, answer: answer)
                if let hold {
                    let (accepted, displaced) = log.held.withLock { held -> (Bool, NWConnection?) in
                        guard !held.stopped else { return (false, nil) }
                        let earlier = held.entries[hold.key]?.connection
                        held.entries[hold.key] = Hold(connection: connection, rest: hold.rest)
                        return (true, earlier)
                    }
                    displaced.map(end)
                    guard accepted else { return end(connection) }
                    connection.stateUpdateHandler = { state in
                        switch state {
                        case .failed, .cancelled: abandon(hold.key, on: connection, log: log)
                        default: break
                        }
                    }
                    connection.send(content: response, completion: .contentProcessed { error in
                        guard error == nil else { return }
                        log.held.withLock { held in
                            if held.entries[hold.key]?.connection === connection { held.entries[hold.key]?.sentAt = .now }
                        }
                    })
                    // A client that drops the request closes or resets its side; a pending read is what
                    // sees that, since the local state can stay ready.
                    watchForClose(of: connection, key: hold.key, log: log)
                } else {
                    connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                }
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                receive(on: connection, buffer: buffer, log: log, answer: answer)
            }
        }
    }

    private static func watchForClose(of connection: NWConnection, key: String, log: RequestLog) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, isComplete, error in
            if isComplete || error != nil { abandon(key, on: connection, log: log) } else { watchForClose(of: connection, key: key, log: log) }
        }
    }

    /// Records `key` as abandoned only while this connection still holds it: `release` takes the key out
    /// before ending the connection itself, and a later request may hold the same key on another one.
    private static func abandon(_ key: String, on connection: NWConnection, log: RequestLog) {
        let closedAt = ContinuousClock.now
        let mine = log.held.withLock { held -> Hold? in
            guard let entry = held.entries[key], entry.connection === connection else { return nil }
            return held.entries.removeValue(forKey: key)
        }
        guard let mine else { return }
        log.abandoned.withLock { $0[key] = mine.sentAt.map { closedAt - $0 } }
        end(connection)
    }

    private static func bodyLength(head: Data) -> Int {
        String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
            .first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
    }

    private static func handle(head: String, body: String, log: RequestLog, answer: Answer?) -> (Data, hold: (key: String, rest: Data)?) {
        let lines = head.components(separatedBy: "\r\n")
        let target = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let components = URLComponents(string: target)
        let path = components?.path ?? "/"
        let query = components?.percentEncodedQuery
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 { headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces) }
        }
        let cookie = headers["cookie"], authorization = headers["authorization"]
        let request = Request(path: path, query: query, cookie: cookie, authorization: authorization,
                              host: headers["host"], referer: headers["referer"], userAgent: headers["user-agent"],
                              method: lines.first?.split(separator: " ").first.map(String.init) ?? "GET", body: body,
                              headers: headers)
        log.entries.withLock { $0.append(request) }
        let route = answer.map { $0(request) ?? Route(status: "404 Not Found", body: Data()) }
            ?? Self.route(path: path, query: query, cookie: cookie, authorization: authorization)
        var head = "HTTP/1.1 \(route.status)\r\nConnection: close\r\n"
        if route.sendsLength { head += "Content-Length: \(route.declaredLength ?? route.body.count)\r\n" }
        // Pages are no-store so each load reaches the server; a route that names its own caching keeps it.
        if !route.headers.contains(where: { $0.0.lowercased() == "cache-control" }) { head += "Cache-Control: no-store\r\n" }
        for (name, value) in route.headers { head += "\(name): \(value)\r\n" }
        var data = Data((head + "\r\n").utf8)
        guard let holdKey = route.holdKey else {
            data.append(route.body)
            return (data, nil)
        }
        if route.holdsHead { return (Data(), (holdKey, data + route.body)) }
        let first = min(route.holdAfter, route.body.count)
        data.append(route.body.prefix(first))
        return (data, (holdKey, Data(route.body.dropFirst(first))))
    }

    struct Route {
        var status = "200 OK"
        var headers: [(String, String)] = [("Content-Type", "text/html; charset=utf-8")]
        var body: Data
        /// Content-Length when it differs from the body, so the connection ends mid-file.
        var declaredLength: Int?
        /// False sends no Content-Length: the body ends when the connection does.
        var sendsLength = true
        /// Pause after `holdAfter` body bytes until the test calls `release(holdKey)`.
        var holdKey: String?
        var holdAfter = 0
        /// Pause before the status line instead, so the client has only sent its request.
        var holdsHead = false
    }

    static func attachment(name: String, body: Data) -> Route {
        var route = Route(body: body)
        route.headers = [("Content-Type", "application/octet-stream"),
                         ("Content-Disposition", "attachment; filename=\"\(name)\"")]
        return route
    }

    /// A one-page PDF whose document info names `title`.
    static func pdf(title: String) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle: title] as CFDictionary)
        else { return Data() }
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// A 4 by 4 JPEG whose Exif says it was taken at `stamp`.
    static func photo(takenAt stamp: String) -> Data {
        let data = NSMutableData()
        guard let image = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage(),
              let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { return Data() }
        CGImageDestinationAddImage(destination, image,
                                   [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: stamp]] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    static func page(_ title: String, _ body: String = "", script: String = "") -> Data {
        Data("""
        <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title>
        <style>
        body { font: 15px -apple-system, sans-serif; margin: 40px; color: #222; background: #fbfbfa; }
        h1 { font-weight: 600; }
        button, a.big { display: block; width: 100%; height: 60vh; font-size: 20px; }
        </style></head>
        <body><h1>\(title)</h1>\(body)<script>\(script)</script></body></html>
        """.utf8)
    }

    /// /memory/light/NAME or /memory/heavy/NAME: the memory tests' synthetic pages. Both are 400 paragraphs of
    /// text with a form and a link to /memory/light/NAME-next; a heavy page's script also holds 40 MB of numbers,
    /// 60,000 small objects and 3,000 rows, draws a 1024 by 1024 canvas and ticks every second. Each page's title
    /// ends in "ready" once its script has run, and `memoryState()` reports its address, scroll and history.
    static func memoryPage(path: String) -> Route {
        let parts = path.split(separator: "/").map(String.init)
        let heavy = parts.count > 1 && parts[1] == "heavy"
        let name = parts.count > 2 ? parts[2] : "x"
        let label = heavy ? "Heavy \(name)" : "Light \(name)"
        let heavyScript = heavy ? """
            window.buffers = [];
            for (let k = 0; k < 40; k++) { const a = new Float64Array(131072); a.fill(k + 0.5); window.buffers.push(a); }
            window.objects = [];
            for (let i = 0; i < 60000; i++) window.objects.push({ i: i, name: 'n' + i, tags: [i % 7, i % 11] });
            const list = document.getElementById('list');
            const rows = document.createDocumentFragment();
            for (let i = 0; i < 3000; i++) { const d = document.createElement('div'); d.className = 'row'; d.textContent = 'Row ' + i; rows.appendChild(d); }
            list.appendChild(rows);
            const context = document.getElementById('canvas').getContext('2d');
            for (let i = 0; i < 600; i++) { context.fillStyle = 'hsl(' + (i % 360) + ',60%,50%)'; context.fillRect((i * 37) % 1000, (i * 53) % 1000, 40, 40); }
            setInterval(function () { window.ticks = (window.ticks || 0) + 1; }, 1000);
            """ : ""
        let paragraphs = (0..<400).map { "<p>Paragraph \($0) of \(label). A steady line of ordinary text for scrolling.</p>" }.joined()
        return Route(body: Data("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(label)</title>
            <style>body{font:15px -apple-system,sans-serif;margin:40px;color:#222;background:#fbfbfa}
            input,textarea{display:block;width:420px;margin:8px 0}.row{height:14px;font-size:11px}</style></head>
            <body><h1>\(label)</h1>
            <form onsubmit="return false"><input id="draft"><textarea id="notes" rows="3"></textarea></form>
            <a id="next" href="/memory/light/\(name)-next">next</a>
            \(heavy ? "<canvas id=\"canvas\" width=\"1024\" height=\"1024\"></canvas><div id=\"list\"></div>" : "")
            \(paragraphs)
            <script>
            \(heavyScript)
            window.memoryState = function () {
              return JSON.stringify({ url: location.href, scrollY: Math.round(window.scrollY), historyLength: history.length });
            };
            document.title = '\(label) ready';
            </script></body></html>
            """.utf8))
    }

    static func route(path: String, query: String?, cookie: String?, authorization: String? = nil) -> Route {
        let escapedCookie = (cookie ?? "none").replacingOccurrences(of: "<", with: "&lt;")
        switch path {
        case "/":
            return Route(body: page("Fixture Home", "<p>Local fixture server for Loon tests.</p>"))
        case "/field-notes":
            // An article whose site logo, a teal square from 16 to 112 points, holds the top-left corner, as many
            // sites' logos do.
            return Route(body: Data("""
                <!doctype html><html><head><meta charset="utf-8"><title>Atlas field notes</title>
                <style>
                body { font: 15px -apple-system, sans-serif; margin: 0; color: #222; background: #fff; }
                header { display: flex; align-items: center; gap: 14px; padding: 16px; }
                #logo { width: 96px; height: 96px; border-radius: 14px; background: #0a7d74; color: #fff;
                        font: 700 44px -apple-system, sans-serif; display: flex; align-items: center; justify-content: center; }
                header span { font-size: 26px; font-weight: 600; }
                main { padding: 0 16px; max-width: 640px; }
                </style></head><body>
                <header><div id="logo">A</div><span>Atlas</span></header>
                <main><h1>Field notes from the coast</h1>
                <p>Three days of tide tables, bird counts and the path along the cliffs.</p>
                <p>The first day began at the harbour before sunrise.</p></main>
                </body></html>
                """.utf8))
        case let path where path.hasPrefix("/memory/"):
            return memoryPage(path: path)
        case let path where path.hasPrefix("/long/"):
            // A page tall enough to scroll, with a text field and a link to a second page on the same site.
            let name = String(path.dropFirst("/long/".count))
            let paragraphs = (0..<300).map { "<p>Line \($0) of long page \(name).</p>" }.joined()
            return Route(body: page("Long \(name)", "<input id=\"field\"><a id=\"next\" href=\"/long/\(name)-next\">next</a>\(paragraphs)"))
        case "/framed-input":
            // localhost and 127.0.0.1 are different sites, so the frame is cross-site.
            return Route(body: page("Framed input", "<iframe id=\"inner\" src=\"http://localhost:\(query ?? "")/frame-input\"></iframe>"))
        case "/frame-input":
            // Text arrives in the frame's field with no key press, as a paste or drop does.
            return Route(body: page("Frame input", "<input id=\"field\">", script: """
                const field = document.getElementById('field');
                field.value = 'pasted';
                field.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertFromPaste', data: 'pasted' }));
                """))
        case let path where path.hasPrefix("/ticking/"):
            // Asks for /tick/NAME four times a second while its timers run, so the log shows when it is suspended.
            let name = String(path.dropFirst("/ticking/".count))
            return Route(body: page("Ticking \(name)", "<input id=\"field\">", script: """
                setInterval(() => { fetch('/tick/\(name)').catch(() => {}); }, 250);
                """))
        case let path where path.hasPrefix("/tick/"):
            return Route(body: Data())
        case "/silence.wav":
            // One second of silence with an audio track: 8 kHz, 8-bit mono PCM at the midpoint, so WebKit plays it as
            // sound and a test makes no noise.
            let samples = [UInt8](repeating: 128, count: 8_000)
            func le32(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
            func le16(_ v: UInt16) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
            let header: [UInt8] = Array("RIFF".utf8) + le32(UInt32(36 + samples.count)) + Array("WAVEfmt ".utf8)
                + le32(16) + le16(1) + le16(1) + le32(8_000) + le32(8_000) + le16(1) + le16(8)
                + Array("data".utf8) + le32(UInt32(samples.count))
            var route = Route(body: Data(header + samples))
            route.headers = [("Content-Type", "audio/wav")]
            return route
        case let path where path.hasPrefix("/media-loop/"):
            // A looping silent clip that starts on a click (a user gesture).
            let name = String(path.dropFirst("/media-loop/".count))
            return Route(body: page("Media \(name)", "<button id=\"play\" onclick=\"document.getElementById('clip').play()\">Play</button>"
                                    + "<audio id=\"clip\" src=\"/silence.wav\" loop></audio>"))
        case "/film.mp4", "/film-upright.mp4", "/film-long.mp4":
            // Four seconds of a moving square with a silent sound track, H.264 and AAC, made with ffmpeg for Loon; the
            // same film on its side; and thirty seconds of it, for skipping ten seconds each way.
            let name = ["/film.mp4": "film-with-sound-track", "/film-upright.mp4": "film-with-sound-track-upright"][path]
                ?? "film-long-with-sound-track"
            guard let file = Bundle.module.url(forResource: "Fixtures/\(name).mp4", withExtension: nil),
                  let film = try? Data(contentsOf: file) else { return Route(status: "404 Not Found", body: Data()) }
            return Route(headers: [("Content-Type", "video/mp4")], body: film)
        case let path where path.hasPrefix("/film/"):
            // The film with buttons of the page's own: Play and full screen. NAME "forbids" keeps the video in the page;
            // "starts" plays by itself; "framed" and "shadow" have it in a frame of another origin and in a shadow root, and a click on "box" plays it. A
            // blob, since this server answers no byte ranges.
            let name = String(path.dropFirst("/film/".count))
            let source = "fetch('/film.mp4').then(answer => answer.blob()).then(film => { video.src = URL.createObjectURL(film); });"
            if name == "inner" {
                return Route(body: Data("""
                    <style>body{margin:0}</style><video id="video" loop playsinline width="480" height="270"></video>
                    <script>\(source) onclick = () => video.play();</script>
                    """.utf8))
            }
            if name == "framed" || name == "shadow" {
                let box = name == "shadow" ? "<div id=\"box\"></div>"
                    : "<iframe id=\"box\" style=\"border:0;width:480px;height:270px\" allow=\"autoplay\"></iframe>"
                return Route(body: page("Film \(name)", box, script: name == "shadow" ? """
                    const video = document.createElement('video');
                    video.width = 480; video.height = 270; video.loop = true; video.playsInline = true; video.style.display = 'block';
                    box.attachShadow({ mode: 'open' }).append(video);
                    \(source) box.onclick = () => video.play();
                    """ : """
                    box.src = location.href.replace('127.0.0.1', 'localhost').replace('framed', 'inner');
                    """))
            }
            return Route(body: page("Film \(name)", """
                <video id="film" loop playsinline width="480" height="270" \(name == "forbids" ? "disablepictureinpicture" : "")></video>
                <button id="play" style="height: 60px" onclick="film.play()">Play</button>
                <button id="full" style="height: 60px" onclick="film.requestFullscreen()">Full screen</button>
                """, script: """
                fetch('/film.mp4').then(answer => answer.blob()).then(film => {
                  const video = document.getElementById('film');
                  video.src = URL.createObjectURL(film);
                  if ('\(name)' === 'starts') video.play();
                });
                """))
        case let path where path.hasPrefix("/autoplay/"):
            // A muted clip that plays by itself, as sites with a video do; both engines let a muted one.
            let name = String(path.dropFirst("/autoplay/".count))
            return Route(body: page("Autoplay \(name)", "<video id=\"clip\" src=\"/silence.wav\" muted loop playsinline></video>",
                                    script: "document.getElementById('clip').play();"))
        case let path where path.hasPrefix("/reported-clip/"):
            // The silent clip, asking for /playing/NAME?<ms since 1970> every 20 ms while it plays. A worker keeps the
            // time, because a page out of view runs its own timers late.
            let name = String(path.dropFirst("/reported-clip/".count))
            return Route(body: page("Clip \(name)", "<button id=\"play\" onclick=\"document.getElementById('clip').play()\">Play</button>"
                                    + "<audio id=\"clip\" src=\"/silence.wav\" loop></audio>", script: """
                const clip = document.getElementById('clip');
                const clock = new Worker(URL.createObjectURL(new Blob(['setInterval(() => postMessage(0), 20)'])));
                clock.onmessage = () => { if (!clip.paused) fetch('/playing/\(name)?' + Date.now()); };
                """))
        case "/web-audio":
            // An oscillator through Web Audio, far below hearing, started on a click; no media element plays.
            return Route(body: page("Web Audio", "<button id=\"play\">Play</button>", script: """
                document.getElementById('play').onclick = () => {
                  const context = new AudioContext();
                  const tone = context.createOscillator();
                  const gain = context.createGain();
                  gain.gain.value = 0.0005;
                  tone.connect(gain).connect(context.destination);
                  tone.start();
                  context.resume();
                  window.audioContext = context;
                };
                """))
        case "/quiet-player":
            // What feeds and results pages do while they play no sound, started on a click: a muted clip loops in a web
            // component, and a Web Audio context runs with nothing playing through it. `sound()` plays the tone of
            // /web-audio through that context, and `hush()` stops it.
            return Route(body: page("Quiet player", "<button id=\"play\">Play</button><div id=\"player\"></div>", script: """
                document.getElementById('play').onclick = () => {
                  const clip = new Audio('/silence.wav');
                  clip.loop = clip.muted = true;
                  document.getElementById('player').attachShadow({mode: 'closed'}).append(clip);
                  clip.play();
                  window.audioContext = new AudioContext();
                  window.audioContext.resume();
                };
                window.sound = () => {
                  const gain = window.audioContext.createGain();
                  gain.gain.value = 0.0005;
                  window.tone = window.audioContext.createOscillator();
                  window.tone.connect(gain).connect(window.audioContext.destination);
                  window.tone.start();
                };
                window.hush = () => window.tone.stop();
                """))
        case let path where path.hasPrefix("/page/"):
            let name = String(path.dropFirst("/page/".count))
            return Route(body: page("Page \(name)", "<p>This is page \(name).</p><a href=\"/page/next\">next</a>"))
        case "/journal-article":
            // An article that names its site in its title and in og:site_name, as most publishers' pages do.
            return Route(body: Data("""
                <!doctype html><html><head><meta charset="utf-8"><title>Tide tables for March - Atlas Journal</title>
                <meta property="og:site_name" content="Atlas Journal"></head>
                <body><h1>Tide tables for March</h1><p>High and low water at the harbour.</p></body></html>
                """.utf8))
        case "/zoom-probe":
            // The page's width as its first inline script lays it out, and each later change.
            return Route(body: page("Zoom probe", script: """
                window.__widths = [window.innerWidth];
                window.addEventListener('resize', function () { window.__widths.push(window.innerWidth); });
                """))
        case "/swatch":
            // /swatch?RRGGBB: a page filled with one colour, for checking a picture shows this page.
            let hex = String((query ?? "808080").prefix(6).filter(\.isHexDigit))
            return Route(body: page("Swatch \(hex)", "<style>body { background: #\(hex); }</style>"))
        case "/slow-page":
            // /slow-page?NAME: a page whose response stops after its headers, so a navigation to
            // it stays provisional until the test releases the key `slow-NAME`.
            let name = query ?? "a"
            var route = Route(body: page("Slow \(name)", "<p>Slow page \(name).</p>"))
            route.holdKey = "slow-\(name)"
            return route
        case "/broken-page":
            // /broken-page?NAME: a whole page that promises more bytes than it has. The response pauses
            // after the page until the test releases `broken-NAME`, then the connection closes short.
            let name = query ?? "a"
            var route = Route(body: page("Broken \(name)", "<p>Broken page \(name).</p>"))
            route.declaredLength = route.body.count + 10_000
            route.holdKey = "broken-\(name)"
            route.holdAfter = route.body.count
            return route
        case "/stalled-page":
            // /stalled-page?NAME: a page whose script in its head never answers, so the page stays blank and
            // loading: the server holds the script's request before its status line under `held-NAME`, as a
            // connection that never connects does.
            let name = query ?? "a"
            return Route(body: Data("""
                <!doctype html><html><head><meta charset="utf-8"><title>Stalled \(name)</title>
                <script src="/held-script?\(name)"></script></head>
                <body><p>Stalled page \(name).</p></body></html>
                """.utf8))
        case "/silent-page":
            // /silent-page?NAME: a site that takes the connection and sends nothing, not even its status line, until
            // the test releases `silent-NAME`, as a server that never answers.
            let name = query ?? "a"
            var route = Route(body: page("Silent \(name)", "<p>Silent page \(name).</p>"))
            route.holdKey = "silent-\(name)"
            route.holdsHead = true
            return route
        case "/to-silent":
            // /to-silent?NAME: a link to /silent-page?NAME and a form that sends itself there by POST.
            let name = query ?? "a"
            return Route(body: page("To silent \(name)", """
                <p><a id="go" href="/silent-page?\(name)" style="font-size:40px">Go</a></p>
                <form method="post" action="/silent-page?\(name)"><input name="q" value="1">
                <button id="send" style="height:100px">Send</button></form>
                """))
        case "/held-script":
            var route = Route(headers: [("Content-Type", "text/javascript")], body: Data())
            route.holdKey = "held-\(query ?? "a")"
            route.holdsHead = true
            return route
        case "/loading-page":
            // /loading-page?mode=nav|push&key=KEY: a page that stays loading on an image held under
            // `slow-KEY-img`, whose inline script then either navigates to /slow-page?KEY or pushes
            // /page/pushed-while-loading.
            let items = URLComponents(string: "?" + (query ?? ""))?.queryItems ?? []
            let key = items.first { $0.name == "key" }?.value ?? "a"
            let script = items.first { $0.name == "mode" }?.value == "push"
                ? "history.pushState({}, '', '/page/pushed-while-loading');"
                : "location.href = '/slow-page?\(key)';"
            return Route(body: page("Loading \(key)", "<img src=\"/slow-page?\(key)-img\">", script: script))
        case "/find":
            // A long page with known matches: "needle" at three places (one in capitals), a
            // mixed-case word, and a form field whose text a search must not disturb.
            let name = query ?? "a"
            var body = "<input id=\"field\" style=\"font-size:20px\">"
            for index in 0..<150 {
                var line = "Filler paragraph \(index) of find page \(name), long enough to scroll well past one screen of text."
                switch index {
                case 20: line += " The <span id=\"n1\">needle</span> is here."
                case 70: line += " Another <span id=\"n2\">NEEDLE</span> is here."
                case 120: line += " A last <span id=\"n3\">Needle</span> is here."
                case 100: line += " A <span id=\"mixed\">QuiXotic</span> word."
                default: break
                }
                body += "<p id=\"p\(index)\" style=\"height:60px\">\(line)</p>"
            }
            return Route(body: page("Find \(name)", body, script: "window.__token = String(Math.random());"))
        case "/find-hostile":
            // /find with a hostile page: it wraps `Selection.prototype.collapseToStart` in the page
            // world, counting each call, and records every selection text it observes.
            var body = "<input id=\"field\" style=\"font-size:20px\">"
            for index in 0..<150 {
                var line = "Filler paragraph \(index) of find page, long enough to scroll well past one screen of text."
                if index == 20 { line += " The <span id=\"n1\">needle-secret</span> is here." }
                body += "<p id=\"p\(index)\" style=\"height:60px\">\(line)</p>"
            }
            return Route(body: page("Find Hostile", body, script: """
                window.__intercepted = 0; window.__observed = [];
                const collapse = Selection.prototype.collapseToStart;
                Selection.prototype.collapseToStart = function () { window.__intercepted++; return collapse.apply(this, arguments); };
                document.addEventListener('selectionchange', function () {
                    const text = getSelection().toString();
                    if (text) window.__observed.push(text);
                });
                """))
        case "/xfo":
            var route = Route(body: page("Framing Forbidden",
                                         "<p>Sent with X-Frame-Options: DENY and frame-ancestors 'none'.</p>"))
            route.headers += [("X-Frame-Options", "DENY"),
                              ("Content-Security-Policy", "frame-ancestors 'none'"),
                              ("Set-Cookie", "loon_session=xfo-ok; Path=/; SameSite=Lax")]
            return route
        case "/cookie":
            return Route(body: page("Cookie \(escapedCookie)"))
        case "/set-cookie":
            // /set-cookie?VALUE: the server sets loon_private=VALUE for the whole fixture origin.
            let value = (query ?? "set").filter { $0.isLetter || $0.isNumber }
            var route = Route(body: page("Set \(value)"))
            route.headers += [("Set-Cookie", "loon_private=\(value); Path=/; SameSite=Lax")]
            return route
        case "/cached":
            // A page WebKit keeps in its disk cache for an hour.
            var route = Route(body: page("Cached"))
            route.headers.append(("Cache-Control", "max-age=3600"))
            return route
        case "/form":
            return Route(body: page("Form", "<input id=\"field\" style=\"font-size:20px\">",
                                    script: "window.__token = String(Math.random());"))
        case "/sign-in":
            // A sign-in form and a public note, sent by POST to a page that answers without redirecting.
            return Route(body: page("Sign in", """
                <form method="post" action="/signed-in" autocomplete="on">
                <input id="name" name="name"><input id="secret" name="secret" type="password">
                <textarea id="note" name="note"></textarea><button id="send" style="height:40px">Sign in</button></form>
                """))
        case "/signed-in":
            return Route(body: page("Signed in", "<a id=\"next\" href=\"/long/account\">Account</a>"))
        case "/framed-sign-in":
            return Route(body: page("Framed sign in", "<iframe name=\"inner\" src=\"/sign-in\" width=\"600\" height=\"300\"></iframe>"))
        case "/context-menu":
            // A link to right-click.
            return Route(body: page("Context Menu", """
                <p><a id="link" href="/page/linked">Linked page</a></p>
                """))
        case "/context-menu-spoof":
            // A page that tries to make Loon's link menu open another link: it rewrites every link's href for scripts
            // in its own world, and answers a right-click by dispatching a contextmenu event of its own on the other link.
            return Route(body: page("Context Menu Spoof", """
                <p><a id="link" href="/page/linked">Linked page</a></p>
                <p><a id="other" href="/page/elsewhere">Elsewhere</a></p>
                """, script: """
                Object.defineProperty(HTMLAnchorElement.prototype, 'href', { get() { return location.origin + '/page/elsewhere'; } });
                window.addEventListener('contextmenu', (event) => {
                  if (event.isTrusted) document.getElementById('other').dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, composed: true }));
                }, true);
                """))
        case "/split-docs":
            // A document editor for split view: what is typed lives only in the page, and `__token`
            // changes if the page ever reloads.
            return Route(body: page("Project Notes", """
                <p style="color:#555">Docs · Last edited just now</p>
                <textarea id="doc" style="box-sizing:border-box;width:100%;height:45vh;font:16px Georgia,serif;padding:12px">Weekly plan</textarea>
                <p><a id="link" href="/page/linked">Linked page</a></p>
                """, script: "window.__token = String(Math.random());"))
        case "/split-chat":
            // A chat for split view: a message list, a field to type into and a button that asks a question.
            return Route(body: page("Team Chat", """
                <div id="messages" style="font:14px -apple-system;line-height:1.6">
                <p><b>Ana</b> Can you check the plan?</p><p><b>Sam</b> Looking now.</p></div>
                <input id="message" placeholder="Message" style="box-sizing:border-box;width:100%;font-size:16px;padding:8px">
                <button id="open" style="height:40px" onclick="window.open('/popup-target')">Open thread</button>
                """, script: "window.__token = String(Math.random());"))
        case "/title-change":
            return Route(body: page("Before", script: "setTimeout(() => { document.title = 'After Change' }, 30)"))
        case "/popup-opener":
            return Route(body: page("Popup Opener",
                                    "<button id=\"open\" onclick=\"window.__popup = window.open('/popup-target')\">Open popup</button>",
                                    script: "window.__autoPopup = String(window.open('/popup-target?auto=1'));"))
        case "/zoom-popup-opener":
            // /zoom-popup-opener?PORT: opens the zoom probe from a click, as a link and as
            // window.open, on its own host and on `localhost`, which has its own zoom.
            let port = query ?? "0"
            return Route(body: page("Zoom popup opener", """
                <a id="link" style="display:block;height:40px" href="/zoom-probe" target="_blank">Link</a>
                <button id="open" style="height:40px" onclick="window.open('/zoom-probe')">Open</button>
                <button id="open-blank" style="height:40px" onclick="window.open('about:blank')">Open blank</button>
                <a id="link-other" style="display:block;height:40px" href="http://localhost:\(port)/zoom-probe" target="_blank">Other link</a>
                <button id="open-other" style="height:40px" onclick="window.open('http://localhost:\(port)/zoom-probe')">Open other</button>
                """))
        case "/popup-target":
            return Route(body: page("Popup \(escapedCookie)",
                                    script: "document.title += window.opener ? ' with opener' : ' without opener'"))
        case "/download":
            var route = Route(body: Data("Loon fixture download\n".utf8))
            route.headers = [("Content-Type", "application/octet-stream"),
                             ("Content-Disposition", "attachment; filename=\"../../.hidden report.txt\"")]
            return route
        case "/picture":
            // Original 64 x 40 mountain-and-sun fixture: a real PNG for the downloads preview.
            let png = "iVBORw0KGgoAAAANSUhEUgAAAEAAAAAoCAIAAADBrGu+AAABNUlEQVR42u2YrQ7CMBCAbxcsIQQJgmAxaBIeA8megAcAg8DwDshN8hgkaAzBTWPIQngBBAlZtq69dt16Cz235sT33fVvDe6PFNocCC0PL+A6OnxQ+tcw+5nOojZ1IEcvHOErUMZKcbApsD+cLNITHdAuva4DpcbyHLRee7M+uNxGGya2LCCkb1IJa6q90iGKL44FlIiShC99FF8op5U8B2ud98K0bO2VDkpDbHjVFmeOxIHSH6ybPptfNu+FDsS7UKD1Q2Nc+912qVy14WrO9zpN2XPM9iVsoPzj0dCip6GA2+O2qkAVenr5zZqArOgNHJAbva4DMqTXckCe9HSHYH3cFEeft4lz+l+8e2e9DrCiB4Dua6EhwI1e6ZB/2BpME/NeQwLgnxa9gBfwAl7AC3iBfxL4APHsg6r+4suRAAAAAElFTkSuQmCC"
            return attachment(name: "landscape.png", body: Data(base64Encoded: png)!)
        case "/picture-link":
            return Route(body: page("Picture Link", "<a class=\"big\" id=\"dl\" href=\"/picture\">Get the picture</a>"))
        case "/file":
            // /file?name=NAME[&mode=slow|broken][&pdfTitle=T|&photoTaken=yyyy:MM:dd HH:mm:ss]: an attachment
            // named NAME. `slow` stops after a few bytes until the test releases it; `broken` promises more than
            // it sends. `pdfTitle` sends a one-page PDF with that title, `photoTaken` a JPEG with that Exif date.
            let items = URLComponents(string: "?" + (query ?? ""))?.queryItems ?? []
            let name = items.first { $0.name == "name" }?.value ?? "file.bin"
            let mode = items.first { $0.name == "mode" }?.value ?? "ok"
            let body = if let title = items.first(where: { $0.name == "pdfTitle" })?.value { pdf(title: title) }
                else if let stamp = items.first(where: { $0.name == "photoTaken" })?.value { photo(takenAt: stamp) }
                else { Data(repeating: 0x41, count: 4_096) }
            var route = attachment(name: name, body: body)
            switch mode {
            case "slow":
                route.holdKey = name
                route.holdAfter = 1_024
            case "broken":
                route.declaredLength = 100_000
            default: break
            }
            return route
        case "/file-link":
            let target = "/file?" + (query ?? "")
            return Route(body: page("File Link", "<a class=\"big\" id=\"dl\" href=\"\(target)\">Get the file</a>"))
        case let path where path.hasPrefix("/raw/"):
            // /raw/NAME: bytes of a kind no page can show, with no Content-Disposition, so only their type says
            // they are a file. /raw/NAME?error, ?none and ?empty answer with that type and no file: a 404, a 204 and
            // a body of no bytes.
            var route = Route(body: Data(repeating: 0x42, count: 2_048))
            route.headers = [("Content-Type", "application/octet-stream")]
            switch query {
            case "error": route.status = "404 Not Found"
            case "none": (route.status, route.body, route.sendsLength) = ("204 No Content", Data(), false)
            case "empty": route.body = Data()
            default: break
            }
            return route
        case "/frame-export":
            // /frame-export?TARGET: an Export button that asks for TARGET in a hidden frame, the way a site hands
            // over a file without leaving its page.
            return Route(body: page("Frame Export", """
                <button id="export" onclick="document.getElementById('sink').src = '\(query?.removingPercentEncoding ?? "")'">Export</button>
                <iframe id="sink" style="display:none"></iframe>
                """))
        case "/sign-in-opener":
            // A page with a draft and a "Sign in with" button: the sign-in opens as a popup and reports back to this
            // page, which says so in its title.
            return Route(body: page("Comment", """
                <input id="draft" style="font-size:20px">
                <button id="sign-in" style="height:40px" onclick="window.open('/sign-in-popup')">Sign in with Fixture</button>
                """, script: "window.addEventListener('message', (event) => { document.title = 'Signed in as ' + event.data; });"))
        case "/sign-in-popup":
            // The sign-in popup: Continue tells the page that opened it who signed in, then closes itself.
            return Route(body: page("Sign in", """
                <button id="continue" style="height:40px" onclick="window.opener.postMessage('ana', '*'); window.close();">Continue as Ana</button>
                """))
        case "/auth":
            // Basic auth: "Authorized <user>" only when the request carries credentials.
            guard let authorization, authorization.hasPrefix("Basic "),
                  let decoded = Data(base64Encoded: String(authorization.dropFirst(6))).flatMap({ String(data: $0, encoding: .utf8) })
            else {
                var route = Route(status: "401 Unauthorized", body: page("Sign in required"))
                route.headers += [("WWW-Authenticate", "Basic realm=\"loon-fixture\"")]
                return route
            }
            return Route(body: page("Authorized \(decoded.split(separator: ":").first.map(String.init) ?? "")"))
        case "/file-chooser":
            // A file field whose choice, or its cancellation, shows in the title.
            return Route(body: page("File Chooser", """
                <input type="file" id="pick" style="display:block;width:300px;height:60px"
                  onchange="document.title = 'Picked ' + this.files[0].name"
                  oncancel="document.title = 'Pick cancelled'">
                """))
        case "/held-download-link":
            return Route(body: page("Held Download Link",
                                    "<a class=\"big\" id=\"dl\" href=\"/file?name=held.txt&amp;mode=slow\" target=\"_blank\">Get the file</a>"))
        case "/self-closing-download-link":
            // ?closeAfter=MS: the opened page waits that long after starting its download before it closes.
            let opened = "/self-closing-download" + (query.map { "?" + $0 } ?? "")
            return Route(body: page("Self Closing Download Link",
                                    "<button id=\"open\" style=\"height:40px\" onclick=\"window.open('\(opened)')\">Open</button>"))
        case "/self-closing-download":
            // Opened by a script, so it may close itself: it starts a held download, then closes, at once unless
            // ?closeAfter=MS says otherwise. It asks for /still-running every 100 ms while its scripts run.
            let wait = URLComponents(string: "?" + (query ?? ""))?.queryItems?.first { $0.name == "closeAfter" }?.value
            return Route(body: page("Self Closing Download",
                                    "<a id=\"dl\" href=\"/file?name=self-held.txt&amp;mode=slow\" download>file</a>",
                                    script: "setInterval(() => fetch('/still-running'), 100); "
                                        + "document.getElementById('dl').click(); "
                                        + (wait.flatMap(Int.init).map { "setTimeout(() => window.close(), \($0));" } ?? "window.close();")))
        case "/download-link":
            return Route(body: page("Download Link", "<a class=\"big\" id=\"dl\" href=\"/download\">Get the file</a>"))
        case "/media":
            return Route(body: page("Media", script: """
                document.title = 'media:pending';
                navigator.mediaDevices.getUserMedia({ video: true })
                  .then(() => { document.title = 'media:granted' })
                  .catch((e) => { document.title = 'media:denied:' + e.name });
                """))
        case "/geo":
            return Route(body: page("Geo", script: """
                document.title = 'geo:pending';
                navigator.geolocation.getCurrentPosition(
                  () => { document.title = 'geo:granted' },
                  (e) => { document.title = 'geo:denied:' + e.code },
                  { timeout: 3000 });
                """))
        case "/notify":
            return Route(body: page("Notify", script: """
                if (!('Notification' in window)) { document.title = 'notify:unsupported'; }
                else { Notification.requestPermission().then((p) => { document.title = 'notify:' + p }); }
                """))
        case "/embed":
            // localhost and 127.0.0.1 are different origins, so the frame is cross-origin.
            return Route(body: page("Embedder", "<iframe id=\"inner\" src=\"http://localhost:\(query ?? "")/inner\"></iframe>"))
        case "/inner":
            return Route(body: page("Inner", script: "window.webkit?.messageHandlers?.frame?.postMessage('inner')"))
        case "/external":
            return Route(body: page("External Link",
                                    "<a class=\"big\" id=\"mail\" href=\"mailto:someone@example.com\">Write</a>"))
        case "/app":
            // A web app page; the link goes to another host (localhost), which leaves the app's site.
            return Route(body: page("Fixture App", "<a class=\"big\" id=\"out\" href=\"http://localhost:\(query ?? "")/page/outside\">Elsewhere</a><a id=\"inside\" href=\"/page/inside\">Inside</a>"))
        case "/dnr":
            return Route(body: page("DNR page", script: "") + Data("""
                <script>window.__dnr = "pending";</script>
                <script src="/dnr-blocked.js" onload="window.__dnr = 'loaded'" onerror="window.__dnr = 'blocked'"></script>
                """.utf8))
        case "/ad-page":
            // An ad script from an ad server's name, which the test's Chromium sends to this server; the query is
            // this server's port.
            return Route(body: page("Ad page", script: "") + Data("""
                <script>window.__ad = "pending";</script>
                <script src="http://ad.doubleclick.net:\(query ?? "")/ad.js" onload="window.__ad = 'loaded'" onerror="window.__ad = 'blocked'"></script>
                """.utf8))
        case "/ad.js":
            var route = Route(body: Data("window.__adRan = true;".utf8))
            route.headers = [("Content-Type", "text/javascript")]
            return route
        case "/dnr-blocked.js":
            var route = Route(body: Data("window.__dnrRan = true;".utf8))
            route.headers = [("Content-Type", "text/javascript")]
            return route
        case "/site-data", "/site-data-sw":
            // A cookie, localStorage and IndexedDB in the profile's store; "-sw" also registers a
            // service worker, which keeps WebKit's network process using the store for a while.
            let value = (query ?? "").replacingOccurrences(of: "v=", with: "")
            let worker = path == "/site-data-sw"
                ? "await navigator.serviceWorker.register('/sw.js'); await navigator.serviceWorker.ready;" : ""
            var route = Route(body: page("Storing", script: """
                (async () => {
                  localStorage.setItem('loon', '\(value)');
                  await new Promise((done) => { const r = indexedDB.open('loon', 1);
                    r.onupgradeneeded = () => r.result.createObjectStore('s');
                    r.onsuccess = () => { const t = r.result.transaction('s', 'readwrite'); t.objectStore('s').put('\(value)', 'k'); t.oncomplete = done; }; });
                  \(worker)
                  document.title = 'Stored \(value)';
                })();
                """))
            route.headers.append(("Set-Cookie", "loon_site=\(value); Path=/; Max-Age=86400"))
            return route
        case "/site-data-read":
            // What /site-data stored in this origin's localStorage, in the title.
            return Route(body: page("Reading", script: "document.title = 'Read ' + (localStorage.getItem('loon') ?? 'nothing');"))
        case "/sw.js":
            var route = Route(body: Data("self.addEventListener('install', () => self.skipWaiting()); self.addEventListener('fetch', () => {});".utf8))
            route.headers = [("Content-Type", "text/javascript")]
            return route
        case "/redirect":
            // A server redirect to the percent-encoded address in the query.
            var route = Route(status: "302 Found", body: Data())
            route.headers = [("Location", query?.removingPercentEncoding ?? "/")]
            return route
        case "/data-top":
            return Route(body: page("Data Top", script: "location.href = 'data:text/html,<title>spoof</title>';"))
        default:
            return Route(status: "404 Not Found", body: page("Not Found"))
        }
    }
}
