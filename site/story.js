// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The page's story: the small Loon stays on screen while the page scrolls, and moves from one idea to the next. Each idea
// is a section in index.html: its words, where they stand, how the small Loon is framed (data-look) and what it shows
// (data-scenes, in demo.js). It rests for the first half of an idea's scroll and moves in the second.
// The paintings behind it follow the same steps: data-art names the one an idea stands on, darkened behind the small Loon
// and clear on the first screen and on a .plate, where the small Loon is away below the screen.
// With reduced motion it stands in one place and only what it shows changes. On a very short screen, and without
// scripts, there is no story and the words follow the small Loon down the page.
(function () {
  var story = document.querySelector('.story'), loon = window.loonStory;
  if (!story || !loon) return;
  var stage = story.querySelector('.stage'), pond = story.querySelector('.pond'), pitch = story.querySelector('.pitch');
  var beats = [].slice.call(story.querySelectorAll('.beats section'));
  var still = window.matchMedia('(prefers-reduced-motion: reduce)'), tall = window.matchMedia('(min-height: 540px)');
  var art = [].slice.call(story.querySelectorAll('.art picture')), dim = story.querySelector('.dim'), shade = story.querySelector('.shade');
  var STEP = .95, DIM = .64, frames = [], W = 0, H = 0, showing = '', idle = 0, held = null;
  story.style.setProperty('--beats', beats.length);

  // Which painting is behind the opening and each idea, by its place in the page; none is ever followed by an earlier one.
  var behind = [0];
  beats.forEach(function (b) { var n = art.map(function (p) { return p.getAttribute('data-art'); }).indexOf(b.getAttribute('data-art')); behind.push(n < 0 ? behind[behind.length - 1] : n); });

  // The words over a painting wait until the small Loon has left them.
  var alone = [false].concat(beats.map(function (b) { return b.classList.contains('plate'); }));

  // Where the small Loon stands for the opening and each idea: its top left corner and its size.
  function measure() {
    var w = pond.offsetWidth, h = pond.offsetHeight, wide = window.innerWidth >= 1000;
    var pad = parseFloat(getComputedStyle(beats[0])[wide ? 'left' : 'paddingLeft']), side = pond.querySelector('.ld-side').offsetWidth + 6;
    W = stage.clientWidth; H = stage.clientHeight;
    function fit(room) { return Math.min(1, room / h); }
    function mid(s) { return Math.max(24, (H - h * s) / 2); }
    var looks;
    if (wide) {
      var cap = beats[0].offsetWidth, s = Math.min(fit(H - 64), (W - 2 * pad - cap - 56) / w), big = Math.min(1.42, Math.max(s, (H - 56) / h)), near = Math.min(1.22, big);
      var top = beats[beats.length - 1].offsetHeight + 24, last = fit(H - top - 28);
      looks = {
        rest: { x: W - pad - w * s, y: mid(s), s: s },
        sidebar: { x: pad + cap + 56, y: mid(big), s: big },
        over: { x: pad, y: mid(s), s: s },
        page: { x: W - pad - cap - 56 - w * near, y: mid(near), s: near },
        whole: { x: (W - w * last) / 2, y: top, s: last }
      };
    } else {
      var y = Math.max.apply(null, beats.filter(function (b, n) { return !alone[n + 1]; }).map(function (b) { return b.offsetHeight; })) + 20, f = fit(H - y - 24), x = (W - w * f) / 2;
      looks = {
        rest: { x: x, y: y, s: f }, over: { x: x, y: y, s: f }, whole: { x: x, y: y, s: f },
        sidebar: { x: (W - w) / 2, y: y, s: Math.max(f, 1.3) },
        page: { x: W - (W - w) / 2 - w * 1.18 * f, y: y, s: 1.18 * f }
      };
    }
    // Nothing moves, so there is one place for every idea: beside words that all stand on the left.
    if (still.matches) looks.sidebar = looks.over = looks.page = looks.rest;
    // Away has no frame of its own: it is below the one before it or the one after it.
    frames = [null].concat(beats.map(function (b) { return looks[b.getAttribute('data-look')] || null; }));
  }
  function where() { return Math.min(beats.length, Math.max(0, -story.getBoundingClientRect().top / (H * STEP))); }
  // What a visitor does in the small Loon stays until the page has scrolled a whole idea away from it.
  function hold() { if (loon.settle) held = where(); }
  function ease(t) { return t < .5 ? 4 * t * t * t : 1 - Math.pow(2 - 2 * t, 3) / 2; }
  function between(t, a, b) { return Math.min(1, Math.max(0, (t - a) / (b - a))); }
  function below(frame) { return { x: frame.x, y: H + 60, s: frame.s }; }
  function mix(a, b, t) { return a + (b - a) * t; }
  function backdrop(i, move) {
    var from = behind[i], to = behind[i + 1], next = behind[Math.min(behind.length - 1, i + 2)];
    art.forEach(function (p, n) {
      // A painting is fetched once it is the next one, and stays.
      if (n >= from && n <= next) p.hidden = false;
      var seen = n === from ? 1 : n === to ? move : 0;
      p.style.opacity = seen;
      p.style.visibility = seen ? '' : 'hidden';
    });
    function clear(n) { return !frames[n]; }
    function shaded(n) { return clear(n) && !(n && beats[n - 1].classList.contains('light')); }
    dim.style.opacity = mix(clear(i) ? 0 : DIM, clear(i + 1) ? 0 : DIM, move);
    shade.style.opacity = mix(shaded(i) ? 1 : 0, shaded(i + 1) ? 1 : 0, move);
  }
  function show(name) { if (name !== showing) { showing = name; loon.scene(name); } }
  function place(el, seen, shift) {
    el.style.opacity = seen;
    el.style.transform = still.matches ? '' : 'translate3d(0,' + shift.toFixed(1) + 'px,0)';
  }
  function draw() {
    if (!frames.length) return;
    var at = where(), i = Math.min(beats.length - 1, Math.floor(at)), f = at - i;
    var move = still.matches ? (f >= .5 ? 1 : 0) : ease(between(f, .45, 1)), a = frames[i], b = frames[i + 1];
    // Where nothing moves, the small Loon comes and goes in its place.
    pond.style.opacity = still.matches && !(move ? b : a) ? 0 : 1;
    if (still.matches) a = b = (move ? b : a) || a || b;
    a = a || below(b); b = b || below(a);
    pond.style.transform = 'translate(' + mix(a.x, b.x, move).toFixed(2) + 'px,' + mix(a.y, b.y, move).toFixed(2) + 'px) scale(' + mix(a.s, b.s, move).toFixed(4) + ')';
    backdrop(i, move);
    [pitch].concat(beats).forEach(function (el, n) {
      var d = at - n, out = still.matches ? (d < .5 ? 1 : 0) : 1 - between(d, .42, .66), into = still.matches ? (d >= -.5 ? 1 : 0) : alone[n] ? between(d, -.14, 0) : between(d, -.3, -.04);
      place(el, n === 0 ? out : n === beats.length ? into : Math.min(out, into), d > 0 ? -60 * between(d, .42, .66) : 50 * (1 - into));
    });
    pitch.style.visibility = at > .7 ? 'hidden' : '';
    // What it shows changes as an idea arrives, and again while the idea rests.
    var now = Math.min(beats.length, Math.floor(at + .3)), scenes = now ? beats[now - 1].getAttribute('data-scenes').split(' ') : ['home'];
    if (held !== null && Math.abs(at - held) < 1) return;
    if (held !== null) { held = null; showing = ''; }
    show(scenes[Math.min(scenes.length - 1, Math.max(0, Math.floor((at + .3 - now) / .8 * scenes.length)))]);
  }
  function scrolled() {
    if (!story.classList.contains('on')) return;
    if (arriving) return settle();
    story.classList.add('moving');
    clearTimeout(idle);
    // Letting go of the layer has the browser draw the small Loon's words again at the size they now have.
    idle = setTimeout(function () { story.classList.remove('moving'); }, 160);
    // Browsers send this once a frame, just before they draw it. A page in the background gets no animation frames.
    draw();
  }
  // The end of the story, where the small Loon is whole, with whatever the visitor just did in it left as it is.
  function settle() {
    held = beats.length;
    window.scrollTo({ top: story.getBoundingClientRect().top + window.scrollY + beats.length * H * STEP, behavior: 'instant' });
    draw();
  }
  function set() {
    var on = tall.matches;
    story.classList.toggle('on', on);
    story.classList.toggle('calm', on && still.matches);
    loon.settle = on ? settle : null;
    if (on) { measure(); if (arriving) settle(); else draw(); return; }
    art.forEach(function (p, n) { p.hidden = n > 0; });
    [pitch, pond, dim, shade].concat(beats, art).forEach(function (el) { el.style.transform = el.style.opacity = el.style.visibility = ''; });
    show('home');
  }
  // demo.js has already opened the part this address names, before there was a story to bring the small Loon to rest.
  // While the page loads, and for as long as it waits in a background tab, the browser scrolls to that part by itself and
  // would leave the small Loon cut off or the story back at its start, so it is brought to rest again until then.
  var to = document.getElementById(location.hash.slice(1)), arriving = !!to && pond.contains(to);
  function arrived() { arriving = false; }
  function seen() { if (document.readyState === 'complete' && !document.hidden) setTimeout(arrived, 500); }
  // Only what scrolls the page ends the wait. A letter typed or a press in the small Loon must not: Safari's own scroll to
  // the top can come after it, and would take away the part the visitor is using.
  function scrolling(e) {
    if (e.type === 'keydown' && !/^(Arrow(Up|Down)|Page(Up|Down)|Home|End|Tab| )$/.test(e.key)) return;
    if (/^(keydown|pointerdown)$/.test(e.type) && pond.contains(e.target)) return;
    arrived();
  }
  if (arriving) {
    ['wheel', 'touchmove', 'pointerdown', 'keydown'].forEach(function (type) { window.addEventListener(type, scrolling, { passive: true, capture: true }); });
    window.addEventListener('load', function () { setTimeout(function () { if (arriving && loon.settle) settle(); seen(); }, 0); });
    document.addEventListener('visibilitychange', seen);
  }
  set();
  [pond, document.getElementById('loon-guide')].forEach(function (el) { ['pointerdown', 'click', 'keydown'].forEach(function (type) { el.addEventListener(type, hold, true); }); });
  // The keyboard can reach the small Loon while it is away.
  pond.addEventListener('focusin', function () { if (loon.settle && !frames[Math.round(where())]) settle(); });
  window.addEventListener('scroll', scrolled, { passive: true });
  new ResizeObserver(set).observe(stage);
  if (document.fonts) document.fonts.ready.then(set);
  [still, tall].forEach(function (m) { m.addEventListener('change', set); });
})();
