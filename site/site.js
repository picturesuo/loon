// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Clips play only while on screen, so a phone downloads the ones a visitor scrolls to. With reduced motion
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

// The slide: on a wide screen a contents row (or keys 1 to 6) moves the contents into the rail and opens that section
// beside it; Esc or the name goes back to the title page. Each section keeps its #address, so links from elsewhere
// and the browser's Back button land on the same place. Narrow screens keep the scrolling page and plain anchors.
(function () {
  var lp = document.getElementById('lp');
  if (!lp) return;
  var wide = window.matchMedia('(min-width: 900px)');
  var rows = lp.querySelectorAll('.row');
  var panes = lp.querySelectorAll('.pane');
  var order = Array.prototype.map.call(rows, function (r) { return r.dataset.go; });
  var stage = lp.querySelector('.stage');
  var here = document.getElementById('trail-here');
  var status = document.getElementById('open-status');

  function show(id) {
    lp.dataset.mode = id ? 'open' : 'main';
    panes.forEach(function (p) { p.classList.toggle('on', p.dataset.pane === id); });
    rows.forEach(function (r) {
      if (r.dataset.go === id) r.setAttribute('aria-current', 'true');
      else r.removeAttribute('aria-current');
    });
    var row = id && lp.querySelector('.row[data-go="' + id + '"] .row-title');
    here.textContent = row ? row.textContent : '';
    status.textContent = row ? row.textContent + ' is open. Escape goes back to the contents.' : '';
    stage.scrollTop = 0;
  }
  function go(id) {
    if (id === (lp.dataset.mode === 'open' ? lp.querySelector('.pane.on').dataset.pane : null)) return;
    show(id);
    history.pushState(null, '', id ? '#' + id : location.pathname + location.search);
    if (id) {
      var h = lp.querySelector('.pane.on h2');
      h.tabIndex = -1;
      h.focus({ preventScroll: true });
    }
  }
  function fromAddress() {
    var id = location.hash.slice(1);
    show(order.indexOf(id) >= 0 ? id : null);
  }

  if (wide.matches) fromAddress();
  // The first paint takes its place without easing, so an address that opens a section lands there at once.
  requestAnimationFrame(function () { requestAnimationFrame(function () { lp.dataset.ready = ''; }); });
  window.addEventListener('popstate', function () { if (wide.matches) fromAddress(); });

  rows.forEach(function (r) {
    r.addEventListener('click', function (e) {
      if (!wide.matches) return;
      e.preventDefault();
      go(r.dataset.go);
    });
  });
  lp.querySelectorAll('[data-home]').forEach(function (a) {
    a.addEventListener('click', function (e) {
      if (!wide.matches) return;
      e.preventDefault();
      go(null);
    });
  });
  document.addEventListener('keydown', function (e) {
    if (!wide.matches || e.metaKey || e.ctrlKey || e.altKey || e.defaultPrevented) return;
    var t = e.target;
    if (t && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName))) return;
    var n = parseInt(e.key, 10);
    if (n >= 1 && n <= order.length) { e.preventDefault(); go(order[n - 1]); }
    else if (e.key === 'Escape' && lp.dataset.mode === 'open') { e.preventDefault(); go(null); }
  });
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
