// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The script that lets a page's passkey requests reach Loon, one for both engines: the Chromium helper runs it in
// each document, and WebKit pages get it as a user script (`PagePasskeys`).

#ifndef LOON_PASSKEY_SCRIPT_H
#define LOON_PASSKEY_SCRIPT_H

/// A function `(send, takesKeys) => receive`, run in the page's own world before the page's scripts. It answers
/// `navigator.credentials` requests for a passkey on this Mac through `send(id, json)`, which returns whether Loon
/// heard it; `receive(id, json)` brings the answer. A null `json` cancels the request.
/// `takesKeys` says whether the engine has a window for a USB key: Chromium does, and WebKit only refuses in an app
/// without Apple's permission, so there Loon hears of a sign-in that lists only such keys and says why it fails.
///
/// Nothing here is a security boundary: the page could replace any of it, and would mislead only itself. Loon takes
/// the page's address from the engine and decides natively. Every built-in is kept from before the page's scripts, so
/// a page that patches them does not break its own sign-in. A request the script cannot read, or that asks for a
/// USB key or a phone, goes to the engine unchanged, which also reports the page's own mistakes.
#define LOON_PASSKEY_PAGE_SCRIPT R"JS(
(function (send, takesKeys) {
  'use strict';
  var Credential = window.PublicKeyCredential, Container = window.CredentialsContainer;
  if (window !== window.top || !Credential || !Container) return null;
  if (location.protocol !== 'https:' && location.hostname !== 'localhost') return null;

  var apply = Reflect.apply, make = Object.create, define = Object.defineProperty;
  var describe = Object.getOwnPropertyDescriptor, assign = Object.assign;
  var parse = JSON.parse, stringify = JSON.stringify, encode = btoa, decode = atob;
  var Later = Promise, Failure = DOMException, Bytes = Uint8Array;
  var isView = ArrayBuffer.isView, fromCharCode = String.fromCharCode, charCodeAt = String.prototype.charCodeAt;
  var replace = String.prototype.replace, listen = EventTarget.prototype.addEventListener;
  var ES256 = -7;
  var waiting = make(null);
  // Not from 1: an answer meant for the document before this one must match no request here.
  var last = Math.floor(Math.random() * 1e9);

  function toText(source) {
    var bytes = isView(source) ? new Bytes(source.buffer, source.byteOffset, source.byteLength) : new Bytes(source);
    if (!isView(source) && bytes.length !== source.byteLength) throw new TypeError();
    var text = '';
    for (var i = 0; i < bytes.length; i++) text += fromCharCode(bytes[i]);
    text = encode(text);
    text = apply(replace, text, [/\+/g, '-']);
    text = apply(replace, text, [/\//g, '_']);
    return apply(replace, text, [/=/g, '']);
  }
  function toBuffer(text) {
    text = decode(apply(replace, apply(replace, text, [/-/g, '+']), [/_/g, '/']));
    var bytes = new Bytes(text.length);
    for (var i = 0; i < text.length; i++) bytes[i] = apply(charCodeAt, text, [i]);
    return bytes.buffer;
  }

  // Whether the page asks for a passkey on this device. Its first hint Loon knows wins over the older attachment.
  function wantsThisDevice(options, attachment) {
    var hints = options.hints || [];
    for (var i = 0; i < hints.length; i++) {
      if (hints[i] === 'client-device') return true;
      if (hints[i] === 'security-key' || hints[i] === 'hybrid') return false;
    }
    return attachment !== 'cross-platform';
  }
  function listedIDs(list) {
    var read = [];
    for (var i = 0; list && i < list.length; i++) if (list[i].type === 'public-key') read[read.length] = toText(list[i].id);
    return read;
  }
  // Whether the site says that each passkey it lists is on another device, such as a USB key.
  function isElsewhere(list) {
    for (var i = 0; list && i < list.length; i++) {
      if (list[i].type !== 'public-key') continue;
      var transports = list[i].transports;
      if (!transports || !transports.length) return false;
      for (var j = 0; j < transports.length; j++) if (transports[j] === 'internal') return false;
    }
    return true;
  }
  function readCreate(options) {
    var key = options.publicKey, algorithms = key.pubKeyCredParams, takesES256 = algorithms.length === 0;
    for (var i = 0; i < algorithms.length; i++) if (algorithms[i].alg === ES256) takesES256 = true;
    if (!takesES256 || !wantsThisDevice(key, (key.authenticatorSelection || {}).authenticatorAttachment)) return null;
    // Without these the request is a mistake, which the engine reports to the page.
    if (key.rp.name === undefined || key.user.name === undefined || key.user.displayName === undefined) return null;
    var user = toText(key.user.id);
    if (!user || key.user.id.byteLength > 64) return null;
    return {
      create: true, challenge: toText(key.challenge), site: key.rp.id === undefined ? null : '' + key.rp.id,
      timeout: +key.timeout || null, userID: user, userName: '' + key.user.name, displayName: '' + key.user.displayName,
      exclude: listedIDs(key.excludeCredentials)
    };
  }
  function readGet(options) {
    var key = options.publicKey, listed = key.allowCredentials, allow = listedIDs(listed);
    if (!wantsThisDevice(key)) return null;
    // A list of kinds unknown here is not the same as no list, which any passkey answers.
    if (listed && listed.length && (!allow.length || (takesKeys && isElsewhere(listed)))) return null;
    return {
      create: false, challenge: toText(key.challenge), site: key.rpId === undefined ? null : '' + key.rpId,
      timeout: +key.timeout || null, allow: allow
    };
  }

  function build(options, answer) {
    var creating = answer.attestation !== undefined;
    var response = make((creating ? AttestationResponse : AssertionResponse).prototype);
    var credential = make(Credential.prototype);
    function set(object, name, value) {
      define(object, name, { value: value, enumerable: typeof value !== 'function', configurable: true });
    }
    var extensions = options.publicKey.extensions || {};
    function results() { return creating && extensions.credProps ? { credProps: { rk: true } } : {}; }
    var json = { clientDataJSON: answer.clientData, authenticatorData: answer.authenticatorData };
    set(response, 'clientDataJSON', toBuffer(answer.clientData));
    if (creating) {
      assign(json, { transports: ['internal'], publicKey: answer.publicKey, publicKeyAlgorithm: ES256,
                     attestationObject: answer.attestation });
      set(response, 'attestationObject', toBuffer(answer.attestation));
      set(response, 'getAuthenticatorData', function () { return toBuffer(answer.authenticatorData); });
      set(response, 'getPublicKey', function () { return toBuffer(answer.publicKey); });
      set(response, 'getPublicKeyAlgorithm', function () { return ES256; });
      set(response, 'getTransports', function () { return ['internal']; });
    } else {
      assign(json, { signature: answer.signature, userHandle: answer.userHandle });
      set(response, 'authenticatorData', toBuffer(answer.authenticatorData));
      set(response, 'signature', toBuffer(answer.signature));
      set(response, 'userHandle', toBuffer(answer.userHandle));
    }
    set(credential, 'id', answer.id);
    set(credential, 'rawId', toBuffer(answer.id));
    set(credential, 'type', 'public-key');
    set(credential, 'authenticatorAttachment', 'platform');
    set(credential, 'response', response);
    set(credential, 'getClientExtensionResults', results);
    set(credential, 'toJSON', function () {
      return { id: answer.id, rawId: answer.id, type: 'public-key', authenticatorAttachment: 'platform',
               response: assign({}, json), clientExtensionResults: results() };
    });
    return credential;
  }
  var AttestationResponse = window.AuthenticatorAttestationResponse;
  var AssertionResponse = window.AuthenticatorAssertionResponse;

  function ask(read, engine, options) {
    var request = null, signal, aborted;
    try {
      if (options.publicKey && options.mediation !== 'conditional' && options.mediation !== 'silent') {
        request = read(options);
        signal = options.signal;
        aborted = signal && signal.aborted;
      }
    } catch (error) { request = null; }
    if (!request) return engine();
    return new Later(function (resolve, reject) {
      if (aborted) return reject(signal.reason);
      var id = ++last;
      waiting[id] = function (answer) {
        delete waiting[id];
        if (answer.engine) resolve(engine());
        else if (answer.error) reject(new Failure(answer.message, answer.error));
        else resolve(build(options, answer.credential));
      };
      if (signal) {
        apply(listen, signal, ['abort', function () {
          if (!waiting[id]) return;
          delete waiting[id];
          send(id, null);
          reject(signal.reason);
        }]);
      }
      if (!send(id, stringify(request))) waiting[id]({ engine: true });
    });
  }

  function override(owner, name, replacement) {
    var found = describe(owner, name);
    if (!found) return;
    define(owner, name, { value: replacement(found.value), writable: true, enumerable: found.enumerable, configurable: true });
  }
  override(Container.prototype, 'create', function (engine) {
    return { create() {
      var self = this, given = arguments;
      return ask(readCreate, function () { return apply(engine, self, given); }, given[0]);
    } }.create;
  });
  override(Container.prototype, 'get', function (engine) {
    return { get() {
      var self = this, given = arguments;
      return ask(readGet, function () { return apply(engine, self, given); }, given[0]);
    } }.get;
  });
  override(Credential, 'isUserVerifyingPlatformAuthenticatorAvailable', function () {
    return { isUserVerifyingPlatformAuthenticatorAvailable() { return Later.resolve(true); } }
      .isUserVerifyingPlatformAuthenticatorAvailable;
  });
  // Loon offers no passkeys in a page's own fields, so sites show their passkey button.
  override(Credential, 'isConditionalMediationAvailable', function () {
    return { isConditionalMediationAvailable() { return Later.resolve(false); } }.isConditionalMediationAvailable;
  });
  override(Credential, 'getClientCapabilities', function (engine) {
    return { getClientCapabilities() {
      return apply(engine, Credential, []).then(function (found) {
        return assign({}, found, { passkeyPlatformAuthenticator: true, userVerifyingPlatformAuthenticator: true,
                                   conditionalGet: false, conditionalCreate: false, relatedOrigins: false });
      });
    } }.getClientCapabilities;
  });

  return function (id, json) { if (waiting[id]) waiting[id](parse(json)); };
})
)JS"

/// A function `() => take`: `take()` says whether the person clicked or pressed a key in the document in the last 5
/// seconds, and uses that up, so each click or key press allows one request. Only events the engine made count.
#define LOON_PASSKEY_GESTURE_SCRIPT R"JS(
(function () {
  var clock = performance, now = clock.now, apply = Reflect.apply, at = -Infinity;
  function time() { return apply(now, clock, []); }
  function heard(event) {
    if (!event.isTrusted) return;
    if (event.type === 'keydown' && (event.repeat || event.key === 'Escape')) return;
    // A click the mouse made has its mousedown; one without comes from the keyboard or an assistive device.
    if (event.type === 'click' && event.detail !== 0) return;
    at = time();
  }
  addEventListener('mousedown', heard, true);
  addEventListener('keydown', heard, true);
  addEventListener('click', heard, true);
  return function () {
    var fresh = time() - at < 5000;
    at = -Infinity;
    return fresh;
  };
})
)JS"

#endif
