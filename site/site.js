// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The page around the small Loon (demo/demo.js): what a link into it opens, what follows a download, and the sign-up
// form. Everything here also works without JavaScript.

// #more and #built-in are inside a fold. The small Loon opens the page they are in.
(function () {
  function follow() {
    var id = location.hash.slice(1);
    if (id === 'more' || id === 'built-in') document.getElementById('more').open = true;
  }
  window.addEventListener('hashchange', follow);
  follow();
  // The first screen's button starts the download itself; Get Loon then opens, with what macOS asks at the first opening.
  document.getElementById('get-top').addEventListener('click', function () {
    if (/\.dmg$/.test(this.href)) setTimeout(function () { location.hash = 'download'; }, 400);
  });
})();

// Words and paintings rise in as they come into view (style.css, .rise), only for people who have not asked for less
// motion; for everyone else, and without IntersectionObserver, they are simply there.
(function () {
  if (!window.IntersectionObserver || !window.matchMedia('(prefers-reduced-motion: no-preference)').matches) return;
  var seen = new IntersectionObserver(function (all) {
    all.forEach(function (e) { if (e.isIntersecting) { e.target.classList.add('in'); seen.unobserve(e.target); } });
  }, { threshold: .2 });
  document.querySelectorAll('.letter p, .side .text, .side picture, .ads picture, .foot-art').forEach(function (e) {
    e.classList.add('rise');
    seen.observe(e);
  });
})();

// Sign up: the email goes to the form's own address, and Leave any time and Undo send it to the leave address, which
// deletes it.
(function () {
  var form = document.getElementById('join-form');
  if (!form) return;
  function el(name) { return document.getElementById('join-' + name); }
  var title = el('title'), line = el('line'), email = el('email'), send = el('send'), error = el('error'), keep = el('keep');
  var leave = el('leave'), undo = el('undo'), back = el('back');
  var words = {
    join: { title: title.textContent, line: '', send: send.textContent, sending: 'Signing up…',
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
    tell(words[mode].line);
    send.textContent = words[mode].send;
    form.hidden = false;
    undo.hidden = true;
    keep.hidden = mode === 'leave';
    back.hidden = mode === 'join';
  }
  function finish() {
    title.textContent = words[mode].done;
    tell(mode === 'join' ? 'The next Loon goes to ' + email.value + '.' : 'Your email is deleted.');
    form.hidden = keep.hidden = true;
    back.hidden = mode === 'join';
    undo.hidden = mode === 'leave';
    title.tabIndex = -1;
    title.focus();
  }
  // The line under the title is there only when it has something to say.
  function tell(text) { line.textContent = text; line.hidden = !text; }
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
})();
