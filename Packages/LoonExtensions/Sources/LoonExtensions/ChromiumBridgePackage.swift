// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation

/// The files that let a Chromium profile's extensions see Loon's tabs and windows.
///
/// Loon's pages are Alloy-style Chromium pages, which belong to no Chrome window, so Chromium's own `chrome.tabs`,
/// `chrome.windows` and `chrome.action` see none of them. Each extension Loon loads into Chromium runs from a copy
/// of its package with a small script, the shim, placed ahead of its own code in its service worker and pages. The
/// shim answers those three APIs by asking Loon through Loon's own bridge extension, whose one page Loon keeps open:
///
///     extension's code → shim → runtime.sendMessage(bridge) → bridge page ⇄ Loon
///
/// Tab ids are Chromium's own, so `tabs.sendMessage` and `scripting.executeScript` keep working with them.
public enum ChromiumBridgePackage {
    /// The bridge extension's id, fixed by the public key in its manifest.
    public static let bridgeExtensionID = "gcihfhgkcdjmnkmkeeefccegifjgllkn"
    /// The folder inside a loaded copy that holds the shim; Loon replaces whatever a package has there. Chromium
    /// refuses to load an extension with a top-level name starting with "_" (other than its own `_locales` and
    /// `_metadata`), so neither this nor the wrapper's name may start with one.
    public static let folderName = "loon-bridge-shim"
    /// The service worker Loon runs in place of the extension's own, written beside it over any file of that name.
    public static let workerWrapperName = "loon-bridge-worker.js"
    /// The page in the shim folder that has the extension remove itself, which Loon opens to uninstall it.
    public static let removePage = "remove.html"
    /// The bridge page Loon keeps open, relative to the bridge extension.
    public static let bridgePage = "bridge.html"

