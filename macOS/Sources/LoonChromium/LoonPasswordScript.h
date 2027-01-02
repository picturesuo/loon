// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The script that finds a document's sign-in fields for Loon's passwords, one for both engines: WebKit runs it in a
// world of Loon's own in every frame (`PagePasswords`), and the Chromium helper in each document.

#ifndef LOON_PASSWORD_SCRIPT_H
#define LOON_PASSWORD_SCRIPT_H

/// A function `(send) => receive`, run in each document before its scripts. It tells Loon, through
/// `send(kind, json)`:
///
/// - `fields`, `{user}`: the document shows a sign-in field it has not told of before (a password field, or a field
///   for a user name), so Loon may fill it as it loads. A name step and the password step after it in one document are
///   told of one after the other; `user` is the name the sign-in already holds, or the name step's, else empty.
/// - `pick`, `{x, y, width, height}`: the person clicked a sign-in field, or moved into it with Tab or ↓, at that
///   place in the document's window; Loon may show its list of saved accounts there.
/// - `key`, `{key}`: while Loon's list is open, the person pressed `down`, `up`, `enter` (only once a row is chosen)
///   or `escape` in the field. The page does not get those keys.
/// - `close`, `{}`: while the list is open, the person typed, left the field, clicked elsewhere or scrolled.
/// - `sent`, `{user, password}`: the person sent a form with a password in it, by its button, Return or the form's
///   own sending. `password` is empty for a step that asks only for the name.
///
/// `receive(json)` takes `{origin, ...}` and does nothing in a document whose origin is not `origin`, so an answer
/// meant for a page already left reaches nothing. With `{user, password}` it fills the field picked last, or with
/// `load` the sign-in fields as the page loads: only when each is empty and nobody typed in it, or the name field
/// already holds `user`. A login with no user name leaves the name field as it is. With `{list, chosen}` it learns whether Loon's list is open and has a row chosen.
///
/// Loon decides natively which page a password goes to, from the origin the engine reports (`PasswordRule`); nothing
/// here is a security boundary. In WebKit the page cannot reach this world; in Chromium it runs in the page's own,
/// where a page can mislead it only about itself. Built-ins are kept from before the page's scripts.
#define LOON_PASSWORD_PAGE_SCRIPT R"JS(
(function (send) {
  'use strict';
  var Input = HTMLInputElement, Form = HTMLFormElement, apply = Reflect.apply, stringify = JSON.stringify;
  var parse = JSON.parse, listen = EventTarget.prototype.addEventListener, dispatch = EventTarget.prototype.dispatchEvent;
  var Changed = Event, Element = window.Element, later = setTimeout, Watch = MutationObserver, own = location.origin, min = Math.min;
  var value = Object.getOwnPropertyDescriptor(Input.prototype, 'value');
  var getValue = value.get, setValue = value.set;
  var rects = Element.prototype.getClientRects, rect = Element.prototype.getBoundingClientRect;
  // querySelectorAll is a method of each kind of node it searches: a document and a shadow tree are not elements.
  var Page = Document, selectPage = Page.prototype.querySelectorAll, selectTree = DocumentFragment.prototype.querySelectorAll;
  var closest = Element.prototype.closest, observe = Watch.prototype.observe;
  var style = getComputedStyle, attribute = Element.prototype.getAttribute;
  var picked = null, listing = false, chosen = false, typed = new WeakSet(), told = new WeakSet(), stepName = '';

  function attr(element, name) { return apply(attribute, element, [name]) || ''; }
  function shows(field) {
    return apply(rects, field, []).length > 0 && style(field).visibility !== 'hidden' && !field.disabled && !field.readOnly;
  }
  function isPassword(field) { return field instanceof Input && field.type === 'password'; }
  function isName(field) {
    return field instanceof Input && /^(text|email|tel|)$/.test(field.type) &&
      !/one-time-code|cc-|new-password|current-password/.test(attr(field, 'autocomplete'));
  }
  function isNameByItself(field) {
    return isName(field) && /\b(username|email)\b/.test(attr(field, 'autocomplete'));
  }
  // The shown inputs of a document and its open shadow trees, in document order.
  function inputs(root) {
    var found = [], all = apply(root instanceof Page ? selectPage : selectTree, root, ['*']);
    for (var i = 0; i < all.length; i++) {
      var element = all[i];
      if (element instanceof Input && shows(element)) found[found.length] = element;
      if (element.shadowRoot) { watchTree(element.shadowRoot); found = found.concat(inputs(element.shadowRoot)); }
    }
    return found;
  }
  function formOf(field) { return field.form || apply(closest, field, ['form']); }
  // A sign-in: its password fields and the name field before the first, all in one form (or none).
  function signIn(near) {
    var form = near ? formOf(near) : null, all = inputs(document), passwords = [], name = null, byItself = null;
    for (var i = 0; i < all.length; i++) {
      var field = all[i];
      if (near && formOf(field) !== form) continue;
      if (isPassword(field)) { passwords[passwords.length] = field; if (!near) { form = formOf(field); near = field; } }
      else if (isName(field) && !passwords.length) { name = field; if (isNameByItself(field)) byItself = field; }
      else if (isNameByItself(field) && !byItself) byItself = field;
    }
    if (!passwords.length && !byItself) return null;
    return { name: byItself && !passwords.length ? byItself : name, passwords: passwords };
  }
  function read(field) { return field ? '' + apply(getValue, field, []) : ''; }
  // The password a form sends: a new one where it asks for one, else the first filled in.
  function sentPassword(found) {
    var first = '';
    for (var i = 0; i < found.passwords.length; i++) {
      var field = found.passwords[i], text = read(field);
      if (!text) continue;
      if (/new-password/.test(attr(field, 'autocomplete'))) return text;
      if (!first) first = text;
    }
    return first;
  }

  var lastSent = '';
  function sent(near) {
    var found = signIn(near);
    if (!found) return;
    var answer = { user: read(found.name), password: sentPassword(found) };
    if (!answer.user && !answer.password) return;
    if (!answer.password) stepName = answer.user;
    var text = stringify(answer);
    if (text === lastSent) return;
    lastSent = text;
    send('sent', text);
  }
  function close() {
    if (!listing) return;
    listing = chosen = false;
    send('close', '{}');
  }
  apply(listen, window, ['submit', function (event) { if (event.target instanceof Form) sent(event.target.elements[0] || null); }, true]);
  apply(listen, window, ['keydown', function (event) {
    if (!event.isTrusted) return;
    var field = event.composedPath()[0], key = event.key;
    if (listing && field === picked) {
      var named = key === 'ArrowDown' ? 'down' : key === 'ArrowUp' ? 'up' : key === 'Escape' ? 'escape' : key === 'Enter' && chosen ? 'enter' : '';
      if (named) {
        // The list's own keys: the page never sees them, so ↓ does not move its caret and Return sends no form.
        event.preventDefault();
        event.stopImmediatePropagation();
        send('key', stringify({ key: named }));
        return;
      }
      if (key === 'Tab' || key === 'Enter') close();
    }
    if (key === 'Enter' && field instanceof Input) sent(field);
    if ((key === 'Tab' || key === 'ArrowDown') && field instanceof Input) later(function () { offer(document.activeElement); });
  }, true]);
  apply(listen, window, ['click', function (event) {
    if (!event.isTrusted) return;
    var target = event.composedPath()[0];
    var button = target instanceof Element ? apply(closest, target, ['button, input[type=submit], input[type=button], [role=button]']) : null;
    if (button) sent(formOf(button) ? button : null);
  }, true]);
  apply(listen, window, ['mousedown', function (event) {
    if (!event.isTrusted || event.button !== 0) return;
    var target = event.composedPath()[0];
    if (listing && target !== picked) close();
    offer(target);
  }, true]);
  apply(listen, window, ['input', function (event) {
    if (!event.isTrusted) return;
    var field = event.composedPath()[0];
    typed.add(field);
    lastSent = '';
    if (field === picked) close();
  }, true]);
  apply(listen, window, ['focusout', function (event) { if (event.composedPath()[0] === picked) close(); }, true]);
  apply(listen, window, ['scroll', close, { capture: true, passive: true }]);

  // Asks Loon for its list under a sign-in field the person reached: the name field of a sign-in, or a password field,
  // never another field of the same form, such as a first name or a city.
  function offer(field) {
    if (listing || !(field instanceof Input)) return;
    var found = signIn(field);
    if (!found || (field !== found.name && found.passwords.indexOf(field) < 0)) return;
    picked = field;
    var box = apply(rect, field, []);
    send('pick', stringify({ x: box.left, y: box.top, width: box.width, height: box.height }));
  }

  // Tells Loon of the sign-in fields not told of before.
  function look() {
    if (!document.documentElement) return false;
    var found = signIn(null);
    if (!found) return false;
    var fresh = false, fields = found.passwords.concat(found.name ? [found.name] : []);
    for (var i = 0; i < fields.length; i++) if (!told.has(fields[i])) { told.add(fields[i]); fresh = true; }
    if (fresh) send('fields', stringify({ user: read(found.name) || stepName }));
    return fresh;
  }
  // A change to the document, or to a shadow tree a look has walked (which the document's watch does not see into),
  // brings a look a moment later: after a quarter second, and after twice as long each time a look finds nothing new,
  // up to a second, so a password step is filled within a second while a page that keeps changing is walked at most
  // once a second. The attributes are those that can show or hide a field, or make it one `shows` takes.
  var watcher = null, watched = new WeakSet(), queued = false, wait = 250;
  var watching = { childList: true, subtree: true, attributes: true,
                   attributeFilter: ['type', 'style', 'class', 'hidden', 'open', 'disabled', 'readonly'] };
  function watchTree(root) {
    if (!watcher || watched.has(root)) return;
    watched.add(root);
    apply(observe, watcher, [root, watching]);
  }
  function soon() {
    if (queued) return;
    queued = true;
    later(function () { queued = false; wait = look() ? 250 : min(wait * 2, 1000); }, wait);
  }
  function watch() {
    watcher = new Watch(soon);
    watchTree(document);
    look();
    // Fields can first have a box only once the page has loaded. A frame in another process can even load at 0x0,
    // with no field shown, and get its size only after: no change to the document marks that, but a resize does.
    apply(listen, window, ['load', look]);
    apply(listen, window, ['resize', soon, { passive: true }]);
  }
  if (document.readyState === 'loading') apply(listen, document, ['DOMContentLoaded', watch]); else watch();

  function put(field, text) {
    if (!field) return;
    apply(setValue, field, [text]);
    apply(dispatch, field, [new Changed('input', { bubbles: true })]);
    apply(dispatch, field, [new Changed('change', { bubbles: true })]);
  }
  return function (json) {
    var answer = parse(json);
    if (answer.origin !== own) return;
    if ('list' in answer) { listing = !!answer.list && !!picked && picked.isConnected; chosen = listing && !!answer.chosen; return; }
    listing = chosen = false;
    var found = answer.load ? signIn(null) : picked && picked.isConnected ? signIn(picked) : null;
    if (!found) return;
    var password = found.passwords[0] && !/new-password/.test(attr(found.passwords[0], 'autocomplete')) ? found.passwords[0] : null;
    var name = found.name, user = answer.user;
    function empty(field) { return field && !read(field) && !typed.has(field); }
    if (answer.load) {
      // Filling as the page loads never writes over a value, whether the person typed it or the page put it there: a
      // sign-in holding one, other than the login's own name, is left as it is.
      if ((name && !empty(name) && read(name) !== user) || (password && !empty(password))) return;
      if (empty(name) && user) { put(name, user); if (!password) stepName = user; }
      if (password) put(password, answer.password);
      return;
    }
    if (name && user) put(name, user);
    if (password) put(password, answer.password);
  };
})
)JS"

#endif
