#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The request audit for scripts/background-check.sh --allow-host.

A CONNECT-only proxy on a loopback port. It opens a tunnel only to a host named exactly by --allow and
answers 403 to every other host and to anything that is not CONNECT. It sees and limits only what the
app hands it (Loon --check-proxy): macOS sends loopback addresses around it, and helper processes'
own connections never reach it, so it records traffic rather than containing the app.
Every request is one line in --log: "tunnel HOST:PORT" once the connection to an allowed host is open,
"failed HOST:PORT" when it could not be opened, "refused HOST:PORT" for any other host, or
"refused METHOD TARGET" for anything that is not CONNECT.
--resolve HOST=ADDRESS[:PORT] connects an allowed name to a fixed IPv4 address, and port if one is given,
instead of looking it up, for checks that stay on this Mac.
"""

import argparse
import os
import socket
import threading


def pipe(source, target):
    try:
        while data := source.recv(65536):
            target.sendall(data)
    except OSError:
        pass
    finally:
        for end in (source, target):
            try:
                end.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


def serve(client, allowed, resolve, log, lock):
    with client:
        head = b""
        while b"\r\n\r\n" not in head and len(head) < 16384:
            chunk = client.recv(4096)
            if not chunk:
                return
            head += chunk
        request = head.split(b"\r\n", 1)[0].decode("latin-1").split()
        method = request[0] if request else ""
        target = request[1] if len(request) > 1 else ""
        host, _, port = target.rpartition(":")
        host = host.strip("[]").lower()
        if method != "CONNECT" or not port.isdigit():
            refusal = f"refused {method or '(empty)'} {target}".rstrip()
        elif host not in allowed:
            refusal = f"refused {host}:{port}"
        else:
            refusal = None
        if refusal:
            record(log, lock, refusal)
            client.sendall(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            return
        try:
            address, _, fixed = resolve[host].partition(":") if host in resolve else (host, "", "")
            upstream = socket.create_connection((address, int(fixed or port)), timeout=10)
        except OSError:
            record(log, lock, f"failed {host}:{port}")
            client.sendall(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            return
        record(log, lock, f"tunnel {host}:{port}")
        with upstream:
            upstream.settimeout(None)
            client.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
            back = threading.Thread(target=pipe, args=(upstream, client), daemon=True)
            back.start()
            pipe(client, upstream)
            back.join()


def record(log, lock, line):
    with lock:
        log.write(line + "\n")
        log.flush()


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--allow", action="append", required=True, help="a host this proxy may open a tunnel to, exactly")
    parser.add_argument("--resolve", action="append", default=[], help="HOST=ADDRESS[:PORT]")
    parser.add_argument("--log", required=True)
    parser.add_argument("--port-file", required=True, help="where the chosen loopback port is written")
    args = parser.parse_args()
    allowed = {host.lower() for host in args.allow}
    resolve = dict(entry.lower().split("=", 1) for entry in args.resolve)
    listener = socket.create_server(("127.0.0.1", 0))
    lock = threading.Lock()
    with open(args.log, "a") as log:
        with open(args.port_file + ".part", "w") as port_file:
            port_file.write(str(listener.getsockname()[1]))
        # Renamed into place, so a reader never sees a partly written port.
        os.replace(args.port_file + ".part", args.port_file)
        while True:
            client, _ = listener.accept()
            threading.Thread(target=serve, args=(client, allowed, resolve, log, lock), daemon=True).start()


if __name__ == "__main__":
    main()
