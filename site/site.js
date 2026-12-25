// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Clips play only while on screen: in the window that is the open tab's, and in the scrolling page the ones a
// visitor scrolls to, so a phone downloads only those. With reduced motion
// asked for they never start on their own: each shows its first frame and its player controls instead.
(function () {
  var clips = document.querySelectorAll('video.clip');
  var still = window.matchMedia('(prefers-reduced-motion: reduce)');
  function settle() {
    clips.forEach(function (v) {
      v.controls = still.matches;
      if (still.matches) v.pause();
    });
  }
  settle();
  if (still.addEventListener) still.addEventListener('change', settle);
  if (!('IntersectionObserver' in window)) {
    if (!still.matches) clips.forEach(function (v) { v.autoplay = true; v.play().catch(function () {}); });
    return;
  }
  var seen = new IntersectionObserver(function (entries) {
    entries.forEach(function (e) {
      var v = e.target;
      if (e.isIntersecting && !still.matches) {
        v.preload = 'auto';
        // A browser that refuses to start muted video just keeps the poster.
        v.play().catch(function () {});
      } else if (!e.isIntersecting) {
        v.pause();
      }
    });
  }, { threshold: 0.35 });
  clips.forEach(function (v) { seen.observe(v); });
})();

(function () {
  var button = document.getElementById('copy');
  if (!button) return;
  button.addEventListener('click', function () {
    var status = document.getElementById('copy-status');
    navigator.clipboard.writeText(document.getElementById('brew-cmd').textContent).then(function () {
      button.textContent = 'Copied';
      status.textContent = 'Copied the Homebrew command';
      setTimeout(function () { button.textContent = 'Copy'; status.textContent = ''; }, 2000);
    });
  });
})();

// The window: a tab (or its number key) opens its section alone in the card, and Esc or the Loon tab goes back to the
// start tab. Each section keeps its #address, shown in the address pill, so links from elsewhere and the browser's
// own Back and Forward land on the same tab. The page's earlier addresses (#tour, #more, #cost, #install and
// #support) open the tab their part moved into. The sidebar's Back and Forward step through the browser's history
// of this page; each entry carries its place in that history so they know when there is nowhere to go.
(function () {
  var win = document.getElementById('win');
  if (!win) return;
  var tabs = win.querySelectorAll('[data-go]');
  var panes = win.querySelectorAll('.pane');
  var order = Array.prototype.map.call(win.querySelectorAll('.tablist ol li:not([hidden]) .tab'), function (t) { return t.dataset.go; });
  var card = document.getElementById('card');
  var wide = window.matchMedia('(min-width: 900px)');
  var status = document.getElementById('open-status');
  var back = document.getElementById('back');
  var fwd = document.getElementById('fwd');
  var site = document.getElementById('addr-site');
  var hash = document.getElementById('addr-hash');
  var open = null;
  var title = document.title;
  // The newest history entry this visit made, kept for a reload, which keeps history but not this script's state.
  var KEY = 'loon-win-top';
  function top() { var n = 0; try { n = parseInt(sessionStorage.getItem(KEY), 10) || 0; } catch (e) {} return n; }
  function setTop(n) { try { sessionStorage.setItem(KEY, String(n)); } catch (e) {} }
  function at() { return history.state && typeof history.state.at === 'number' ? history.state.at : 0; }

  if (location.host) site.textContent = location.host + location.pathname.replace(/index\.html$/, '');
  if (!history.state) { history.replaceState({ at: 0 }, ''); setTop(0); }

  function show(id) {
    open = id;
    // style.css tints the wash behind the window with the open tab's colours.
    if (id) document.documentElement.dataset.space = id;
    else delete document.documentElement.dataset.space;
    panes.forEach(function (p) { p.classList.toggle('on', p.dataset.pane === id); });
    tabs.forEach(function (t) {
      if (t.dataset.go === id && t.classList.contains('tab')) t.setAttribute('aria-current', 'page');
      else t.removeAttribute('aria-current');
    });
    hash.textContent = location.hash;
    back.disabled = at() <= 0;
    fwd.disabled = at() >= top();
    var name = win.querySelector('.tab[data-go="' + id + '"] .tab-name').textContent;
    status.textContent = id ? name + ' is open. Escape goes back to the Loon tab.' : '';
    document.title = id ? name + ' · Loon' : title;
    card.scrollTop = 0;
    if (id === 'join') document.dispatchEvent(new Event('loon:join'));
    if (!wide.matches) {
      window.scrollTo(0, 0);
      // On a phone the strip scrolls sideways; bring the open tab into it.
      var strip = win.querySelector('.tablist');
      var on = strip.querySelector('[aria-current]');
      strip.scrollLeft = on.offsetLeft - (strip.clientWidth - on.offsetWidth) / 2;
    }
  }
  function go(id) {
    if (id === open) return;
    var n = at() + 1;
    history.pushState({ at: n }, '', id ? '#' + id : location.pathname + location.search);
    setTop(n);
    show(id);
    var h = win.querySelector('.pane.on h1, .pane.on h2');
    h.tabIndex = -1;
    h.focus({ preventScroll: true });
  }
  function fromAddress() {
    var id = decodeURIComponent(location.hash.slice(1));
    var el = id && document.getElementById(id);
    var pane = el && el.closest('.pane');
    if (pane && pane.hidden) pane = null;
    show(pane ? pane.dataset.pane : '');
    // An address further down its section, such as #support, scrolls there; show() has just put the card at the top.
    if (pane && el !== pane && !el.classList.contains('was')) el.scrollIntoView();
  }

  // The browser jumps to a #address's element as the page loads; the window opens that tab at its top instead.
  if ('scrollRestoration' in history) history.scrollRestoration = 'manual';
  fromAddress();
  window.addEventListener('load', function () { if (location.hash) fromAddress(); });
  window.addEventListener('popstate', fromAddress);
  back.addEventListener('click', function () { history.back(); });
  fwd.addEventListener('click', function () { history.forward(); });
  tabs.forEach(function (t) {
    t.addEventListener('click', function (e) {
      if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
      e.preventDefault();
      go(t.dataset.go);
    });
  });
  document.addEventListener('keydown', function (e) {
    if (e.metaKey || e.ctrlKey || e.altKey || e.defaultPrevented) return;
    var t = e.target;
    if (t && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName))) return;
    var n = parseInt(e.key, 10);
    if (n >= 1 && n <= order.length) { e.preventDefault(); go(order[n - 1]); }
    else if (e.key === 'Escape' && open) { e.preventDefault(); go(''); }
  });
})();