    /// Writes the bridge extension into `folder`, replacing what was there.
    public static func writeBridgeExtension(to folder: URL) throws {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: folder)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(bridgeManifest.utf8).write(to: folder.appending(path: "manifest.json"))
        try Data("<!doctype html><meta charset=utf-8><script src=bridge.js></script>".utf8)
            .write(to: folder.appending(path: bridgePage))
        try Data(bridgePageScript.utf8).write(to: folder.appending(path: "bridge.js"))
    }

    /// Copies `package` to `folder` and places the shim ahead of the extension's own code: its service worker
    /// becomes a small one that loads the shim and then the extension's worker, and each of its HTML pages loads
    /// the shim first. In its manifest, permissions Loon withholds are left out, and each optional API permission is
    /// either required, when it is in `grantedOptionalPermissions`, or gone: Chromium grants an optional one only
    /// through a prompt of its own that Loon's pages never show, so Loon asks the person itself and runs the
    /// extension with what they allowed. Nothing else in the package changes.
    public static func prepare(package: URL, into folder: URL, grantedOptionalPermissions: Set<String> = []) throws {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: folder)
        try fileManager.copyItem(at: package, to: folder)
        let shimFolder = folder.appending(path: folderName, directoryHint: .isDirectory)
        try? fileManager.removeItem(at: shimFolder)
        try fileManager.createDirectory(at: shimFolder, withIntermediateDirectories: false)
        try Data(shimScript.utf8).write(to: shimFolder.appending(path: "shim.js"))
        try Data("<!doctype html><meta charset=utf-8><script src=remove.js></script>".utf8)
            .write(to: shimFolder.appending(path: removePage))
        try Data("chrome.management.uninstallSelf({showConfirmDialog: false});\n".utf8)
            .write(to: shimFolder.appending(path: "remove.js"))

        let manifestURL = folder.appending(path: "manifest.json")
        guard var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any] else {
            throw ExtensionImportError.invalidManifest("the top level is not an object")
        }
        if var background = manifest["background"] as? [String: Any], let worker = background["service_worker"] as? String {
            let parts = worker.split(separator: "/").filter { $0 != "." }.map(String.init)
            let path = "/" + parts.joined(separator: "/")
            // The wrapper sits beside the extension's worker: a worker resolves relative importScripts, import() and
            // fetch addresses against its own script's address, which must stay the folder the extension expects.
            let wrapper = (parts.dropLast() + [workerWrapperName]).joined(separator: "/")
            let source: String
            if background["type"] as? String == "module" {
                // Module imports run in order, so the shim is in place before the extension's first line.
                source = "import '/\(folderName)/shim.js';\nimport '\(jsString(path))';\n"
            } else {
                source = "importScripts('/\(folderName)/shim.js', '\(jsString(path))');\n"
            }
            try Data(source.utf8).write(to: folder.appending(path: wrapper))
            background["service_worker"] = wrapper
            manifest["background"] = background
        }
        let isPattern = { (name: String) in name == "<all_urls>" || name.contains("://") }
        let withheld = { (name: Any) in (name as? String).map { ChromiumExtensionHost.withheldPermissions[$0] != nil } ?? false }
        var required = (manifest["permissions"] as? [Any] ?? []).filter { !withheld($0) }
        if let optional = manifest["optional_permissions"] as? [Any] {
            for case let name as String in optional where !isPattern(name) && !withheld(name)
                && grantedOptionalPermissions.contains(name) && !required.contains(where: { $0 as? String == name }) {
                required.append(name)
            }
            // MV2-style site patterns stay optional: site access is Chromium's runtime grant, which Loon sets.
            manifest["optional_permissions"] = optional.filter { ($0 as? String).map(isPattern) ?? false }
        }
        if manifest["permissions"] != nil || !required.isEmpty { manifest["permissions"] = required }
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes])
            .write(to: manifestURL)

        guard let files = fileManager.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        for case let file as URL in files where ["html", "htm"].contains(file.pathExtension.lowercased()) {
            guard !file.path.hasPrefix(shimFolder.path + "/"),
                  let html = try? String(contentsOf: file, encoding: .utf8) else { continue }
            try Data(insertShim(into: html).utf8).write(to: file)
        }
    }

    /// The page with the shim's script tag as the first thing its head runs: after `<head>`, or after `<html>` or
    /// the doctype when it has no head tag, so a page that relies on standards mode keeps it.
    static func insertShim(into html: String) -> String {
        let tag = "<script src=\"/\(folderName)/shim.js\"></script>"
        for pattern in ["<head\\b[^>]*>", "<html\\b[^>]*>", "<!doctype[^>]*>"] {
            if let range = html.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                return html.replacingCharacters(in: range, with: html[range] + tag)
            }
        }
        return tag + html
    }

    /// The id Chromium gives the unpacked extension in `folder`: made from the manifest's `key` when it has one,
    /// otherwise from the folder's real path, as Chromium's `crx_file::id_util` makes it.
    public static func chromiumID(forUnpackedFolder folder: URL) throws -> String {
        let manifest = try ChromiumExtensionHost.manifest(in: folder)
        if let key = manifest["key"] as? String, let bytes = Data(base64Encoded: key) { return chromiumID(of: bytes) }
        // Chromium makes the chosen path absolute with symbolic links resolved (realpath), as /private/var for /var.
        guard let real = realpath(folder.path, nil) else { throw CocoaError(.fileNoSuchFile) }
        defer { free(real) }
        return chromiumID(of: Data(String(cString: real).utf8))
    }

    /// The first 128 bits of the SHA-256 of `bytes`, each hex digit written as a letter from a to p.
    static func chromiumID(of bytes: Data) -> String {
        let letters = Array("abcdefghijklmnop")
        return SHA256.hash(data: bytes).prefix(16).map { "\(letters[Int($0 >> 4)])\(letters[Int($0 & 15)])" }.joined()
    }

    private static func jsString(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
    }

    // The bridge extension needs `debugger` only for `chrome.debugger.getTargets()`, which names the Chromium tab id
    // of each page; it never attaches to one.
    static let bridgeManifest = """
    {
      "manifest_version": 3,
      "name": "Loon bridge",
      "description": "Lets extensions see Loon's tabs and windows.",
      "version": "1",
      "key": "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAxOsFqmjqcuN8/Z62HEC+F30UgZG3mC9lT2D8MLZjm5nzfBi8JmQJNpoWtV4bXuTX7mljV9LyRJVCKDgnJxWZ1d+Ju5Hhk0bj4lEtKj3qKDTwqsZUVPMzw8UhY8FEn2wHXUQnmvKFm7YwV1yQjI5T4Pf/FKr66p4bSOQgqDlrnn8iy1PsBzHMInq0UA+/6Q6UJXaV0DkJ0GKr7fL2pWi6JSl8phkDKBnJy9rLPrKc7TaF3A3FB9svoNJa692dZ7z5HOaQB1JoW4hYrwMy/rFZYUaUTc5+E2QbtKJmGaFvSnn7sp8G6PID/4sj9vYwEcXRK/Zvlk6pJ5eGVbEoZRWoVwIDAQAB",
      "permissions": ["debugger"]
    }
    """

    /// The bridge page. Loon reads requests with `loonNext()`, answers each with `loonReply`, finds tab ids with
    /// `loonTargets()` and sends events with `loonSend`.
    static let bridgePageScript = """
    'use strict';
    const pending = new Map();
    let queue = [];
    let waiting = null;
    let next = 0;
    chrome.runtime.onMessageExternal.addListener((message, sender, sendResponse) => {
      if (!message || message.loonBridge !== 1 || typeof message.method !== 'string') return;
      const request = {id: ++next, extension: sender.id, url: sender.url || null,
                       tab: sender.tab ? sender.tab.id : null, method: message.method, args: message.args || []};
      pending.set(request.id, sendResponse);
      queue.push(request);
      if (waiting) { const resolve = waiting; waiting = null; resolve(); }
      return true;
    });
    globalThis.loonNext = async () => {
      while (!queue.length) await new Promise(resolve => { waiting = resolve; });
      const taken = queue;
      queue = [];
      return taken;
    };
    globalThis.loonReply = (id, reply) => {
      const sendResponse = pending.get(id);
      pending.delete(id);
      if (sendResponse) sendResponse(reply);
    };
    globalThis.loonTargets = async () => (await chrome.debugger.getTargets())
      .filter(target => target.type === 'page' && typeof target.tabId === 'number')
      .map(target => ({id: target.id, tabId: target.tabId}));
    globalThis.loonSend = (extension, event, args) =>
      chrome.runtime.sendMessage(extension, {loonEvent: event, args}).then(() => true, () => false);
    """

    /// The shim. It replaces `chrome.tabs`, `chrome.windows` and `chrome.action` methods and events that need a
    /// Chrome window, `chrome.commands.onCommand` and `chrome.permissions.request`, with ones Loon answers, and hides the bridge's own messages
    /// from the extension.
    static let shimScript = """
    (() => {
      'use strict';
      const BRIDGE = '\(bridgeExtensionID)';
      const c = globalThis.chrome;
      if (!c || !c.runtime || !c.runtime.id || c.runtime.id === BRIDGE || globalThis.__loonShim) return;
      Object.defineProperty(globalThis, '__loonShim', {value: true});
      const external = c.runtime.onMessageExternal;
      // Chromium starts an extension's worker with the engine, before Loon has opened its bridge page, and Loon
      // reopens that page if it closes; until it is there, sending finds no receiver, so the shim tries again for
      // up to ten seconds.
      const ask = (method, args, patience = 10000) => new Promise((resolve, reject) => {
        const started = Date.now();
        let wait = 100;
        const send = () => c.runtime.sendMessage(BRIDGE, {loonBridge: 1, method, args}, reply => {
          const error = c.runtime.lastError;
          if (error && /Receiving end does not exist|Could not establish connection/.test(error.message || '')
              && Date.now() - started < patience) {
            setTimeout(send, wait);
            wait = Math.min(wait * 2, 1000);
          } else if (error) reject(new Error(error.message));
          else if (!reply) reject(new Error('Loon did not answer ' + method + '.'));
          else if (typeof reply.error === 'string') reject(new Error(reply.error));
          else resolve(reply.result);
        });
        send();
      });
      const method = (name, prepare) => function (...args) {
        const callback = typeof args[args.length - 1] === 'function' ? args.pop() : null;
        const answer = Promise.resolve(prepare ? prepare(...args) : args).then(prepared => ask(name, prepared));
        if (!callback) return answer;
        answer.then(result => callback(result), error => { console.error(error); callback(); });
      };
      const listeners = {};
      // Loon sends an event only to extensions that listen for it, so the first listener tells Loon; a worker that
      // starts with the engine may wait a while for Loon's bridge page.
      const event = name => {
        const set = listeners[name] = new Set();
        return {
          addListener(listener) {
            if (!set.size) ask('loon.listen', [name], 60000).catch(error => console.error(error));
            set.add(listener);
          },
          removeListener(listener) { set.delete(listener); },
          hasListener(listener) { return set.has(listener); },
          hasListeners() { return set.size > 0; },
        };
      };
      const put = (object, key, value) => {
        if (!object) return;
        try { Object.defineProperty(object, key, {value, configurable: true, enumerable: true, writable: true}); }
        catch (_) { try { object[key] = value; } catch (_) {} }
      };
      // Registered first, at the worker's start, so an event wakes the worker and reaches the extension's listeners.
      external.addListener((message, sender) => {
        if (sender.id !== BRIDGE || !message || typeof message.loonEvent !== 'string') return;
        for (const listener of [...(listeners[message.loonEvent] || [])]) {
          try { listener(...(message.args || [])); } catch (error) { console.error(error); }
        }
      });
      const wrapped = new Map();
      put(c.runtime, 'onMessageExternal', {
        addListener(listener) {
          if (wrapped.has(listener)) return;
          const filtered = (message, sender, sendResponse) =>
            sender.id === BRIDGE ? undefined : listener(message, sender, sendResponse);
          wrapped.set(listener, filtered);
          external.addListener(filtered);
        },
        removeListener(listener) {
          const filtered = wrapped.get(listener);
          wrapped.delete(listener);
          if (filtered) external.removeListener(filtered);
        },
        hasListener(listener) { return wrapped.has(listener); },
        hasListeners() { return wrapped.size > 0; },
      });

      // An icon may be ImageData, which a message cannot carry; it goes as its size and base64 RGBA bytes.
      const image = data => {
        const bytes = new Uint8Array(data.data.buffer, data.data.byteOffset, data.data.byteLength);
        let text = '';
        for (let i = 0; i < bytes.length; i += 0x8000) text += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
        return {width: data.width, height: data.height, rgba: btoa(text)};
      };
      const icon = details => {
        const out = Object.assign({}, details);
        const data = details && details.imageData;
        if (data) {
          if (typeof data.width === 'number') out.imageData = {[data.width]: image(data)};
          else out.imageData = Object.fromEntries(Object.entries(data).map(([size, each]) => [size, image(each)]));
        }
        return [out];
      };

      const tabs = c.tabs;
      if (tabs) {
        for (const name of ['query', 'get', 'create', 'update', 'remove', 'duplicate', 'highlight', 'move', 'reload',
                            'goBack', 'goForward', 'discard', 'getZoom', 'setZoom'])
          if (tabs[name]) put(tabs, name, method('tabs.' + name));
        put(tabs, 'getCurrent', method('tabs.getCurrent'));
        for (const name of ['onActivated', 'onUpdated', 'onCreated', 'onRemoved', 'onHighlighted', 'onMoved',
                            'onAttached', 'onDetached', 'onReplaced', 'onZoomChange'])
          put(tabs, name, event('tabs.' + name));
      }
      const windows = c.windows;
      if (windows) {
        for (const name of ['get', 'getAll', 'getCurrent', 'getLastFocused', 'create', 'update', 'remove'])
          put(windows, name, method('windows.' + name));
        for (const name of ['onCreated', 'onRemoved', 'onFocusChanged', 'onBoundsChanged'])
          put(windows, name, event('windows.' + name));
      }
      // Loon runs the extension's keyboard shortcuts, which Chromium runs only from its own windows.
      if (!c.commands) put(c, 'commands', {});
      put(c.commands, 'onCommand', event('commands.onCommand'));
      // Loon asks the person itself and answers whether everything asked for is now allowed.
      if (c.permissions) put(c.permissions, 'request', method('permissions.request'));
      const action = c.action;
      if (action) {
        for (const name of ['setBadgeText', 'getBadgeText', 'setBadgeBackgroundColor', 'getBadgeBackgroundColor',
                            'setBadgeTextColor', 'getBadgeTextColor', 'setTitle', 'getTitle', 'setPopup', 'getPopup',
                            'enable', 'disable', 'isEnabled', 'openPopup', 'getUserSettings'])
          put(action, name, method('action.' + name));
        put(action, 'setIcon', method('action.setIcon', icon));
        put(action, 'onClicked', event('action.onClicked'));
      }
    })();
    """
}
