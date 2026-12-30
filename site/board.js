// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// requests.html: the Open and Done tabs, Show all, and votes. Without JavaScript both lists show in full and nobody
// votes. Cloudflare's robot check loads at the first vote and never before, so reading the board contacts no other
// site but join.loonbrowser.com, which count.js tells of the view.
(function () {
  var board = document.getElementById('board');
  var tabs = board.querySelector('.tabs');
  var SERVICE = 'https://board.loonbrowser.com';
  var SHOWN = 8;

  // Tabs. They are ordinary links to the two lists, which is how they work without JavaScript.
  var lists = [].slice.call(board.querySelectorAll('.list'));
  board.classList.add('tabbed');
  tabs.setAttribute('role', 'tablist');
  tabs.querySelectorAll('a').forEach(function (tab) {
    tab.setAttribute('role', 'tab');
    var list = document.getElementById(tab.hash.slice(1));
    list.setAttribute('role', 'tabpanel');
    list.setAttribute('aria-label', tab.firstChild.textContent.trim());
  });
  // A link to a list or to one item opens the list it is in.
  function choose(hash) {
    var target = hash && document.getElementById(hash);
    var list = target && target.closest('.list');
    var id = list && lists.indexOf(list) >= 0 ? list.id : 'open';
    lists.forEach(function (list) { list.hidden = list.id !== id; });
    tabs.querySelectorAll('a').forEach(function (tab) { tab.setAttribute('aria-selected', tab.hash === '#' + id); });
  }
  tabs.addEventListener('click', function (event) {
    var tab = event.target.closest('a');
    if (!tab) return;
    event.preventDefault();
    history.replaceState(null, '', tab.hash);
    choose(tab.hash.slice(1));
  });
  window.addEventListener('hashchange', function () { choose(location.hash.slice(1)); });
  choose(location.hash.slice(1));

  // Show all: a long list shows its first few until asked, or in full when a link leads to one of its items.
  var aimed = location.hash && document.getElementById(location.hash.slice(1));
  lists.forEach(function (list) {
    var items = list.querySelectorAll('.it');
    if (items.length <= SHOWN + 2 || (aimed && aimed.classList.contains('it') && list.contains(aimed))) return;
    [].slice.call(items, SHOWN).forEach(function (item) { item.hidden = true; });
    var more = document.createElement('button');
    more.type = 'button';
    more.className = 'all';
    more.textContent = 'Show all ' + items.length;
    more.addEventListener('click', function () {
      items.forEach(function (item) { item.hidden = false; });
      more.remove();
      items[SHOWN].querySelector('h3').focus();
    });
    list.appendChild(more);
    items.forEach(function (item) { item.querySelector('h3').tabIndex = -1; });
  });

  // Votes. The browser keeps a random number, which lets it change its vote, and the votes it gave.
  var key = board.getAttribute('data-key');
  var groups = [].slice.call(board.querySelectorAll('.vote'));
  if (!key || !groups.length) return;
  var said = board.querySelector('[data-said]');
  var store = window.localStorage;
  var browser = store.getItem('loon-browser');
  if (!/^[0-9a-f]{32}$/.test(browser || '')) {
    browser = [].map.call(crypto.getRandomValues(new Uint8Array(16)), function (byte) { return (byte + 256).toString(16).slice(1); }).join('');
  }
  var given = {};
  try { given = JSON.parse(store.getItem('loon-votes')) || {}; } catch (error) { given = {}; }
  function show(group) {
    var vote = given[group.getAttribute('data-item')] || 0;
    group.querySelectorAll('button').forEach(function (button) {
      button.hidden = false;
      button.setAttribute('aria-pressed', String(Number(button.getAttribute('data-vote')) === vote));
    });
  }
  groups.forEach(show);

  // Every vote needs a fresh answer from the robot check, shown in the row voted on and removed once it has answered.
  var check = null;
  function load() {
    if (check) return check;
    check = new Promise(function (done, failed) {
      window.loonCheckReady = done;
      var script = document.createElement('script');
      script.src = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit&onload=loonCheckReady';
      script.async = true;
      script.onerror = failed;
      document.head.appendChild(script);
    });
    check.catch(function () { check = null; });
    return check;
  }
  function pass(item) {
    return load().then(function () {
      return new Promise(function (done, failed) {
        var box = document.createElement('div');
        box.className = 'check';
        item.appendChild(box);
        var widget = null;
        function end(token) {
          if (widget !== null) window.turnstile.remove(widget);
          box.remove();
          if (token) done(token); else failed();
        }
        widget = window.turnstile.render(box, {
          sitekey: key,
          appearance: 'interaction-only',
          // The normal box is 300 px wide, more than a narrow phone's row.
          size: item.clientWidth < 300 ? 'compact' : 'normal',
          callback: end,
          // The box holds an empty widget until the check asks for a click; it gets room only then, so the rows below
          // do not move on a vote that needs none.
          'before-interactive-callback': function () { box.classList.add('shown'); },
          'error-callback': function () { end(null); },
          'expired-callback': function () { end(null); },
          'timeout-callback': function () { end(null); }
        });
      });
    });
  }

  // One vote at a time: while it is checked and sent, the pressed arrow shows the new vote and the others wait, dimmed.
  var busy = false;
  function wait(pressed) {
    groups.forEach(function (group) {
      group.querySelectorAll('button').forEach(function (button) {
        if (pressed && button !== pressed) button.setAttribute('aria-disabled', 'true'); else button.removeAttribute('aria-disabled');
      });
    });
  }
  board.addEventListener('click', function (event) {
    var button = event.target.closest('.vote button');
    if (!button || busy) return;
    var group = button.closest('.vote'), item = group.getAttribute('data-item');
    var row = group.parentNode, text = row.querySelector('.tx');
    var pressed = Number(button.getAttribute('data-vote'));
    var vote = given[item] === pressed ? 0 : pressed;
    busy = true;
    wait(button);
    group.querySelectorAll('button').forEach(function (each) {
      each.setAttribute('aria-pressed', String(Number(each.getAttribute('data-vote')) === vote));
    });
    text.appendChild(said);
    said.textContent = '';
    pass(row).then(function (token) {
      var form = new URLSearchParams({ item: item, browser: browser, vote: String(vote), 'cf-turnstile-response': token });
      var stop = new AbortController();
      var timer = setTimeout(function () { stop.abort(); }, 15000);
      return fetch(SERVICE + '/vote', { method: 'POST', body: form, signal: stop.signal }).then(function (answer) {
        return answer.json().then(function (body) { clearTimeout(timer); return { status: answer.status, score: body.score }; });
      });
    }).then(function (answer) {
      if (typeof answer.score === 'number') group.querySelector('b').textContent = answer.score;
      if (answer.status === 200) {
        if (vote) given[item] = vote; else delete given[item];
        store.setItem('loon-browser', browser);
        store.setItem('loon-votes', JSON.stringify(given));
      } else {
        said.textContent = answer.status === 429 ? 'Your network has given all its votes for today. Try again tomorrow.' : 'That vote didn’t count. Try again.';
      }
    }, function () {
      said.textContent = 'That vote didn’t count. Try again.';
    }).then(function () {
      show(group);
      busy = false;
      wait(null);
    });
  });
})();