// Sign up: the email goes to the form's own address, and Leave any time and Undo send it to the leave address, which
// deletes it. The window sends 'loon:join' each time the tab opens, and the form starts over.
(function () {
  var form = document.getElementById('join-form');
  if (!form) return;
  function el(name) { return document.getElementById('join-' + name); }
  var title = el('title'), line = el('line'), email = el('email'), send = el('send'), error = el('error'), done = el('done');
  var leave = el('leave'), undo = el('undo'), back = el('back');
  var words = {
    join: { title: title.textContent, line: line.textContent, send: send.textContent, sending: 'Signing up…',
            failed: 'Couldn’t sign you up. Try again.', done: 'You’re on the list' },
    leave: { title: 'Leave the list', line: 'Type the email you signed up with.', send: 'Leave', sending: 'Leaving…',
             failed: 'Couldn’t take you off. Try again.', done: 'You’re off the list' }
  };
  var mode = 'join';
  var busy = false;
  // The page's own message replaces the browser's bubble.
  form.noValidate = true;

  function say(message, invalid) {
    error.textContent = message;
    if (invalid) email.setAttribute('aria-invalid', 'true');
    else email.removeAttribute('aria-invalid');
  }
  function start(next) {
    if (busy) return;
    mode = next;
    say('');
    title.textContent = words[mode].title;
    line.textContent = words[mode].line;
    send.textContent = words[mode].send;
    form.hidden = false;
    done.hidden = true;
    el('keep').hidden = el('skip').hidden = el('maker').hidden = mode === 'leave';
    back.hidden = mode === 'join';
  }
  function finish() {
    title.textContent = words[mode].done;
    line.textContent = mode === 'join' ? 'The next Loon goes to ' + email.value + '.' : 'Your email is deleted.';
    form.hidden = el('keep').hidden = el('skip').hidden = el('maker').hidden = back.hidden = true;
    done.hidden = false;
    undo.hidden = mode === 'leave';
    title.tabIndex = -1;
    title.focus();
  }
  // Buttons stay focusable while the service answers, so the keyboard keeps its place; `busy` drops a second press.
  function post(address, then, failed) {
    busy = true;
    say('');
    [send, undo, back, leave].forEach(function (b) { b.setAttribute('aria-disabled', 'true'); });
    var stop = new AbortController();
    var timer = setTimeout(function () { stop.abort(); }, 15000);
    fetch(address, { method: 'POST', body: new URLSearchParams(new FormData(form)), credentials: 'omit', signal: stop.signal })
      .then(function (answer) { return answer.ok; }, function () { return false; })
      .then(function (ok) {
        clearTimeout(timer);
        busy = false;
        [send, undo, back, leave].forEach(function (b) { b.removeAttribute('aria-disabled'); });
        send.textContent = words[mode].send;
        if (ok) then();
        else say(failed);
      });
  }

  form.addEventListener('submit', function (e) {
    e.preventDefault();
    if (busy) return;
    // The browser's own check still answers with noValidate on. The service also wants a dot in the domain and at
    // most 254 characters, and its refusal would read here as a failure to try again.
    if (!email.validity.valid || email.value.length > 254 || !/@.+\.[^.]{2,}$/.test(email.value)) {
      say('That email doesn’t look right.', true);
      email.focus();
      return;
    }
    send.textContent = words[mode].sending;
    post(mode === 'join' ? form.action : leave.formAction, finish, words[mode].failed);
  });
  email.addEventListener('input', function () { say(''); });
  leave.addEventListener('click', function (e) {
    e.preventDefault();
    if (busy) return;
    start('leave');
    email.focus();
  });
  back.addEventListener('click', function () {
    if (busy) return;
    start('join');
    email.focus();
  });
  undo.addEventListener('click', function () {
    if (busy) return;
    post(leave.formAction, function () { start('join'); email.focus(); }, words.leave.failed);
  });
  document.addEventListener('loon:join', function () { start('join'); });
})();

// Dark mode: follows the system until the button is pressed, then keeps the visitor's choice.
(function () {
  var button = document.getElementById('theme');
  if (!button) return;
  var root = document.documentElement;
  var system = window.matchMedia('(prefers-color-scheme: dark)');
  var label = button.querySelector('.theme-label');
  function dark() { return root.dataset.theme ? root.dataset.theme === 'dark' : system.matches; }
  function paint() {
    var d = dark();
    button.setAttribute('aria-pressed', d ? 'true' : 'false');
    label.textContent = d ? 'Light mode' : 'Dark mode';
  }
  button.hidden = false;
  paint();
  if (system.addEventListener) system.addEventListener('change', paint);
  button.addEventListener('click', function () {
    root.dataset.theme = dark() ? 'light' : 'dark';
    try { localStorage.setItem('loon-theme', root.dataset.theme); } catch (e) {}
    paint();
  });
})();
