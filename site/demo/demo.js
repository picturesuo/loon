// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A working drawing of Loon's window for the website: a sidebar with favourites, kept tabs, a folder and today's
// tabs in three spaces, the launcher, drag-to-split, Peek and a web search, with five steps under it that tick as they
// are done.
// It is the whole demo: the page includes it once, after an element with id="loon-demo" that holds a still
// picture, and this script swaps the picture for the window once demo.css (beside it) has loaded, so the page
// never shows the window unstyled. Without JavaScript the picture stays. Only a search the visitor makes goes to
// the network: Wikipedia's search and page summaries, since a search engine's results are closed to other sites; a link
// under the results hands the same words to a full search engine in a new browser tab.
//
// Loon's own keys are ⌘ keys, which a web page cannot take from the browser it runs in, so the drawing answers
// plain T for the launcher and Escape to close; everything else is a button, reachable with Tab.
(function () {
  var mount = document.getElementById('loon-demo');
  if (!mount || !document.querySelector) return;
  var script = document.currentScript;
  var base = script && script.src ? script.src.replace(/[^/]*$/, '') : 'demo/';
  var still = window.matchMedia('(prefers-reduced-motion: reduce)');
  var touch = window.matchMedia('(hover: none)');

  // --- What is in the window ------------------------------------------------------------------------------------
  var P = {
    mail: { t: 'Mail', h: 'mail.example', fav: '#2f7de1', glyph: 'mail', band: '#2f6fc4', sub: 'Three new messages.', cards: [['Ferry club', 'Saturday crossing is on.'], ['Dana', 'Photos from the dock.'], ['Library', 'Your hold is ready.']] },
    cal: { t: 'Calendar', h: 'calendar.example', fav: '#e0523f', glyph: 'cal', band: '#c8473a', sub: 'Two things today.', cards: [['9:00', 'Swim at the lake.'], ['18:30', 'Dinner with Sam.']] },
    music: { t: 'Music', h: 'music.example', fav: '#d6457a', glyph: 'music', band: '#a8325f', sub: 'Playing: Morning on the water.', cards: [['Lake songs', '24 songs.'], ['Rainy day', '18 songs.']] },
    notes: { t: 'Field notes', h: 'notes.example', band: '#1d2b4a', sub: 'Loons dive up to sixty metres for fish.', cards: [['Lake survey', 'Short notes, saved for later.'], ['Calls at dusk', 'Updated this morning.'], ['Nesting map', 'Three new entries.']], link: 'calls' },
    calls: { t: 'Why loons call at night', h: 'birds.example', band: '#24524a', sub: 'Four calls, and what each one means.', cards: [['Wail', 'Where are you?'], ['Tremolo', 'Something is wrong.'], ['Yodel', 'Only the males.'], ['Hoot', 'Here I am.']] },
    cabin: { t: 'Cabin checklist', h: 'cabin.example', band: '#8a5a32', sub: 'Six things before Friday.', cards: [['Firewood', 'Two bundles.'], ['Canoe', 'Check the paddles.']] },
    ferry: { t: 'Ferry times', h: 'ferry.example', band: '#2a6a8a', sub: 'Every hour from seven.', cards: [['Next boat', '10:00 from the north dock.'], ['Last boat', '21:00.']] },
    weather: { t: 'Lake weather', h: 'weather.example', band: '#3b7fb5', sub: 'Sunny, light wind from the west.', cards: [['Water', '19 °C.'], ['Sunset', '20:41.']] },
    canoe: { t: 'Canoe rentals', h: 'canoe.example', band: '#9a6b2e', sub: 'Open until sunset.', cards: [['Two seats', '$20 an hour.'], ['Kayak', '$15 an hour.']] },
    trail: { t: 'Trail map', h: 'trail.example', band: '#2d8a4e', sub: 'Lakeshore loop, 7.4 km.', cards: [['Trailhead', 'Parking for twelve cars.'], ['Lookout', 'Best at sunrise.'], ['Campsite', 'Three new spots.']] },
    sky: { t: 'Night sky', h: 'sky.example', band: '#4650c0', sub: 'Clear tonight after nine.', cards: [['Moon', 'Waxing, 62 percent.'], ['Meteors', 'Twelve an hour.']] },
    recipes: { t: 'Weeknight recipes', h: 'recipes.example', band: '#c0582f', sub: 'Dinner in thirty minutes.', cards: [['Lake trout', 'Lemon and dill.'], ['Wild rice soup', 'Makes four bowls.']] },
    market: { t: 'Farmers market', h: 'market.example', band: '#7a8a2a', sub: 'Saturdays, eight to noon.', cards: [['Berries', 'First of the year.'], ['Bread', 'Sourdough until ten.']] },
    plan: { t: 'Team plan', h: 'plan.example', band: '#5b4bb0', sub: 'Three goals for spring.', cards: [['Ship the guide', 'Due in two weeks.'], ['Hire', 'One designer.']] },
    review: { t: 'Design review', h: 'review.example', band: '#a0442f', sub: 'Thursday at two.', cards: [['Sidebar', 'Five comments.'], ['Icons', 'Approved.']] },
    docs: { t: 'Meeting notes', h: 'docs.example', band: '#38606e', sub: 'Edited an hour ago.', cards: [['Decisions', 'Keep it simple.'], ['Next', 'Write the release notes.']] }
  };
  var FAVS = ['mail', 'cal', 'music'];
  var S = {
    cur: 0,
    spaces: [
      { name: 'Home', icon: 'loon', accent: '#237a9e', kept: ['notes', { name: 'Lake house', open: true, items: ['cabin', 'ferry'] }], today: ['weather', 'canoe'], sel: 'notes', split: null, showSplit: false, focus: 0 },
      { name: 'Weekend', icon: 'leaf', accent: '#2e8b57', kept: [{ name: 'Outdoors', open: true, items: ['trail', 'sky'] }], today: ['recipes', 'market'], sel: 'recipes', split: null, showSplit: false, focus: 0 },
      { name: 'Work', icon: 'case', accent: '#c4671f', kept: ['plan'], today: ['review', 'docs'], sel: 'review', split: null, showSplit: false, focus: 0 }
    ],
    // Pages with a loaded page, and the last ones looked at, newest first, across every space.
    loaded: { notes: true, weather: true, canoe: true, recipes: true, market: true, review: true, docs: true },
    recent: ['notes', 'weather', 'recipes', 'canoe', 'review', 'market'],
    peek: null,
    launcher: null,
    searches: 0,
    done: {}
  };
  // `touch` is the same step in the words of a screen with no pointer or keys.
  var STEPS = [
    { id: 'space', title: 'Switch spaces', how: 'Click the leaf or the case at the bottom of the sidebar.', touch: 'Tap the leaf or the case at the bottom of the sidebar.' },
    { id: 'launcher', title: 'Open the launcher', how: 'Press <kbd>T</kbd>, type “music” and press Return. <span class="ld-nw">In Loon it’s <kbd>⌘</kbd><kbd>T</kbd>.</span>', touch: 'Tap New Tab, type “music” and tap Music.' },
    { id: 'split', title: 'Make a split', how: 'Drag a tab from the sidebar to the edge of the page.', touch: 'In Loon you drag a tab to the edge of the page.' },
    { id: 'peek', title: 'Peek at a link', how: 'In Field notes, click the link. <span class="ld-nw"><kbd>Esc</kbd> closes it.</span>', touch: 'In Field notes, tap the link.' },
    { id: 'search', title: 'Search the web', how: 'Press <kbd>T</kbd>, type anything and press Return, then open a result.', touch: 'Tap New Tab, type anything, then open a result.' }
  ];

  // --- Drawing ---------------------------------------------------------------------------------------------------
  var STROKE = 'fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"';
  var I = {
    back: '<path d="M10 3.5 5.5 8l4.5 4.5" ' + STROKE + '/>',
    fwd: '<path d="M6 3.5 10.5 8 6 12.5" ' + STROKE + '/>',
    reload: '<path d="M12.8 8.6A4.9 4.9 0 1 1 11.4 4.4M12.2 2.4v2.5H9.7" ' + STROKE + '/>',
    side: '<rect x="2" y="3" width="12" height="10" rx="2" ' + STROKE + '/><path d="M6 3.2v9.6" ' + STROKE + '/>',
    x: '<path d="m4.8 4.8 6.4 6.4m0-6.4-6.4 6.4" ' + STROKE + '/>',
    plus: '<path d="M8 3.2v9.6M3.2 8h9.6" ' + STROKE + '/>',
    search: '<circle cx="7" cy="7" r="4.4" ' + STROKE + '/><path d="m10.3 10.3 3.2 3.2" ' + STROKE + '/>',
    folder: '<path d="M2 4.6c0-.8.6-1.4 1.4-1.4h2.7l1.5 1.5h5c.8 0 1.4.6 1.4 1.4v5.3c0 .8-.6 1.4-1.4 1.4H3.4c-.8 0-1.4-.6-1.4-1.4Z" ' + STROKE + '/>',
    chev: '<path d="m4.8 6.3 3.2 3.2 3.2-3.2" ' + STROKE + '/>',
    tray: '<path d="M8 2.5v7.2m0 0L5.2 7M8 9.7 10.8 7M3 12.8h10" ' + STROKE + '/>',
    lock: '<rect x="4" y="7.2" width="8" height="6" rx="1.4" ' + STROKE + '/><path d="M5.7 7.2V5.6a2.3 2.3 0 0 1 4.6 0v1.6" ' + STROKE + '/>',
    // Theme.loonIcon, the Home space's loon on the water, turned to SVG's downward y; the eye and collar stay clear.
    loon: '<path fill="currentColor" fill-rule="evenodd" d="M0.9 9.1C2.6 8.3 4.3 7.3 6.2 7.3C7.3 7.3 8.3 7.7 9 7.5C9.5 6.8 9.3 5.6 9.6 4.6C9.9 3.5 10.8 2.7 11.9 2.7C12.5 2.7 12.9 2.95 13.2 3.25L15.5 4.05L13.1 4.45C12.6 4.8 12.1 5.5 12 6.4C11.9 7.5 12.7 8.3 12.3 9.4C11.9 10.6 10.2 11.3 8.2 11.3C5.2 11.3 2.6 10.6 0.9 9.1ZM9.2 5.45L12.4 5.85L12.4 6.6L9.2 6.2ZM11.55 3.6a.45.45 0 1 0 .9 0a.45.45 0 1 0-.9 0Z"/><path d="M2.6 13.3H9.4M11.4 13.3h2.2" stroke="currentColor" stroke-width="1.1" stroke-linecap="round"/>',
    leaf: '<path d="M3.2 12.8C3.2 6.9 6.8 3.2 12.8 3.2c0 6-3.7 9.6-9.6 9.6Zm0 0 5.4-5.4" ' + STROKE + '/>',
    case: '<rect x="2.2" y="5" width="11.6" height="8.2" rx="1.6" ' + STROKE + '/><path d="M5.8 5V3.6c0-.4.3-.7.7-.7h3c.4 0 .7.3.7.7V5M2.2 8.6h11.6" ' + STROKE + '/>',
    split: '<rect x="2" y="3" width="12" height="10" rx="2" ' + STROKE + '/><path d="M8 3.2v9.6" ' + STROKE + '/>',
    grow: '<path d="M9.5 3H13v3.5M13 3 9 7M6.5 13H3V9.5M3 13l4-4" ' + STROKE + '/>',
    left: '<path d="M13 8H3m4.2-4.2L3 8l4.2 4.2" ' + STROKE + '/>',
    right: '<path d="M3 8h10M8.8 3.8 13 8l-4.2 4.2" ' + STROKE + '/>',
    link: '<path d="M6.8 9.2a2.6 2.6 0 0 0 3.7 0l2-2a2.6 2.6 0 0 0-3.7-3.7l-.9.9M9.2 6.8a2.6 2.6 0 0 0-3.7 0l-2 2a2.6 2.6 0 0 0 3.7 3.7l.9-.9" ' + STROKE + '/>',
    wand: '<path d="m10.4 1.8 1 2.9 2.9 1-2.9 1-1 2.9-1-2.9-2.9-1 2.9-1Z" fill="currentColor" stroke="currentColor" stroke-width="1" stroke-linejoin="round"/><path d="m2.2 13.8 6.2-6.2" ' + STROKE + '/>',
    mail: '<rect x="2.5" y="4" width="11" height="8" rx="1.5" fill="none" stroke="#fff" stroke-width="1.5"/><path d="m3 5 5 4 5-4" fill="none" stroke="#fff" stroke-width="1.5" stroke-linejoin="round"/>',
    cal: '<rect x="2.5" y="3.5" width="11" height="10" rx="2" fill="none" stroke="#fff" stroke-width="1.5"/><path d="M2.5 6.8h11M5.5 2.2v2.6m5-2.6v2.6" stroke="#fff" stroke-width="1.5" stroke-linecap="round"/>',
    music: '<path d="M6 11.5V4l6.5-1.5V10" fill="none" stroke="#fff" stroke-width="1.5" stroke-linejoin="round"/><circle cx="4.6" cy="11.6" r="1.6" fill="#fff"/><circle cx="11.1" cy="10.1" r="1.6" fill="#fff"/>'
  };
  function svg(name, size) {
    size = size || 16;
    return '<svg class="ld-i" viewBox="0 0 16 16" width="' + size + '" height="' + size + '" aria-hidden="true">' + I[name] + '</svg>';
  }
  function esc(s) { return String(s).replace(/[&<>"]/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]; }); }
  // Theme.monogram: a site with no icon shows its initial on a muted colour that stays the same for its host.
  function hue(host) { var h = 0; for (var i = 0; i < host.length; i++) h = (h * 31 + host.charCodeAt(i)) % 360; return h; }
  function icon(id) {
    var p = P[id];
    if (p.fav) return '<span class="ld-site ld-glyph" style="background:' + p.fav + '"><svg viewBox="0 0 16 16" width="12" height="12" aria-hidden="true">' + I[p.glyph] + '</svg></span>';
    return '<span class="ld-site" style="background:hsl(' + hue(p.h) + ' 22% 51%)" aria-hidden="true">' + p.h.replace(/^en\./, '').charAt(0).toUpperCase() + '</span>';
  }
  function space() { return S.spaces[S.cur]; }
  function shown(s) { s = s || space(); return s.showSplit && s.split ? s.split[s.focus] : s.sel; }
  function keptIds(s) {
    var out = [];
    s.kept.forEach(function (k) { if (typeof k === 'string') out.push(k); else out.push.apply(out, k.items); });
    return out;
  }
  function spaceOf(id) {
    for (var i = 0; i < S.spaces.length; i++) if (inSpace(S.spaces[i], id)) return i;
    return -1;
  }
  function inSpace(s, id) { return keptIds(s).indexOf(id) >= 0 || s.today.indexOf(id) >= 0; }

  var root, side, main, peekEl, scrim, stepsEl, live, lastSpace = 0, opener = null;

  function build() {
    var fig = document.createElement('div');
    fig.className = 'ld';
    fig.innerHTML =
      '<div class="ld-frame"><div class="ld-win" role="group" aria-label="A working drawing of Loon\'s window">' +
        '<div class="ld-side"></div><div class="ld-main"></div>' +
        '<div class="ld-peek" hidden></div><div class="ld-scrim" hidden></div>' +
      '</div></div>' +
      '<p class="ld-note">A working drawing of Loon. Only a search leaves this page, to Wikipedia.</p>' +
      '<ol class="ld-steps"></ol><p class="ld-sr" role="status"></p>';
    root = fig;
    side = fig.querySelector('.ld-side');
    main = fig.querySelector('.ld-main');
    peekEl = fig.querySelector('.ld-peek');
    scrim = fig.querySelector('.ld-scrim');
    stepsEl = fig.querySelector('.ld-steps');
    live = fig.querySelector('.ld-sr');
    return fig;
  }

  function rowHTML(id, cls) {
    var s = space();
    var on = !s.showSplit && s.sel === id;
    var row = '<button type="button" class="ld-row' + (cls ? ' ' + cls : '') + (on ? ' on' : '') + '" data-open="' + id + '" data-k="row-' + id + '"' +
      (on ? ' aria-current="page"' : '') + '>' + icon(id) + '<span class="ld-t">' + esc(P[id].t) + '</span></button>';
    if (!on) return row;
    return '<div class="ld-shown">' + row + '<button type="button" class="ld-close" data-act="close" data-k="close" aria-label="Close ' + esc(P[id].t) + '" title="Close">' + svg('x', 12) + '</button></div>';
  }
  function splitHTML(s) {
    var on = s.showSplit;
    return '<button type="button" class="ld-split' + (on ? ' on' : '') + '" data-act="show-split" data-k="split"' + (on ? ' aria-current="page"' : '') +
      ' aria-label="Split view: ' + s.split.map(function (id) { return esc(P[id].t); }).join(' and ') + '">' +
      s.split.map(function (id, i) {
        return '<span class="ld-half' + (on && i === s.focus ? ' focus' : '') + '">' + icon(id) + '<span class="ld-t">' + esc(P[id].t) + '</span></span>';
      }).join('') + '</button>';
  }
  function sideHTML() {
    var s = space();
    var h = '<div class="ld-top" aria-hidden="true"><span class="ld-lights"><i></i><i></i><i></i></span>' + svg('side') +
      '<span class="ld-fill"></span>' + svg('left') + svg('right') + svg('reload') + '</div>';
    h += '<button type="button" class="ld-addr" data-act="launcher" data-k="addr" aria-label="Address: ' + esc(P[shown()].h) + '. Opens the launcher">' + svg('lock', 13) +
      icon(shown()) + '<span class="ld-host">' + esc(P[shown()].h) + '</span>' + svg('wand') + '</button>';
    h += '<div class="ld-favs">' + FAVS.map(function (id) {
      var on = !s.showSplit && s.sel === id;
      return '<button type="button" class="ld-fav' + (on ? ' on' : '') + '" data-open="' + id + '" data-k="fav-' + id + '" aria-label="' + P[id].t + '" title="' + P[id].t + '"' +
        (on ? ' aria-current="page"' : '') + '>' + icon(id) + '</button>';
    }).join('') + '</div>';
    h += '<div class="ld-list' + (S.cur > lastSpace ? ' from-right' : S.cur < lastSpace ? ' from-left' : '') + '">';
    h += '<p class="ld-head">' + svg(s.icon) + '<span>' + s.name + '</span></p>';
    s.kept.forEach(function (k, fi) {
      if (typeof k === 'string') { h += rowHTML(k); return; }
      h += '<button type="button" class="ld-row ld-folder' + (k.open ? '' : ' closed') + '" data-folder="' + fi + '" data-k="folder-' + S.cur + '-' + fi + '" aria-expanded="' + k.open + '">' +
        '<span class="ld-chev">' + svg('chev', 12) + '</span>' + svg('folder') + '<span class="ld-t">' + esc(k.name) + '</span></button>';
      if (k.open) k.items.forEach(function (id) { h += rowHTML(id, 'ld-child'); });
    });
    h += '<div class="ld-line"></div>';
    h += '<button type="button" class="ld-row ld-new" data-act="launcher" data-k="new">' + svg('plus') + '<span class="ld-t">New Tab</span></button>';
    var placed = false;
    s.today.forEach(function (id) {
      if (s.split && s.split.indexOf(id) >= 0) {
        if (!placed) { h += splitHTML(s); placed = true; }
        return;
      }
      h += rowHTML(id);
    });
    if (s.split && !placed) h += splitHTML(s);
    h += '</div>';
    h += '<div class="ld-bottom"><span class="ld-dl" aria-hidden="true">' + svg('tray') + '</span><span class="ld-spaces">' +
      S.spaces.map(function (x, i) {
        return '<button type="button" class="ld-space' + (i === S.cur ? ' on' : '') + '" data-space="' + i + '" data-k="space-' + i + '" style="--ld-acc:' + x.accent + '"' +
          ' aria-label="' + x.name + ' space"' + (i === S.cur ? ' aria-current="true"' : '') + ' title="' + x.name + '">' + svg(x.icon) + '</button>';
      }).join('') + '</span><button type="button" class="ld-plus" data-act="launcher" data-k="plus" aria-label="New Tab" title="New Tab">' + svg('plus') + '</button></div>';
    return h;
  }
  function pageHTML(id) {
    var p = P[id];
    var h = '<div class="ld-band" style="background:' + p.band + '"><p class="ld-pt">' + esc(p.t) + '</p><p class="ld-ps">' + esc(p.sub) + '</p></div><div class="ld-body">';
    if (p.search) h += searchHTML(p);
    if (p.wiki) h += articleHTML(p);
    if (p.cards) h += '<div class="ld-cards">' + p.cards.map(function (c) { return '<div class="ld-card"><b>' + esc(c[0]) + '</b><span>' + esc(c[1]) + '</span></div>'; }).join('') + '</div>';
    if (p.link) h += '<button type="button" class="ld-link" data-act="peek" data-peek="' + p.link + '" data-k="link-' + id + '">' + esc(P[p.link].t) + '<span aria-hidden="true">\u00a0→</span></button>';
    return h + '</div>';
  }
  // A search here is a real one: Wikipedia answers it, since a web page may read Wikipedia's search but not a search
  // engine's. In Loon itself the person's own search engine answers.
  function searchHTML(p) {
    var h = '';
    if (p.state === 'loading') h += '<p class="ld-say" role="status">Searching…</p>';
    else if (p.state === 'error') h += '<p class="ld-say">Wikipedia did not answer. Try again, or search the whole web below.</p>';
    else if (!p.items.length) h += '<p class="ld-say">Nothing on Wikipedia for “' + esc(p.search) + '”.</p>';
    else h += '<ul class="ld-hits">' + p.items.map(function (it, i) {
      return '<li><button type="button" class="ld-hit" data-act="article" data-id="' + p.id + '" data-title="' + esc(it.title) + '" data-k="hit-' + p.n + '-' + i + '">' +
        '<b>' + esc(it.title) + '</b><span>' + esc(it.snippet) + '</span></button></li>';
    }).join('') + '</ul>';
    h += '<a class="ld-out" href="https://duckduckgo.com/?q=' + encodeURIComponent(p.search) + '" target="_blank" rel="noopener">Search the whole web for “' + esc(p.search) + '”<span aria-hidden="true">\u00a0↗</span></a>';
    return h;
  }
  function articleHTML(p) {
    var w = p.wiki, h = '';
    if (p.from) h += '<button type="button" class="ld-back" data-act="results" data-id="' + p.id + '" data-k="back-' + p.id + '">' + svg('back', 14) + 'Results for “' + esc(p.from.search) + '”</button>';
    if (w.state === 'loading') return h + '<p class="ld-say" role="status">Opening…</p>';
    if (w.state === 'error') h += '<p class="ld-say">Wikipedia did not answer.</p>';
    else {
      if (w.thumb) h += '<img class="ld-thumb" src="' + esc(w.thumb) + '" alt="" loading="lazy">';
      h += '<p class="ld-ext">' + esc(w.extract) + '</p>';
    }
    h += '<a class="ld-out" href="' + esc(w.url) + '" target="_blank" rel="noopener">Read the whole page on Wikipedia<span aria-hidden="true">\u00a0↗</span></a>';
    return h;
  }
  function getJSON(url, done) {
    var ctl = window.AbortController ? new AbortController() : null;
    var timer = setTimeout(function () { if (ctl) ctl.abort(); }, 8000);
    fetch(url, ctl ? { signal: ctl.signal, credentials: 'omit' } : { credentials: 'omit' })
      .then(function (r) { if (!r.ok) throw new Error(r.status); return r.json(); })
      .then(function (j) { clearTimeout(timer); done(null, j); }, function (e) { clearTimeout(timer); done(e); });
  }
  // Parsed as a document of its own, which loads and runs nothing the answer might hold.
  function plain(html) { return new DOMParser().parseFromString(html, 'text/html').body.textContent; }
  // Draws the window again only when the page that changed is on screen, so a slow answer never moves anything else.
  function changed(id) {
    var s = space();
    if (s.sel === id || (s.showSplit && s.split && s.split.indexOf(id) >= 0)) render();
  }
  function webSearch(q) {
    var id = 'search' + (++S.searches);
    P[id] = { id: id, t: q, h: 'en.wikipedia.org', band: '#3f5f7a', sub: 'Search results from Wikipedia', search: q, state: 'loading', items: [], n: S.searches };
    space().today.unshift(id);
    open(id);
    getJSON('https://en.wikipedia.org/w/api.php?action=query&list=search&format=json&origin=*&srlimit=6&srprop=snippet&srsearch=' + encodeURIComponent(q), function (err, j) {
      var p = P[id];
      if (err || !j || !j.query) p.state = 'error';
      else {
        p.state = 'done';
        p.items = j.query.search.map(function (r) { return { title: r.title, snippet: plain(r.snippet) }; });
      }
      changed(id);
      say(p.state === 'error' ? 'The search did not finish.' : p.items.length + ' results for ' + q + '.');
    });
  }
  // A result opens in the search's own tab, as a link does in a browser, with a way back to the results.
  function openArticle(id, title) {
    var url = 'https://en.wikipedia.org/wiki/' + encodeURIComponent(title.replace(/ /g, '_'));
    var results = P[id].search ? P[id] : P[id].from;
    P[id] = { id: id, t: title, h: 'en.wikipedia.org', band: '#2f6a62', sub: 'Wikipedia', wiki: { state: 'loading', url: url }, from: results };
    open(id);
    getJSON('https://en.wikipedia.org/api/rest_v1/page/summary/' + encodeURIComponent(title.replace(/ /g, '_')), function (err, j) {
      var p = P[id];
      if (p.t !== title || !p.wiki) return;
      if (err || !j) p.wiki.state = 'error';
      else {
        p.wiki = { state: 'done', url: (j.content_urls && j.content_urls.desktop && j.content_urls.desktop.page) || url,
          extract: j.extract || '', thumb: j.thumbnail && /^https:\/\/[a-z]+\.wikimedia\.org\//.test(j.thumbnail.source) ? j.thumbnail.source : '' };
        if (j.description) p.sub = j.description.charAt(0).toUpperCase() + j.description.slice(1);
        tick('search');
      }
      changed(id);
    });
  }
  function mainHTML() {
    var s = space();
    if (s.showSplit && s.split) {
      return s.split.map(function (id, i) {
        return '<div class="ld-pane' + (i === s.focus ? ' focus' : '') + '" data-pane="' + i + '" style="--ld-acc:' + s.accent + '">' +
          '<div class="ld-pbar"><span class="ld-pnav" aria-hidden="true">' + svg('back', 14) + svg('fwd', 14) + svg('reload', 14) + '</span><span class="ld-ph">' + svg('link', 13) + esc(P[id].h) + '</span>' +
          '<button type="button" class="ld-ib" data-act="unsplit" data-i="' + i + '" data-k="unsplit-' + id + '" aria-label="Remove ' + esc(P[id].t) + ' from Split View" title="Remove from Split View">' + svg('x', 14) + '</button></div>' +
          '<div class="ld-page">' + pageHTML(id) + '</div></div>';
      }).join('');
    }
    return '<div class="ld-pane" data-pane="0"><div class="ld-page">' + pageHTML(s.sel) + '</div></div>';
  }

  function seen(id) {
    S.loaded[id] = true;
    S.recent = [id].concat(S.recent.filter(function (x) { return x !== id; }));
  }

  function render() {
    (space().showSplit && space().split ? space().split : [space().sel]).forEach(seen);
    var a = document.activeElement;
    var key = a && root.contains(a) && a.getAttribute('data-k');
    root.style.setProperty('--ld-acc', space().accent);
    side.innerHTML = sideHTML();
    main.innerHTML = mainHTML();
    main.classList.toggle('ld-split-on', !!(space().showSplit && space().split));
    lastSpace = S.cur;
    stepsEl.innerHTML = STEPS.map(function (st, i) {
      var d = !!S.done[st.id];
      return '<li><button type="button" class="ld-step' + (d ? ' done' : '') + '" data-step="' + st.id + '" data-k="step-' + st.id + '">' +
        '<span class="ld-n" aria-hidden="true">' + (d ? '<svg viewBox="0 0 16 16" width="14" height="14"><path d="m3.5 8.5 3 3 6-7" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>' : i + 1) + '</span>' +
        '<span class="ld-sw"><span class="ld-st"><b>' + st.title + (d ? '<span class="ld-sr">, done</span>' : '') + '</b><span class="ld-show">Show me</span></span>' +
        '<span class="ld-how">' + (touch.matches ? st.touch : st.how) + '</span></span></button></li>';
    }).join('');
    if (key) {
      var again = root.querySelector('[data-k="' + key + '"]');
      if (again) again.focus({ preventScroll: true });
    }
  }
  function say(text) { live.textContent = ''; setTimeout(function () { live.textContent = text; }, 30); }
  function tick(id) { if (!S.done[id]) { S.done[id] = true; } }

  // --- Doing ---------------------------------------------------------------------------------------------------------
  // A page that sits in the space's split shows there, beside its neighbours.
  function select(id) {
    var s = space(), at = s.split ? s.split.indexOf(id) : -1;
    s.showSplit = at >= 0;
    if (at >= 0) s.focus = at; else s.sel = id;
  }
  function open(id) {
    select(id);
    render();
    say(P[id].t + ' is open.');
  }
  // A closed tab leaves the sidebar; a kept one stays, unloaded. The next tab down shows, as in Loon.
  function closeTab() {
    var s = space(), id = s.sel, i = s.today.indexOf(id);
    if (i >= 0) s.today.splice(i, 1);
    S.loaded[id] = false;
    S.recent = S.recent.filter(function (x) { return x !== id; });
    s.sel = s.today[Math.max(0, Math.min(i, s.today.length - 1))] || keptIds(s).filter(function (x) { return x !== id; })[0] || FAVS[0];
    render();
    var row = side.querySelector('[aria-current="page"]');
    if (row) row.focus({ preventScroll: true });
    say(P[id].t + ' is closed.');
  }
  function goSpace(i) {
    if (i === S.cur) return;
    S.cur = i;
    closePeek(true);
    tick('space');
    render();
    say(space().name + ' space.');
  }
  // Puts page id beside what is on screen, before or after pane `at`; a page already in the split moves there.
  function splitWith(id, at, after) {
    var s = space();
    var panes = s.showSplit && s.split ? s.split.slice() : [s.sel];
    var from = panes.indexOf(id);
    if (from >= 0) { if (panes.length < 2) return false; panes.splice(from, 1); if (from < at) at--; }
    if (panes.length >= 3) return false;
    var where = after ? at + 1 : at;
    panes.splice(Math.max(0, Math.min(where, panes.length)), 0, id);
    if (panes.length < 2) return false;
    s.split = panes;
    s.showSplit = true;
    s.focus = panes.indexOf(id);
    tick('split');
    render();
    say(panes.map(function (p) { return P[p].t; }).join(' and ') + ' side by side.');
    return true;
  }
  function unsplit(i) {
    var s = space();
    var left = s.split.filter(function (_, j) { return j !== i; });
    if (left.length < 2) { s.split = null; s.showSplit = false; s.sel = left[0]; }
    else { s.split = left; s.focus = Math.min(s.focus, left.length - 1); }
    render();
    say('Removed from Split View.');
  }
  function openPeek(id, from) {
    S.peek = id;
    opener = from || null;
    peekEl.innerHTML = '<div class="ld-pk" role="dialog" aria-label="Peek: ' + esc(P[id].t) + '">' +
      '<div class="ld-pkbar"><button type="button" class="ld-ib" data-act="peek-close" aria-label="Close Peek" title="Close (Esc)">' + svg('x', 14) + '</button>' +
      '<span class="ld-pkh">' + esc(P[id].h) + '</span>' +
      '<button type="button" class="ld-ib" data-act="peek-split" aria-label="Open in Split View" title="Open in Split View">' + svg('split', 14) + '</button>' +
      '<button type="button" class="ld-ib" data-act="peek-tab" aria-label="Open as Tab" title="Open as Tab">' + svg('grow', 14) + '</button></div>' +
      '<div class="ld-page">' + pageHTML(id) + '</div></div>';
    peekEl.hidden = false;
    tick('peek');
    render();
    peekEl.querySelector('[data-act="peek-close"]').focus({ preventScroll: true });
    say('Peek: ' + P[id].t + '. Escape closes it.');
  }
  // Back to what opened the launcher or a Peek; a drawn button has been drawn again since, so it is found by its key.
  function refocus() {
    var key = opener && opener.getAttribute('data-k');
    var el = key ? root.querySelector('[data-k="' + key + '"]') : opener;
    if (el && document.contains(el)) el.focus({ preventScroll: true });
  }
  function closePeek(quiet) {
    if (!S.peek) return;
    S.peek = null;
    peekEl.hidden = true;
    peekEl.innerHTML = '';
    if (!quiet) refocus();
    opener = null;
  }
  function peekToTab(split) {
    var id = S.peek, s = space();
    closePeek(true);
    if (!inSpace(s, id)) s.today.unshift(id);
    if (split && splitWith(id, s.showSplit && s.split ? s.split.length - 1 : 0, true)) {
      side.querySelector('[data-k="split"]').focus({ preventScroll: true });
      return;
    }
    open(id);
    var row = side.querySelector('[data-k="row-' + id + '"]');
    if (row) row.focus({ preventScroll: true });
  }

  // The launcher's rows, five at most, in Loon's order (docs/command-bar.md). With nothing typed: the pages last looked
  // at in every space. Typed: the best match of this space or the favourites, then the search, then the other
  // matches. A match only another space has never leads, so Return never carries anyone out of their space.
  function results(typed) {
    var q = typed.trim().toLowerCase();
    var now = shown();
    if (!q) return S.recent.filter(function (id) { return id !== now && FAVS.indexOf(id) < 0; }).slice(0, 5).map(function (id) { return { id: id }; });
    var all = [];
    S.spaces.forEach(function (s) { all = all.concat(s.today, keptIds(s)); });
    var hits = all.concat(FAVS).filter(function (id) { return P[id].t.toLowerCase().indexOf(q) >= 0; });
    function rank(id) { return (id === now ? 2 : 0) + (P[id].t.toLowerCase().indexOf(q) === 0 ? 0 : 1); }
    hits.sort(function (a, b) { return rank(a) - rank(b); });
    var top = hits.filter(function (id) { return id !== now && (spaceOf(id) === S.cur || spaceOf(id) < 0); })[0];
    var rows = [{ web: typed.trim() }];
    if (top) rows.unshift({ id: top });
    return rows.concat(hits.filter(function (id) { return id !== top; }).map(function (id) { return { id: id }; })).slice(0, 5);
  }
  function openLauncher(from, typed) {
    if (S.launcher) return;
    closePeek(true);
    opener = from || document.activeElement;
    S.launcher = { sel: -1, rows: results('') };
    scrim.hidden = false;
    scrim.innerHTML = '<div class="ld-launch" role="dialog" aria-label="Launcher">' +
      '<div class="ld-lf">' + svg('search', 18) + '<input type="text" role="combobox" aria-expanded="true" aria-controls="ld-list" aria-autocomplete="list" aria-label="Search tabs or the web" placeholder="Search or enter address" spellcheck="false" autocomplete="off"></div>' +
      '<div class="ld-list-l" id="ld-list" role="listbox" aria-label="Results"></div></div>';
    var input = scrim.querySelector('input');
    // Focused at once, before anything else runs, so the first letter typed after T lands in the field.
    input.focus({ preventScroll: true });
    input.addEventListener('input', function () { S.launcher.sel = input.value.trim() ? 0 : -1; S.launcher.rows = results(input.value); paintList(); });
    paintList();
    if (typed) typeInto(input, typed);
  }
  function typeInto(input, text) {
    if (still.matches) { input.value = text; input.dispatchEvent(new Event('input')); return; }
    var i = 0;
    (function next() {
      if (!S.launcher || document.activeElement !== input && i > 0) return;
      input.value = text.slice(0, ++i);
      input.dispatchEvent(new Event('input'));
      if (i < text.length) setTimeout(next, 110);
    })();
  }
  function paintList() {
    var L = S.launcher, list = scrim.querySelector('.ld-list-l'), input = scrim.querySelector('input');
    list.innerHTML = L.rows.map(function (r, i) {
      var on = i === L.sel, web = r.web !== undefined, open = !web && S.loaded[r.id];
      var cue = web ? 'Search' : open ? 'Switch to Tab' : 'Open';
      return '<div class="ld-li' + (on ? ' on' : '') + '" role="option" id="ld-o' + i + '" aria-selected="' + on + '" data-i="' + i + '">' +
        (web ? '<span class="ld-gl">' + svg('search', 14) + '</span>' : '<span class="ld-gi">' + icon(r.id) + '</span>') +
        '<span class="ld-lt"><b>' + (web ? 'Search Wikipedia for “' + esc(r.web) + '”' : esc(P[r.id].t)) + '</b>' +
        (web || open ? '' : ' - ' + esc(P[r.id].h)) + '</span>' +
        (on || open ? '<span class="ld-cue">' + cue + '</span><span class="ld-go">' + svg('right', 14) + '</span>' : '') + '</div>';
    }).join('');
    if (L.sel >= 0) input.setAttribute('aria-activedescendant', 'ld-o' + L.sel);
    else input.removeAttribute('aria-activedescendant');
  }
  function closeLauncher(back) {
    if (!S.launcher) return;
    S.launcher = null;
    scrim.hidden = true;
    scrim.innerHTML = '';
    if (back) refocus();
    opener = null;
  }
  function choose(i) {
    var r = S.launcher.rows[i];
    if (!r) return;
    closeLauncher(false);
    if (r.web !== undefined) {
      webSearch(r.web);
    } else {
      var to = spaceOf(r.id);
      if (to >= 0 && to !== S.cur) { S.cur = to; tick('space'); }
      select(r.id);
      tick('launcher');
      render();
      say(P[r.id].t + ' is open' + (to >= 0 ? ' in the ' + space().name + ' space.' : '.'));
    }
    var row = side.querySelector('[aria-current="page"]');
    if (row) row.focus({ preventScroll: true });
  }

  // "Show me": each step does itself, for a phone with no drag and for anyone who would rather watch.
  function show(step) {
    closeLauncher(false);
    closePeek(true);
    if (step === 'space') goSpace((S.cur + 1) % S.spaces.length);
    else if (step === 'launcher') openLauncher(root.querySelector('[data-step="launcher"]'), 'music');
    else if (step === 'split') {
      var s = space();
      if (s.split) { s.showSplit = true; tick('split'); render(); return; }
      var mine = s.sel;
      splitWith(s.today.concat(keptIds(s)).filter(function (id) { return id !== mine; })[0], 0, true);
    } else if (step === 'search') {
      openLauncher(root.querySelector('[data-step="search"]'), 'common loon');
    } else if (step === 'peek') {
      S.cur = 0;
      S.spaces[0].sel = 'notes';
      S.spaces[0].showSplit = false;
      render();
      openPeek('calls', root.querySelector('[data-step="peek"]'));
    }
  }

  // --- Input -----------------------------------------------------------------------------------------------------
  var drag = null, suppressClick = false;
  function onClick(e) {
    if (suppressClick) { e.preventDefault(); return; }
    // A click on the dimmed window around the launcher or a Peek closes it.
    if (e.target === scrim) { closeLauncher(true); return; }
    if (e.target === peekEl) { closePeek(false); return; }
    var t = e.target.closest('button, .ld-li');
    if (!t || !root.contains(t)) return;
    if (t.classList.contains('ld-li')) { choose(+t.getAttribute('data-i')); return; }
    var act = t.getAttribute('data-act');
    if (t.hasAttribute('data-open')) {
      var id = t.getAttribute('data-open');
      // ⌥-click opens a page beside the one on screen, as in Loon.
      if (e.altKey && splitWith(id, (space().showSplit && space().split ? space().split.length - 1 : 0), true)) return;
      open(id);
    } else if (t.hasAttribute('data-folder')) {
      var f = space().kept[+t.getAttribute('data-folder')];
      f.open = !f.open;
      render();
    } else if (t.hasAttribute('data-space')) goSpace(+t.getAttribute('data-space'));
    else if (t.hasAttribute('data-step')) show(t.getAttribute('data-step'));
    else if (act === 'launcher') openLauncher(t);
    else if (act === 'article') openArticle(t.getAttribute('data-id'), t.getAttribute('data-title'));
    else if (act === 'results') { var id = t.getAttribute('data-id'); P[id] = P[id].from; open(id); }
    else if (act === 'show-split') { space().showSplit = true; render(); }
    else if (act === 'unsplit') unsplit(+t.getAttribute('data-i'));
    else if (act === 'peek') openPeek(t.getAttribute('data-peek'), t);
    else if (act === 'peek-close') closePeek(false);
    else if (act === 'peek-tab') peekToTab();
    else if (act === 'peek-split') peekToTab(true);
    else if (act === 'close') closeTab();
  }
  function onKey(e) {
    if (S.launcher) {
      var L = S.launcher, n = L.rows.length;
      if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); if (n) { L.sel = e.key === 'ArrowDown' ? (L.sel + 1) % n : L.sel <= 0 ? n - 1 : L.sel - 1; paintList(); } }
      else if (e.key === 'Enter') { e.preventDefault(); choose(L.sel); }
      else if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); closeLauncher(true); }
      else if (e.key === 'Tab') { e.preventDefault(); }
      return;
    }
    if (S.peek) {
      if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); closePeek(false); }
      else if (e.key === 'Tab') {
        // Peek holds the keyboard until it closes, as a dialog does.
        var f = peekEl.querySelectorAll('button'), first = f[0], last = f[f.length - 1];
        if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus(); }
        else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus(); }
      }
    }
  }
  function onDocKey(e) {
    if (e.defaultPrevented || e.metaKey || e.ctrlKey || e.altKey || S.launcher) return;
    if (e.key !== 't' && e.key !== 'T') return;
    var t = e.target;
    if (t && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName))) return;
    if (!root.getClientRects().length) return;
    e.preventDefault();
    openLauncher(t && root.contains(t) ? t : null);
  }

  // Drag a page from the sidebar over the page area: the left or right third of a pane lights in the space's
  // accent and dropping there puts the page on that side. Touch has no drag here; Show me does it instead.
  function onDown(e) {
    if (e.button !== 0 || e.pointerType === 'touch') return;
    var row = e.target.closest('[data-open]');
    if (!row || !side.contains(row)) return;
    drag = { id: row.getAttribute('data-open'), x: e.clientX, y: e.clientY, on: false, row: row, zone: null };
  }
  function zoneAt(x, y) {
    var panes = main.querySelectorAll('.ld-pane');
    for (var i = 0; i < panes.length; i++) {
      var r = panes[i].getBoundingClientRect();
      if (x < r.left || x > r.right || y < r.top || y > r.bottom) continue;
      var f = (x - r.left) / r.width;
      if (f < 1 / 3) return { i: i, after: false, el: panes[i] };
      if (f > 2 / 3) return { i: i, after: true, el: panes[i] };
      return null;
    }
    return null;
  }
  function onMove(e) {
    if (!drag) return;
    if (!drag.on) {
      if (Math.abs(e.clientX - drag.x) + Math.abs(e.clientY - drag.y) < 6) return;
      drag.on = true;
      drag.ghost = document.createElement('div');
      drag.ghost.className = 'ld ld-ghost';
      drag.ghost.innerHTML = icon(drag.id) + '<span>' + esc(P[drag.id].t) + '</span>';
      // On the page itself: the drawing contains its layout, which would make it the ghost's frame instead.
      document.body.appendChild(drag.ghost);
      drag.row.classList.add('ld-dragging');
      root.classList.add('ld-is-dragging');
    }
    e.preventDefault();
    drag.ghost.style.transform = 'translate(' + (e.clientX + 10) + 'px,' + (e.clientY + 8) + 'px)';
    var z = zoneAt(e.clientX, e.clientY);
    root.querySelectorAll('.ld-drop').forEach(function (d) { d.remove(); });
    drag.zone = z;
    if (z) {
      var d = document.createElement('div');
      d.className = 'ld-drop' + (z.after ? ' after' : '');
      z.el.appendChild(d);
    }
  }
  function onUp() {
    if (!drag) return;
    var d = drag;
    drag = null;
    if (!d.on) return;
    d.ghost.remove();
    root.classList.remove('ld-is-dragging');
    root.querySelectorAll('.ld-drop').forEach(function (x) { x.remove(); });
    // A drag that ends over another element still fires one click on their common ancestor; skip just that one.
    suppressClick = true;
    setTimeout(function () { suppressClick = false; }, 0);
    if (!d.zone || !splitWith(d.id, d.zone.i, d.zone.after)) render();
  }

  function start() {
    var fig = build();
    var keep = mount.querySelector('.pond') || mount;
    var pic = keep.querySelector('img, video');
    if (pic) pic.replaceWith(fig.querySelector('.ld-frame'));
    else keep.appendChild(fig.querySelector('.ld-frame'));
    var cap = mount.querySelector('figcaption');
    var rest = document.createElement('div');
    rest.className = 'ld-under';
    while (fig.firstChild) rest.appendChild(fig.firstChild);
    if (cap) cap.replaceWith(rest); else mount.appendChild(rest);
    mount.classList.add('ld');
    root = mount;
    render();
    root.addEventListener('click', onClick);
    root.addEventListener('keydown', onKey);
    root.addEventListener('pointerdown', onDown);
    window.addEventListener('pointermove', onMove);
    window.addEventListener('pointerup', onUp);
    window.addEventListener('pointercancel', onUp);
    document.addEventListener('keydown', onDocKey);
  }

  var css = document.createElement('link');
  css.rel = 'stylesheet';
  css.href = base + 'demo.css';
  css.onload = start;
  document.head.appendChild(css);
})();
