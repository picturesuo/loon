// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A working drawing of Loon's window for the website: a sidebar with favorites, kept tabs, a folder and today's
// tabs in three spaces, the launcher, drag-to-split, folders, Peek, Site Controls and a web search. A guide of eight
// steps under it (id="loon-guide") shows one step at a time and ticks each as it is done.
// The page holds a still picture inside id="loon-demo"; this script swaps it for the window, and shows the page's own
// parts (id="parts") as pages in it. Without JavaScript the picture stays, the guide is empty and the parts are on the
// page. Two things the visitor does go to the network. A search goes to Wikipedia's search and page summaries, since a
// search engine's results are closed to other sites; a link under the results hands the same words to a full search
// engine in a new browser tab. The picturesuo.com favorite loads that site.
//
// Loon's own keys are Command keys, which a web page cannot take from the browser it runs in, so the drawing answers
// plain T for the launcher and Escape to close; everything else is a button, reachable with Tab.
(function () {
  var mount = document.getElementById('loon-demo');
  if (!mount || !document.querySelector) return;
  var script = document.currentScript;
  var base = script && script.src ? script.src.replace(/[^/]*$/, '') : 'demo/';
  var still = window.matchMedia('(prefers-reduced-motion: reduce)');
  var touch = window.matchMedia('(hover: none)');

  // --- What is in the window ------------------------------------------------------------------------------------
  // An icon is its owner's own file, unchanged. To take one out, put plain.svg in its line here (docs/release.md, Icons).
  var SITE = {
    gmail: { icon: 'gmail.svg', h: 'mail.google.com', band: '#8c3a34' },
    youtube: { icon: 'youtube.png', h: 'youtube.com', band: '#7a2230' },
    spotify: { icon: 'spotify.png', h: 'open.spotify.com', band: '#121212' },
    picturesuo: { icon: 'picturesuo.svg', h: 'picturesuo.com' },
    contact: { icon: 'contact.svg', h: 'loonbrowser.com' },
    loonbrowser: { icon: '../icon.png', h: 'loonbrowser.com' },
    telegram: { icon: 'telegram.png', h: 'web.telegram.org', band: '#1f6f9f' },
    figma: { icon: 'figma.png', h: 'figma.com', band: '#3a3a44' },
    protoncalendar: { icon: 'protoncalendar.png', h: 'calendar.proton.me', band: '#3f4fb0' },
    trello: { icon: 'trello.png', h: 'trello.com', band: '#1f4f9f' },
    protondrive: { icon: 'protondrive.png', h: 'drive.proton.me', band: '#7a3a9c' },
    cabins: { icon: 'plain.svg', h: 'example.com', band: '#2c5a4f' },
    osm: { icon: 'osm.png', h: 'openstreetmap.org', band: '#3f6a4a' },
    wikipedia: { icon: 'wikipedia.png', h: 'en.wikipedia.org', band: '#2f4a5c' }
  };
  // Sample pages with made-up people, videos and playlists; articles whose words, photo and map are the sites' own
  // (credited on each); parts of this website; one live site.
  var P = {
    mail: { t: 'Gmail', site: 'gmail', look: 'rows', cards: [['Dana', 'Photos from the dock'], ['Ferry club', 'Saturday’s crossing is on'], ['Library', 'Your hold is ready'], ['Sam', 'Who brings the paddles?']] },
    video: { t: 'YouTube', site: 'youtube', look: 'films', cards: [['Fold a paper loon', '4:12'], ['Paddle a canoe straight', '8:30'], ['Pack for a weekend', '6:05'], ['Tie three good knots', '3:48']] },
    music: { t: 'Spotify', site: 'spotify', look: 'tiles', cards: [['Lake mornings', '24 songs'], ['Long drive north', '41 songs'], ['Campfire', '18 songs'], ['Focus', '32 songs']] },
    picturesuo: { t: 'picturesuo.com', site: 'picturesuo', live: 'https://picturesuo.com/' },
    contact: { t: 'Contact', site: 'contact', part: 'ask' },
    arc: { t: 'Coming from Arc', site: 'loonbrowser', part: 'arc' },
    get: { t: 'Get Loon', site: 'loonbrowser', part: 'download' },
    film: { t: 'Loon on the lake', site: 'youtube', film: true },
    signin: { t: 'Lake cabins', site: 'cabins', signin: 'ask' },
    packing: { t: 'Packing list', site: 'trello', cards: [['Firewood', 'Two bundles.'], ['Canoe', 'Check the paddles.'], ['Lanterns', 'New batteries.']] },
    photos: { t: 'Cabin photos', site: 'protondrive', cards: [['Dock at dawn', '12 pictures.'], ['First snow', '16 pictures.']] },
    group: { t: 'Trip group', site: 'telegram', cards: [['Dana', 'I can bring the big canoe.'], ['Sam', 'Leaving at eight.']] },
    review: { t: 'Design review', site: 'figma', cards: [['Sidebar', 'Five comments.'], ['Icons', 'Approved.']] },
    board: { t: 'Team board', site: 'trello', cards: [['Ship the guide', 'Due in two weeks.'], ['Hire', 'One designer.']] },
    week: { t: 'Team calendar', site: 'protoncalendar', cards: [['Monday', 'Planning at ten.'], ['Thursday', 'Review at two.']] },
    map: { t: 'Map of Ely', site: 'osm', sub: 'Lakes around Ely, Minnesota', url: 'https://www.openstreetmap.org/#map=12/47.915/-91.83', map: true },
    loon: { t: 'Common loon', site: 'wikipedia', sub: 'Species of freshwater bird', text: 'The common loon or great northern diver is a large member of the loon, or diver, family of birds. Breeding adults have a plumage that includes a broad black head and neck with a greenish, purplish, or bluish sheen, blackish or blackish-grey upperparts, and pure white underparts except some black on the undertail coverts and vent.', url: 'https://en.wikipedia.org/wiki/Common_loon', pic: 'photo', link: 'minnesota', linkText: 'The state bird of Minnesota' },
    minnesota: { t: 'Minnesota', site: 'wikipedia', sub: 'U.S. state', text: 'Minnesota is a state in the Upper Midwestern region of the United States. It is known as the "Land of 10,000 Lakes".', url: 'https://en.wikipedia.org/wiki/Minnesota' },
    sky: { t: 'Night sky', site: 'wikipedia', sub: 'Appearance of the sky in a clear night', text: 'The night sky is the nighttime appearance of celestial objects like stars, planets, and the Moon, which are visible in a clear sky between sunset and sunrise, when the Sun is below the horizon.', url: 'https://en.wikipedia.org/wiki/Night_sky' }
  };
  Object.keys(P).forEach(function (k) {
    var p = P[k];
    p.h = SITE[p.site].h;
    p.band = SITE[p.site].band;
    p.sub = p.sub || 'Sample page*';
  });
  var FAVS = ['mail', 'video', 'music', 'picturesuo', 'contact'];
  // Every space of a profile shares the kept tabs and the favorites, as in Loon.
  var KEPT = ['arc', 'get', 'loon', { name: 'Lake house', open: false, items: ['map'] }];
  // Accents are ones Loon offers (Theme.accentPresets), and icons ones its space panel has (Theme.spaceSymbols).
  var S = {
    cur: 0,
    spaces: [
      { name: 'Home', icon: 'loon', accent: '#339be6', kept: KEPT, today: ['photos'], sel: 'loon', split: null, showSplit: false, focus: 0 },
      { name: 'Weekend', icon: 'leaf', accent: '#3ba925', kept: KEPT, today: ['group', 'sky'], sel: 'group', split: null, showSplit: false, focus: 0 },
      { name: 'Work', icon: 'case', accent: '#e27832', kept: KEPT, today: ['review', 'board', 'week'], sel: 'review', split: null, showSplit: false, focus: 0 }
    ],
    loaded: { arc: true, get: true, loon: true, photos: true, group: true, sky: true, review: true, board: true, week: true },
    recent: ['loon', 'photos', 'group', 'review', 'sky', 'board'],
    ads: false, plus: false, site: false, rename: null,
    peek: null,
    launcher: null,
    searches: 0,
    step: 'space',
    done: {}
  };
  // What the next new spaces get, as WindowCommands.createSpace picks them.
  var NEXT = [{ icon: 'hammer', accent: '#f23594' }, { icon: 'palette', accent: '#8d35f2' }];
  // `touch` is the same step in the words of a screen with no pointer or keys.
  var STEPS = [
    { id: 'space', title: 'Switch spaces', how: 'Click the leaf or the case at the bottom of the sidebar.', touch: 'Tap the leaf or the case at the bottom of the sidebar.', learned: 'Each space keeps its own tabs.' },
    { id: 'launcher', title: 'Open the launcher', how: 'Press <kbd>T</kbd>, type \u201cmail\u201d and press Return.', touch: 'Tap New Tab, type \u201cmail\u201d and tap Gmail.', learned: 'In Loon it\u2019s <span class="ld-nw"><kbd>\u2318</kbd><kbd>T</kbd></span>. It finds any tab.' },
    { id: 'split', title: 'Make a split', how: 'Drag a tab to the edge of the page.', touch: 'In Loon you drag a tab to the edge of the page.', learned: 'Up to four pages, side by side.' },
    { id: 'peek', title: 'Peek at a link', how: 'In Common loon, click the link. <span class="ld-nw"><kbd>Esc</kbd> closes it.</span>', touch: 'In Common loon, tap the link.', learned: 'Look first. Keep it only if you want.' },
    { id: 'search', title: 'Search the web', how: 'Press <kbd>T</kbd>, type \u201caurora\u201d and open a result.', touch: 'Tap New Tab, type \u201caurora\u201d and open a result.', learned: 'Loon uses the search engine you pick.' },
    { id: 'folder', title: 'Make a folder', how: 'Click <kbd>+</kbd>, then New Folder. Name it and drag a tab in.', touch: 'Tap Show me. In Loon you drag tabs in.', learned: 'Tabs in a folder stay, even after you close them.' },
    { id: 'private', title: 'Stay private', how: 'Ads start out blocked. Point at the address and click the sliders to see.', touch: 'Ads start out blocked. Tap the sliders next to the address to see.', learned: 'Ads and trackers are blocked. No account, no tracking.' },
    { id: 'star', title: 'Keep it free', how: 'Loon costs nothing. If you enjoy it, please star it on GitHub.', touch: 'Loon costs nothing. If you enjoy it, please star it on GitHub.', learned: 'Thank you. Stars help people find Loon.' }
  ];

  // --- Drawing ---------------------------------------------------------------------------------------------------
  var STROKE = 'fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"';
  // The sidebar's glyphs: drawn here to the size and weight of the app's, whose own are Apple's and stay in apps.
  var THIN = STROKE.replace('1.5', '1.2');
  var I = {
    back: '<path d="M10 3.5 5.5 8l4.5 4.5" ' + STROKE + '/>',
    fwd: '<path d="M6 3.5 10.5 8 6 12.5" ' + STROKE + '/>',
    reload: '<path d="M14.1 8.6A6.2 6.2 0 1 1 12.3 3.6M12.9 1.2v3.2H9.7" ' + THIN + '/>',
    side: '<rect x="1.6" y="1.6" width="12.8" height="12.8" rx="2.2" ' + THIN + '/><path d="M5.7 1.8v12.4" ' + THIN + '/>',
    x: '<path d="m4.8 4.8 6.4 6.4m0-6.4-6.4 6.4" ' + STROKE + '/>',
    plus: '<path d="M8 3.2v9.6M3.2 8h9.6" ' + STROKE + '/>',
    search: '<circle cx="7" cy="7" r="4.4" ' + STROKE + '/><path d="m10.3 10.3 3.2 3.2" ' + STROKE + '/>',
    folder: '<path d="M2 4.6c0-.8.6-1.4 1.4-1.4h2.7l1.5 1.5h5c.8 0 1.4.6 1.4 1.4v5.3c0 .8-.6 1.4-1.4 1.4H3.4c-.8 0-1.4-.6-1.4-1.4Z" ' + STROKE + '/>',
    tray: '<path d="M8 1.5v8.3m0 0L4.9 6.8M8 9.8l3.1-3M1.6 10.2v2.3c0 1.1.8 1.9 1.9 1.9h9c1.1 0 1.9-.8 1.9-1.9v-2.3" ' + THIN + '/>',
    lock: '<rect x="4" y="7.2" width="8" height="6" rx="1.4" ' + STROKE + '/><path d="M5.7 7.2V5.6a2.3 2.3 0 0 1 4.6 0v1.6" ' + STROKE + '/>',
    // Theme.loonIcon, the Home space's loon on the water, turned to SVG's downward y; the eye and collar stay clear.
    loon: '<path fill="currentColor" fill-rule="evenodd" d="M0.9 9.1C2.6 8.3 4.3 7.3 6.2 7.3C7.3 7.3 8.3 7.7 9 7.5C9.5 6.8 9.3 5.6 9.6 4.6C9.9 3.5 10.8 2.7 11.9 2.7C12.5 2.7 12.9 2.95 13.2 3.25L15.5 4.05L13.1 4.45C12.6 4.8 12.1 5.5 12 6.4C11.9 7.5 12.7 8.3 12.3 9.4C11.9 10.6 10.2 11.3 8.2 11.3C5.2 11.3 2.6 10.6 0.9 9.1ZM9.2 5.45L12.4 5.85L12.4 6.6L9.2 6.2ZM11.55 3.6a.45.45 0 1 0 .9 0a.45.45 0 1 0-.9 0Z"/><path d="M2.6 13.3H9.4M11.4 13.3h2.2" stroke="currentColor" stroke-width="1.1" stroke-linecap="round"/>',
    leaf: '<path d="M1.7 2.6c1 .7 2.5.9 4.5.9 4.6 0 7.3 2.1 7.3 5.4 0 2.8-2 4.5-4.7 4.5-4.9 0-7.7-4.5-7.1-10.8ZM5.6 7.3c2.5.6 5.2 2.3 8.6 6.7" ' + THIN + '/>',
    case: '<rect x="1.2" y="4.5" width="13.6" height="9.6" rx="1.6" ' + THIN + '/><path d="M5.4 4.4V3c0-.6.4-1 1-1h3.2c.6 0 1 .4 1 1v1.4M1.3 7.8c4.3 1.8 9.1 1.8 13.4 0" ' + THIN + '/>',
    split: '<rect x="2" y="3" width="12" height="10" rx="2" ' + THIN + '/><path d="M8 3.2v9.6" ' + THIN + '/>',
    grow: '<path d="M9.5 3H13v3.5M13 3 9 7M6.5 13H3V9.5M3 13l4-4" ' + STROKE + '/>',
    left: '<path d="M14.7 8H1.3M7 2.3 1.3 8 7 13.7" ' + THIN + '/>',
    right: '<path d="M1.3 8h13.4M9 2.3 14.7 8 9 13.7" ' + THIN + '/>',
    link: '<path d="M6.8 9.2a2.6 2.6 0 0 0 3.7 0l2-2a2.6 2.6 0 0 0-3.7-3.7l-.9.9M9.2 6.8a2.6 2.6 0 0 0-3.7 0l-2 2a2.6 2.6 0 0 0 3.7 3.7l.9-.9" ' + STROKE + '/>',
    sliders: '<path d="M2.5 4.2h11M2.5 8h11M2.5 11.8h11" ' + STROKE + '/><g fill="var(--ld-knob)" stroke="currentColor" stroke-width="1.4"><circle cx="5.6" cy="4.2" r="1.5"/><circle cx="10.6" cy="8" r="1.5"/><circle cx="6.8" cy="11.8" r="1.5"/></g>',
    shield: '<path d="M8 2l5 1.8v4c0 3-2.1 5-5 6.2-2.9-1.2-5-3.2-5-6.2v-4Z" fill="currentColor"/>',
    video: '<rect x="1.8" y="4.5" width="8.4" height="7" rx="1.6" fill="currentColor"/><path d="m11 7.3 3.2-2v5.4l-3.2-2Z" fill="currentColor"/>',
    mic: '<rect x="6" y="2" width="4" height="7" rx="2" fill="currentColor"/><path d="M4 7.5a4 4 0 0 0 8 0M8 11.5v2" ' + STROKE + '/>',
    drive: '<rect x="2" y="5" width="12" height="6.5" rx="1.6" fill="currentColor"/>',
    space: '<rect x="1.7" y="1.7" width="9.6" height="9.6" rx="2" ' + THIN + '/><path d="M13 4.7c.8.2 1.3.9 1.3 1.7v5.9c0 1.1-.9 2-2 2H6.4c-.8 0-1.5-.5-1.7-1.3M6.5 4.5v4M4.5 6.5h4" ' + THIN + '/>',
    tab: '<rect x="2" y="2" width="12" height="12" rx="2.5" ' + THIN + '/><path d="M8 5.2v5.6M5.2 8h5.6" ' + THIN + '/>',
    // Thin and edge to edge, for the bar at the bottom; New Tab's row and the panel use it smaller.
    add: '<path d="M8 1v14M1 8h14" ' + STROKE + '/>',
    hammer: '<path d="M3.5 3.2h6.3c1.8 0 3 1 3.7 2.8H10v1.2H3.5ZM6.3 7.2v7h2.4v-7" ' + THIN + '/>',
    palette: '<path d="M8 1.7c-3.6 0-6.4 2.7-6.4 6.2s2.8 6.4 6.3 6.4c1.1 0 1.7-.7 1.7-1.5 0-1-.7-1.3-.7-2.1 0-.7.6-1.2 1.4-1.2h1.6c1.5 0 2.5-1 2.5-2.5 0-3.1-2.9-5.3-6.4-5.3Z" ' + THIN + '/><g fill="currentColor"><circle cx="4.7" cy="8.3" r=".95"/><circle cx="5.9" cy="5.3" r=".95"/><circle cx="9" cy="4.4" r=".95"/><circle cx="11.7" cy="6.3" r=".95"/></g>',
    // IconMotion.swift's FolderGlyph: a back, and a front that tips forward while the folder is open.
    shut: '<g transform="translate(.5 .5) scale(.625)" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linejoin="round"><path d="M1.5 11.5V6Q1.5 4 3.5 4H6.5Q8 4 8.94 5.17L9.06 5.33Q10 6.5 11.5 6.5H19.5Q21.5 6.5 21.5 8.5V11.5"/><path d="M1.5 11.5Q1.5 10 3 10H20Q21.5 10 21.5 11.5V18Q21.5 20 19.5 20H3.5Q1.5 20 1.5 18Z"/></g>',
    open: '<g transform="translate(.5 .5) scale(.625)" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linejoin="round"><path d="M2.35 18.19Q1.5 20 1.5 18V6Q1.5 4 3.5 4H6.5Q8 4 8.94 5.17L9.06 5.33Q10 6.5 11.5 6.5H19.5Q21.5 6.5 21.5 8.5V12.5"/><path d="M4.37 13.86Q5 12.5 6.5 12.5H22Q23.5 12.5 23.11 13.95L22.02 18.07Q21.5 20 19.5 20H3.5Q1.5 20 2.35 18.19Z"/></g>',
    check: '<path d="m3.5 8.5 3 3 6-7" ' + STROKE + '/>',
    speaker: '<path d="M2.6 6.2h2.2L8 3.4v9.2L4.8 9.8H2.6ZM10.4 6a3 3 0 0 1 0 4M12.2 4.3a5.4 5.4 0 0 1 0 7.4" ' + THIN + '/>',
    // A fingertip's ridges, drawn here: Apple's own Touch ID mark stays in apps.
    finger: '<path d="M3 6.6a5.4 5.4 0 0 1 10 0M3.2 10.6c.5-1.2.5-2.2.5-3a4.3 4.3 0 0 1 8.6 0c0 1.6-.1 2.9-.5 4.2M5.3 13c.6-1.7.8-3.3.8-5.2a1.9 1.9 0 0 1 3.8 0c0 2.3-.3 4.3-1 6.2M8 8c0 2.2-.3 4.1-1 6" ' + THIN + '/>',
    star: '<path d="m8 1.9 1.8 3.9 4.3.5-3.2 2.9.9 4.2L8 11.3l-3.8 2.1.9-4.2L1.9 6.3l4.3-.5Z" fill="currentColor"/>'
  };
  function svg(name, size) {
    size = size || 16;
    return '<svg class="ld-i" viewBox="0 0 16 16" style="--s:' + size + '" aria-hidden="true">' + I[name] + '</svg>';
  }
  function esc(s) { return String(s).replace(/[&<>"]/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]; }); }
  function icon(id) { return '<img class="ld-site" src="' + base + SITE[P[id].site].icon + '" alt="" draggable="false">'; }
  function space() { return S.spaces[S.cur]; }
  function shown(s) { s = s || space(); return s.showSplit && s.split ? s.split[s.focus] : s.sel; }
  function keptIds(s) {
    var out = [];
    s.kept.forEach(function (k) { if (typeof k === 'string') out.push(k); else out.push.apply(out, k.items); });
    return out;
  }
  function spaceOf(id) {
    if (inSpace(space(), id)) return S.cur;
    for (var i = 0; i < S.spaces.length; i++) if (inSpace(S.spaces[i], id)) return i;
    return -1;
  }
  function inSpace(s, id) { return keptIds(s).indexOf(id) >= 0 || s.today.indexOf(id) >= 0; }

  var pop, root, side, main, peekEl, scrim, guide, live, lastSpace = 0, lastShown = null, opener = null;

  function build() {
    var fig = document.createElement('div');
    fig.className = 'ld';
    fig.innerHTML =
      '<div class="ld-frame"><div class="ld-win" role="group" aria-label="A working drawing of Loon\'s window">' +
        '<div class="ld-side"></div><div class="ld-main"></div>' +
        '<div class="ld-peek" hidden></div><div class="ld-scrim" hidden></div><div class="ld-touch" hidden></div>' +
      '</div></div>' +
      '<div class="ld-pop" hidden></div><div class="ld-small" hidden></div><p class="ld-sr" role="status"></p>';
    root = fig;
    side = fig.querySelector('.ld-side');
    main = fig.querySelector('.ld-main');
    peekEl = fig.querySelector('.ld-peek');
    scrim = fig.querySelector('.ld-scrim');
    guide = document.getElementById('loon-guide');
    pop = fig.querySelector('.ld-pop');
    small = fig.querySelector('.ld-small');
    sheet = fig.querySelector('.ld-touch');
    live = fig.querySelector('.ld-sr');
    return fig;
  }

  // The space's split as one row, where every page of it is one of the space's own tabs. A favorite or a pinned tab
  // shows in every space, where it is not split, so a split with one leaves each page its own row, with a badge.
  function splitRow(s) { return !!s.split && s.split.every(function (id) { return s.today.indexOf(id) >= 0; }); }
  function badge(id) {
    var s = space(), i = s.split && !splitRow(s) ? s.split.indexOf(id) : -1, w = i < 0 ? 0 : 13 / s.split.length;
    return i < 0 ? '' : '<svg class="ld-badge" viewBox="0 0 16 16" aria-hidden="true"><rect x="1.500" y="3" width="13" height="10" rx="2" ' + STROKE + '/><rect x="' + (1.5 + w * i).toFixed(2) + '" y="3" width="' + w.toFixed(2) + '" height="10" rx="1" fill="currentColor"/></svg>';
  }
  function closeHTML(id, on) {
    return '<button type="button" class="ld-close" data-act="close" data-id="' + id + '" data-k="close-' + id + '"' + (on ? '' : ' tabindex="-1"') + ' aria-label="Close ' + esc(P[id].t) + '" title="Close">' + svg('x', 13) + '</button>';
  }
  function rowHTML(id, cls) {
    var on = shown() === id;
    return '<div class="ld-shown' + (S.loaded[id] ? '' : ' quiet') + '"><button type="button" class="ld-row' + (cls ? ' ' + cls : '') + (on ? ' on' : '') + '" data-open="' + id + '" data-k="row-' + id + '"' +
      (on ? ' aria-current="page"' : '') + '>' + icon(id) + '<span class="ld-t">' + esc(P[id].t) + '</span>' + badge(id) + (P[id].film ? '<span class="ld-snd">' + svg('speaker', 14) + '</span>' : '') + '</button>' + closeHTML(id, on) + '</div>';
  }
  function splitHTML(s) {
    return '<div class="ld-split' + (s.showSplit ? ' on' : '') + '" role="group" aria-label="Split view">' + s.split.map(function (id, i) {
      var on = s.showSplit && i === s.focus;
      return '<span class="ld-half' + (on ? ' focus' : '') + '"><button type="button" data-open="' + id + '" data-k="row-' + id + '" aria-label="' + esc(P[id].t) + '"' + (on ? ' aria-current="page"' : '') + '>' + icon(id) + '<span class="ld-t">' + esc(P[id].t) + '</span></button>' + closeHTML(id) + '</span>';
    }).join('') + '</div>';
  }
  function sideHTML() {
    var s = space();
    var h = '<div class="ld-lights" aria-hidden="true"><i></i><i></i><i></i></div><div class="ld-top" aria-hidden="true">' +
      ['side', 'left', 'right', 'reload'].map(function (n) { return '<span>' + svg(n, n === 'side' ? 17.5 : 16) + '</span>'; }).join('') + '</div>';
    h += '<div class="ld-addr"><button type="button" class="ld-ab" data-act="launcher" data-k="addr" aria-label="Address: ' + esc(P[shown()].h) + '. Opens the launcher">' + svg('lock', 13) +
      icon(shown()) + '<span class="ld-host">' + esc(P[shown()].h) + '</span></button><button type="button" class="ld-sl' + (S.site ? ' on' : '') + '" data-act="site" data-k="site" aria-expanded="' + S.site + '" aria-label="Site Controls" title="Site Controls">' + svg('sliders') + '</button><span class="ld-boost" aria-hidden="true">' + svg('palette', 17) + '</span></div>';
    h += '<div class="ld-favs">' + FAVS.map(function (id) {
      var on = shown() === id;
      return '<button type="button" class="ld-fav' + (on ? ' on' : '') + (S.loaded[id] ? '' : ' quiet') + '" data-open="' + id + '" data-k="fav-' + id + '" aria-label="' + P[id].t + '" title="' + P[id].t + '"' +
        (on ? ' aria-current="page"' : '') + '>' + icon(id) + badge(id) + '</button>';
    }).join('') + '</div>';
    h += '<div class="ld-list' + (S.cur > lastSpace ? ' from-right' : S.cur < lastSpace ? ' from-left' : '') + '">';
    h += '<p class="ld-head">' + svg(s.icon) + '<span>' + s.name + '</span></p>';
    s.kept.forEach(function (k, fi) {
      if (typeof k === 'string') { h += rowHTML(k); return; }
      if (S.rename === fi) {
        h += '<div class="ld-row ld-folder">' + svg('open') + '<input class="ld-name" type="text" maxlength="24" data-k="rename" aria-label="Folder name" value="' + esc(k.name) + '" spellcheck="false" autocomplete="off"></div>';
        return;
      }
      h += '<button type="button" class="ld-row ld-folder" data-folder="' + fi + '" data-k="folder-' + S.cur + '-' + fi + '" aria-expanded="' + k.open + '">' +
        svg(k.open ? 'open' : 'shut') + '<span class="ld-t">' + esc(k.name) + '</span></button>';
      if (k.open) k.items.forEach(function (id) { h += rowHTML(id, 'ld-child'); });
    });
    h += '<div class="ld-line"></div>';
    h += '<button type="button" class="ld-row ld-new" data-act="launcher" data-k="new"><span class="ld-np">' + svg('add', 9.5) + '</span><span class="ld-t">New Tab</span></button>';
    var placed = false, one = splitRow(s);
    s.today.forEach(function (id) {
      if (one && s.split.indexOf(id) >= 0) {
        if (!placed) { h += splitHTML(s); placed = true; }
        return;
      }
      h += rowHTML(id);
    });
    h += '</div>';
    h += '<div class="ld-bottom"><span class="ld-dl" aria-hidden="true">' + svg('tray') + '</span><span class="ld-spaces">' +
      S.spaces.map(function (x, i) {
        return '<button type="button" class="ld-space' + (i === S.cur ? ' on' : '') + '" data-space="' + i + '" data-k="space-' + i + '" style="--ld-acc:' + x.accent + '"' +
          ' aria-label="' + x.name + ' space"' + (i === S.cur ? ' aria-current="true"' : '') + ' title="' + x.name + '">' + svg(x.icon, 14) + '</button>';
      }).join('') + '</span><button type="button" class="ld-plus" data-act="plus" data-k="plus" aria-expanded="' + S.plus + '" aria-label="New" title="New">' + svg('add') + '</button></div>';
    return h;
  }
  function pageHTML(id) {
    var p = P[id];
    if (p.part) return '<div class="ld-part"></div>';
    // Scripts stay on: without them the site loads all its pictures at once, about 9 MB in place of 0.3.
    if (p.live) return '<div class="ld-live"><iframe src="' + p.live + '" title="' + p.t + '" sandbox="allow-scripts allow-same-origin allow-popups allow-popups-to-escape-sandbox" referrerpolicy="no-referrer"></iframe><p><a href="' + p.live + '" target="_blank" rel="noopener">Open ' + p.t + '</a></p></div>';
    var h = '<div class="ld-band" style="background:' + p.band + '"><img class="ld-big" src="' + base + SITE[p.site].icon + '" alt=""><div><p class="ld-pt">' + esc(p.t) + '</p><p class="ld-ps">' + esc(p.sub) + '</p></div></div>';
    if (p.map) {
      return h + '<div class="ld-map" style="background-image:url(&quot;' + base + 'map.jpg&quot;)"><p><a href="' + p.url + '" target="_blank" rel="noopener">Open on OpenStreetMap</a>' +
        '<a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noopener">\u00a9 OpenStreetMap contributors</a></p></div>';
    }
    h += '<div class="ld-body">';
    if (p.film) h += '<div class="ld-film">' + filmHTML() + '</div>';
    if (p.signin) h += p.signin === 'done' ? '<p class="ld-in">' + svg('check', 22) + 'You\u2019re signed in.</p>' : '<div class="ld-in"><b>Sign in to Lake cabins</b><span class="ld-key">Sign in with a passkey</span></div>';
    if (p.search) h += searchHTML(p);
    if (p.from) h += '<button type="button" class="ld-back" data-act="results" data-id="' + id + '" data-k="back-' + id + '">' + svg('back', 14) + 'Results for \u201c' + esc(p.from.search) + '\u201d</button>';
    if (p.state === 'loading') h += '<p class="ld-say" role="status">Opening\u2026</p>';
    if (p.state === 'error' && !p.search) h += '<p class="ld-say">Wikipedia did not answer.</p>';
    if (p.pic) h += '<img class="ld-thumb" src="' + base + 'loon-photo.jpg" alt="A common loon swimming">';
    if (p.thumb) h += '<img class="ld-thumb" src="' + esc(p.thumb) + '" alt="">';
    if (p.text) h += '<p class="ld-ext">' + esc(p.text) + '</p>';
    if (p.cards) h += '<div class="ld-cards' + (p.look ? ' ld-' + p.look : '') + '">' + p.cards.map(function (c) { return '<div class="ld-card">' + (p.look === 'films' || p.look === 'tiles' ? '<i aria-hidden="true"></i>' : '') + '<b>' + esc(c[0]) + '</b><span>' + esc(c[1]) + '</span></div>'; }).join('') + '</div>';
    if (p.link) h += '<button type="button" class="ld-link" data-act="peek" data-peek="' + p.link + '" data-k="link-' + id + '">' + esc(p.linkText || P[p.link].t) + '<span aria-hidden="true">\u00a0\u2192</span></button>';
    if (p.url && p.state !== 'loading') {
      h += '<p class="ld-credit"><a href="' + esc(p.url) + '" target="_blank" rel="noopener">Read it on Wikipedia</a>' + (p.text ? '<span>Text <a href="https://creativecommons.org/licenses/by-sa/4.0/" target="_blank" rel="noopener">CC BY-SA 4.0</a></span>' : '') +
        (p.thumb ? '<span>Picture credit on the page</span>' : '') + (p.pic ? '<span>Photo <a href="https://commons.wikimedia.org/wiki/File:Gavia_immer_-Minocqua,_Wisconsin,_USA_-swimming-8.jpg" target="_blank" rel="noopener">John Picken</a>, <a href="https://creativecommons.org/licenses/by/2.0/" target="_blank" rel="noopener">CC BY 2.0</a></span>' : '') + '</p>';
    }
    return h + '</div>';
  }
  // Drawn here, so the small video shows nobody's film: a lake at dusk and this site's loon (index.html, #swim).
  function filmHTML() {
    return '<svg viewBox="0 0 160 90" role="img" aria-label="A drawn film of a loon on a lake"><defs><linearGradient id="ld-dusk" x2="0" y2="1"><stop stop-color="#1d3b4f"/><stop offset="1" stop-color="#c98f6d"/></linearGradient></defs><path fill="url(#ld-dusk)" d="M0 0h160v46H0z"/><circle cx="118" cy="34" r="8" fill="#ffd9a8"/>' +
      '<path fill="#10281f" d="M0 46V34l6-6 5 7 6-11 7 12 6-6 8 9 9-5 10 6 14-4 16 5 18-3 14 3 12-6 8 5 7-10 6 9 8-5v12Z"/><path fill="#1c5468" d="M0 46h160v44H0z"/>' +
      '<path d="M10 58h30M96 56h40M30 76h44M104 72h36" stroke="#7fb9c6" stroke-width=".8" stroke-linecap="round" opacity=".5"/><g class="ld-swim"><use href="#swim" transform="translate(46 64) scale(1.25)"/></g></svg>';
  }
  function searchHTML(p) {
    if (p.state === 'loading') return '<p class="ld-say" role="status">Searching\u2026</p>';
    var h = p.state === 'error' ? '<p class="ld-say">The search did not finish. Check your connection and try again.</p>'
      : p.items.length ? '' : '<p class="ld-say">Nothing found for \u201c' + esc(p.search) + '\u201d.</p>';
    h += '<ul class="ld-hits">' + p.items.map(function (r, i) {
      return '<li><button type="button" class="ld-hit" data-act="article" data-id="' + p.id + '" data-title="' + esc(r.title) + '" data-k="hit-' + p.n + '-' + i + '"><b>' + esc(r.title) + '</b><span>' + esc(r.snippet) + '</span></button></li>';
    }).join('') + '</ul>';
    return h + '<p class="ld-credit"><a href="https://duckduckgo.com/?q=' + encodeURIComponent(p.search) + '" target="_blank" rel="noopener">Search the whole web for \u201c' + esc(p.search) + '\u201d</a></p>';
  }
  function getJSON(url, done) {
    var ctl = new AbortController();
    var timer = setTimeout(function () { ctl.abort(); }, 8000);
    fetch(url, { signal: ctl.signal, credentials: 'omit' })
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
  function wiki(id, title, sub) {
    return { id: id, t: title, h: SITE.wikipedia.h, site: 'wikipedia', band: SITE.wikipedia.band, sub: sub, state: 'loading' };
  }
  function webSearch(q) {
    var id = 'search' + (++S.searches), p = P[id] = wiki(id, q, 'Search results from Wikipedia');
    p.search = q; p.items = []; p.n = S.searches;
    space().today.unshift(id);
    open(id);
    getJSON('https://en.wikipedia.org/w/api.php?action=query&list=search&format=json&origin=*&srlimit=6&srprop=snippet&srsearch=' + encodeURIComponent(q), function (err, j) {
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
    var name = encodeURIComponent(title.replace(/ /g, '_'));
    var results = P[id].search ? P[id] : P[id].from, p = P[id] = wiki(id, title, 'Wikipedia');
    p.from = results;
    p.url = 'https://en.wikipedia.org/wiki/' + name;
    open(id);
    getJSON('https://en.wikipedia.org/api/rest_v1/page/summary/' + name, function (err, j) {
      if (P[id] !== p) return;
      if (err || !j) p.state = 'error';
      else {
        p.state = 'done';
        p.text = j.extract || '';
        if (j.thumbnail && /^https:\/\/[a-z]+\.wikimedia\.org\//.test(j.thumbnail.source)) p.thumb = j.thumbnail.source;
        if (j.description) p.sub = j.description.charAt(0).toUpperCase() + j.description.slice(1);
        tick('search');
      }
      changed(id);
    });
  }
  // A pane stays in the document while its page is on screen, so drawing the window again never reloads a live site,
  // stops a recording or empties the sign-up form.
  var panes = [];
  function paintPanes() {
    var s = space(), split = !!(s.showSplit && s.split), ids = split ? s.split : [s.sel];
    var kept = panes.filter(function (p) { return ids.indexOf(p.id) >= 0 && p.html === pageHTML(p.id); });
    panes.forEach(function (p) {
      if (kept.indexOf(p) >= 0) return;
      if (p.part) document.getElementById('parts').appendChild(p.part);
      p.el.remove();
    });
    panes = ids.map(function (id, i) {
      var p = kept.filter(function (k) { return k.id === id; })[0] || newPane(id);
      if (main.children[i] !== p.el) main.insertBefore(p.el, main.children[i] || null);
      p.el.className = 'ld-pane' + (split && i === s.focus ? ' focus' : '');
      p.el.setAttribute('data-pane', i);
      p.el.style.setProperty('--ld-acc', s.accent);
      p.bar.hidden = !split;
      p.bar.innerHTML = !split ? '' : '<span class="ld-pnav" aria-hidden="true">' + svg('back', 14) + svg('fwd', 14) + svg('reload', 14) + '</span><span class="ld-ph">' + svg('link', 13) + esc(P[id].h) + '</span>' +
        '<button type="button" class="ld-ib" data-act="unsplit" data-i="' + i + '" data-k="unsplit-' + id + '" aria-label="Remove ' + esc(P[id].t) + ' from Split View" title="Remove from Split View">' + svg('x', 14) + '</button>';
      return p;
    });
    main.classList.toggle('ld-split-on', split);
  }
  function newPane(id) {
    var el = document.createElement('div'), html = pageHTML(id), part = P[id].part && document.getElementById(P[id].part);
    el.innerHTML = '<div class="ld-pbar"></div><div class="ld-page">' + html + '</div>';
    if (part) el.querySelector('.ld-part').appendChild(part);
    return { id: id, html: html, el: el, bar: el.firstChild, part: part };
  }
  // An address on this page that lies in one of its parts opens that part here, wherever the link was.
  function follow() {
    var to = document.getElementById(location.hash.slice(1));
    var id = to && Object.keys(P).filter(function (k) { return P[k].part && document.getElementById(P[k].part).contains(to); })[0];
    if (!id) return;
    closeLauncher(false);
    closePeek(true);
    open(id);
    if (story.settle) story.settle(); else root.scrollIntoView({ block: 'center' });
    // The form's place in its page; the marks for old addresses all stand at a page's top.
    if (to.closest('#join')) to.scrollIntoView({ block: 'nearest' });
  }

  function seen(id) {
    S.loaded[id] = true;
    S.recent = [id].concat(S.recent.filter(function (x) { return x !== id; }));
  }

  function render() {
    (space().showSplit && space().split ? space().split : [space().sel]).forEach(seen);
    var a = document.activeElement;
    var key = a && within(a) && a.getAttribute('data-k');
    root.style.setProperty('--ld-acc', space().accent);
    var old = side.querySelector('.ld-list'), at = old ? old.scrollTop : 0, moved = lastSpace !== S.cur || shown() !== lastShown;
    side.innerHTML = sideHTML();
    var list = side.querySelector('.ld-list'), cur = list.querySelector('[aria-current]');
    list.scrollTop = at;
    if (moved && cur) { var lr = list.getBoundingClientRect(), cr = cur.getBoundingClientRect(); if (cr.bottom > lr.bottom) list.scrollTop += cr.bottom - lr.bottom + 6; else if (cr.top < lr.top) list.scrollTop -= lr.top - cr.top + 6; }
    lastShown = shown();
    paintPanes();
    lastSpace = S.cur;
    paintGuide();
    paintPop();
    if (key) {
      var again = root.querySelector('[data-k="' + key + '"]') || guide.querySelector('[data-k="' + key + '"]');
      if (again) again.focus({ preventScroll: true });
    }
  }
  function within(el) { return root.contains(el) || guide.contains(el); }
  function showButton() { return guide.querySelector('[data-k="show"]'); }
  // One step at a time: eight numbers to pick from, then the picked step's words. A done step says what it taught.
  function paintGuide() {
    var at = STEPS.filter(function (st) { return st.id === S.step; })[0], done = !!S.done[S.step], star = S.step === 'star';
    var left = STEPS.some(function (st) { return !S.done[st.id]; });
    guide.innerHTML = '<ol class="ld-dots">' + STEPS.map(function (st, i) {
      var d = !!S.done[st.id];
      return '<li><button type="button" class="ld-dot' + (d ? ' done' : '') + (st === at ? ' on' : '') + '" data-pick="' + st.id + '" data-k="pick-' + st.id + '"' + (st === at ? ' aria-current="step"' : '') +
        ' aria-label="Step ' + (i + 1) + ', ' + st.title + (d ? ', done' : '') + '" title="' + st.title + '">' +
        (d ? '<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true"><path d="m3.5 8.5 3 3 6-7" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>' : i + 1) + '</button></li>';
    }).join('') + '</ol><p class="ld-now"><b>' + at.title + '</b> <span>' + (done ? at.learned : touch.matches ? at.touch : at.how) + '</span></p><p class="ld-acts">' +
      (done && left ? '<button type="button" class="ld-next" data-act="next" data-k="next">Next step</button>' : '') +
      (star ? '<a class="ld-show" href="https://github.com/picturesuo/loon" target="_blank" rel="noopener" data-k="show">' + svg('star', 14) + 'Star on GitHub</a>'
        : '<button type="button" class="ld-show" data-act="show" data-k="show">' + (done ? 'Show me again' : 'Show me') + '</button>') + '</p>';
  }
  function nextStep() {
    var from = STEPS.map(function (st) { return st.id; }).indexOf(S.step);
    var next = STEPS.slice(from + 1).concat(STEPS).filter(function (st) { return !S.done[st.id]; })[0];
    if (next) S.step = next.id;
    render();
    showButton().focus({ preventScroll: true });
    say(next ? next.title : '');
  }
  // Theme.accentMenu: the accent at 15 % brightness and 1.4 times its saturation, and 47.5 % of the way back to it.
  function menuColors(accent) {
    var rgb = [1, 3, 5].map(function (i) { return parseInt(accent.slice(i, i + 2), 16); });
    var high = Math.max.apply(null, rgb), low = Math.min.apply(null, rgb), keep = Math.min(1, 1.4 * (1 - low / high)) / (1 - low / high);
    var fill = rgb.map(function (v) { return 255 * .15 * (1 - (1 - v / high) * keep); });
    function css(c) { return 'rgb(' + c.map(Math.round).join() + ')'; }
    return { fill: css(fill), plate: css(fill.map(function (v, i) { return v + (rgb[i] - v) * .475; })) };
  }
  // The + panel and the site controls, as Loon draws them, each under or over the button that opened it.
  function paintPop() {
    pop.hidden = !(S.plus || S.site);
    pop.className = 'ld-pop ' + (S.plus ? 'plus' : 'site');
    if (S.plus) {
      var c = menuColors(space().accent);
      pop.style.setProperty('--ld-menu', c.fill); pop.style.setProperty('--ld-menu-on', c.plate);
      pop.innerHTML = [['new-space', 'space', 'New Space', '\u2303\u2009\u2318\u2009N'], ['new-folder', 'shut', 'New Folder', '\u2303\u2009\u2325\u2009\u2318\u2009N'], ['new-split', 'split', 'New Split', '\u2303\u2009\u21e7\u2009='], ['launcher', 'tab', 'New Tab', '\u2318\u2009T']].map(function (x, i) {
        return (i === 2 ? '<div class="ld-line"></div>' : '') + '<button type="button" class="ld-mi" data-act="' + x[0] + '" data-k="mi-' + x[0] + '">' + svg(x[1], 18) + '<span>' + x[2] + '</span><i>' + x[3] + '</i></button>';
      }).join('');
    } else if (S.site) {
      pop.innerHTML = '<p>Settings</p><button type="button" class="ld-set' + (S.ads ? ' lit' : '') + '" data-act="ads" data-k="ads"><em>' + svg('shield') + '</em><span><b>Allow Ads</b><small>' + (S.ads ? 'On' : 'Off') + '</small></span></button>' +
        [['video', 'Camera', 'Ask'], ['mic', 'Microphone', 'Ask'], ['drive', 'Site Data', 'Kept on this Mac']].map(function (x) { return '<div class="ld-set"><em>' + svg(x[0]) + '</em><span><b>' + x[1] + '</b><small>' + x[2] + '</small></span></div>'; }).join('') +
        '<div class="ld-line"></div><div class="ld-secure">' + svg('lock', 13) + 'Secure</div>';
    }
  }
  function closePop() { if (S.plus || S.site) { S.plus = S.site = false; render(); } }
  function takeOut(id) {
    var s = space(), at = s.today.indexOf(id);
    if (at >= 0) s.today.splice(at, 1);
    s.kept.forEach(function (k) { if (k.items && k.items.indexOf(id) >= 0) k.items.splice(k.items.indexOf(id), 1); });
    if (s.kept.indexOf(id) >= 0) s.kept.splice(s.kept.indexOf(id), 1);
    if (FAVS.indexOf(id) >= 0) FAVS.splice(FAVS.indexOf(id), 1);
  }
  function newFolder() {
    S.plus = S.site = false;
    // Just after the pinned tab on screen, or last.
    var now = shown(), at = KEPT.map(function (k) { return k === now || !!k.items && k.items.indexOf(now) >= 0; }).indexOf(true);
    S.rename = at < 0 ? KEPT.length : at + 1;
    KEPT.splice(S.rename, 0, { name: 'New Folder', open: true, items: [] });
    render();
    var f = side.querySelector('.ld-name');
    f.focus({ preventScroll: true }); f.select();
    f.closest('.ld-row').scrollIntoView({ block: 'nearest' });
    return f;
  }
  function endRename(save) {
    if (S.rename === null) return;
    var i = S.rename, f = side.querySelector('.ld-name');
    S.rename = null;
    if (save && f && f.value.trim()) KEPT[i].name = f.value.trim();
    render();
  }
  function intoFolder(id, fi) {
    var f = KEPT[fi];
    takeOut(id);
    fi = KEPT.indexOf(f);
    f.items.push(id); f.open = true;
    tick('folder');
    render();
    say(P[id].t + ' is in ' + f.name + '.');
  }
  function say(text) { if (staging) return; live.textContent = ''; setTimeout(function () { live.textContent = text; }, 30); }
  // The guide moves to a step the first time it is done, whichever step it was on.
  function tick(id) { if (!staging && !S.done[id]) { S.done[id] = true; S.step = id; } }

  // --- Doing ---------------------------------------------------------------------------------------------------------
  // A page that sits in the space's split shows there, beside its neighbors.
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
  // A closed tab leaves the sidebar; a pinned one stays, unloaded. The next tab down shows, as in Loon.
  function closeTab(id) {
    var s = space(), i = s.today.indexOf(id), at = s.split ? s.split.indexOf(id) : -1, was = shown() === id;
    if (i >= 0) s.today.splice(i, 1);
    S.loaded[id] = false;
    S.recent = S.recent.filter(function (x) { return x !== id; });
    if (at >= 0) leaveSplit(at);
    else if (was) s.sel = s.today[Math.max(0, Math.min(i, s.today.length - 1))] || keptIds(s).filter(function (x) { return x !== id; })[0] || FAVS[0];
    render();
    var row = side.querySelector('[aria-current="page"]');
    if (was && row) row.focus({ preventScroll: true });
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
  function leaveSplit(i) {
    var s = space(), left = s.split.filter(function (_, j) { return j !== i; });
    if (left.length < 2) {
      // The split may be off screen, where the page shown stays.
      if (s.showSplit || s.sel === s.split[i]) s.sel = left[0];
      s.split = null; s.showSplit = false;
    } else { s.split = left; s.focus = Math.min(s.focus - (i < s.focus ? 1 : 0), left.length - 1); }
  }
  function unsplit(i) {
    leaveSplit(i);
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
    if (!staging) peekEl.querySelector('[data-act="peek-close"]').focus({ preventScroll: true });
    say('Peek: ' + P[id].t + '. Escape closes it.');
  }
  // Back to what opened the launcher or a Peek; a drawn button has been drawn again since, so it is found by its key.
  function refocus() {
    var key = opener && opener.getAttribute('data-k');
    var el = key ? root.querySelector('[data-k="' + key + '"]') || guide.querySelector('[data-k="' + key + '"]') : opener;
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
      // A page in a closed folder has no row.
      var at = side.querySelector('[aria-current="page"]');
      if (at) at.focus({ preventScroll: true });
      return;
    }
    open(id);
    var row = side.querySelector('[data-k="row-' + id + '"]');
    if (row) row.focus({ preventScroll: true });
  }

  // The launcher's rows, five at most, in Loon's order (docs/command-bar.md). With nothing typed: the pages last looked
  // at in every space. Typed: the best match of this space or the favorites, then the search, then the other
  // matches. A match only another space has never leads, so Return never carries anyone out of their space.
  function results(typed) {
    var q = typed.trim().toLowerCase();
    var now = shown();
    if (!q) return S.recent.filter(function (id) { return id !== now && FAVS.indexOf(id) < 0; }).slice(0, 5).map(function (id) { return { id: id }; });
    var all = [];
    S.spaces.forEach(function (s) { all = all.concat(s.today, keptIds(s)); });
    var hits = all.concat(FAVS).filter(function (id, i, l) { return l.indexOf(id) === i; }).filter(function (id) { return P[id].t.toLowerCase().indexOf(q) >= 0; });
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

  // One view of the page's story (story.js), all at once. It ticks no step, takes no focus and says nothing, and it keeps
  // the visitor's own folders and favorites. The two pages only the story needs are in the sidebar while it shows them.
  var staging = false, small, sheet;
  function scene(name) {
    staging = true;
    closeLauncher(false);
    closePeek(true);
    endRename(false);
    S.plus = S.site = false;
    S.spaces.forEach(function (s) { s.split = null; s.showSplit = false; });
    var at = /^(work|split|touch|signed-in)$/.test(name) ? 2 : name === 'weekend' ? 1 : 0, s = S.spaces[at], film = name === 'film' || name === 'small-video', sign = name === 'touch' || name === 'signed-in';
    extra(S.spaces[0], 'film', film);
    extra(S.spaces[2], 'signin', sign);
    S.cur = at;
    s.sel = name === 'film' ? 'film' : sign ? 'signin' : ['loon', 'group', 'review'][at];
    P.signin.signin = name === 'signed-in' ? 'done' : 'ask';
    KEPT.forEach(function (k) { if (k.name === 'Lake house') k.open = name === 'folder'; });
    if (name === 'split') { s.split = ['review', 'board']; s.showSplit = true; s.focus = 1; }
    small.hidden = name !== 'small-video';
    small.innerHTML = small.hidden ? '' : filmHTML();
    sheet.hidden = name !== 'touch';
    sheet.innerHTML = sheet.hidden ? '' : '<div>' + svg('finger', 44) + '<b>Loon is trying to sign in to example.com with a passkey.</b><span>Touch ID to allow this.</span></div>';
    render();
    if (name === 'peek') openPeek('minnesota', null);
    staging = false;
  }
  function extra(s, id, on) {
    var i = s.today.indexOf(id);
    if (on && i < 0) s.today.unshift(id);
    if (!on && i >= 0) s.today.splice(i, 1);
    if (!on) S.recent = S.recent.filter(function (x) { return x !== id; });
    S.loaded[id] = on;
  }

  // story.js fills in settle, which brings the small Loon to rest, whole and on screen.
  var story = window.loonStory = { scene: scene, settle: null };
  function bring() {
    var box = root.getBoundingClientRect();
    if (story.settle) { if (box.top < -8 || box.top > window.innerHeight * .4 || box.left < -8 || box.right > window.innerWidth + 8) story.settle(); return; }
    if (box.top < 0 || box.top > window.innerHeight * .6) root.scrollIntoView({ block: 'start', behavior: still.matches ? 'auto' : 'smooth' });
  }
  // "Show me": each step does itself, for a phone with no drag and for anyone who would rather watch.
  function show(step) {
    closeLauncher(false);
    closePeek(true);
    endRename(true);
    S.plus = S.site = false;
    bring();
    if (step === 'space') goSpace((S.cur + 1) % S.spaces.length);
    else if (step === 'launcher') openLauncher(showButton(), 'mail');
    else if (step === 'split') {
      var s = space();
      if (s.split) { s.showSplit = true; tick('split'); render(); return; }
      var mine = s.sel;
      splitWith(s.today.concat(keptIds(s)).filter(function (id) { return id !== mine; })[0], 0, true);
    } else if (step === 'search') {
      openLauncher(showButton(), 'aurora');
    } else if (step === 'peek') {
      S.cur = 0;
      S.spaces[0].sel = 'loon';
      S.spaces[0].showSplit = false;
      render();
      openPeek('minnesota', showButton());
    } else if (step === 'private') { S.site = true; tick('private'); render(); say('Site controls. Allow Ads is off.'); }
    else if (step === 'folder') {
      var had = KEPT.filter(function (k) { return k.name === 'Trip plans'; })[0], pickId = space().today.filter(function (id) { return !P[id].search && !P[id].from; })[0];
      if (had) { had.open = true; if (pickId) intoFolder(pickId, KEPT.indexOf(had)); else { tick('folder'); render(); } return; }
      S.plus = true; render();
      setTimeout(function () {
        if (!S.plus) return;
        newFolder().value = 'Trip plans';
        var made = KEPT[S.rename];
        setTimeout(function () { endRename(true); if (pickId) intoFolder(pickId, KEPT.indexOf(made)); else { tick('folder'); render(); } }, still.matches ? 0 : 700);
      }, still.matches ? 0 : 700);
    }
  }

  // --- Input -----------------------------------------------------------------------------------------------------
  var drag = null, suppressClick = false;
  function onClick(e) {
    // The link itself opens GitHub; only the guide is drawn again, after the browser has followed it.
    if (e.target.closest('a.ld-show')) { tick('star'); setTimeout(render, 0); return; }
    if (suppressClick) { e.preventDefault(); return; }
    // Drawn after the browser has followed the link, which a link no longer on the page would not be.
    if (e.target.closest('a')) { setTimeout(closePop, 0); return; }
    // A click on the dimmed window around the launcher or a Peek closes it.
    if (e.target === scrim) { closeLauncher(true); return; }
    if (e.target === peekEl) { closePeek(false); return; }
    var t = e.target.closest('button, .ld-li');
    if (!t || !within(t)) { closePop(); return; }
    if (t.classList.contains('ld-li')) { choose(+t.getAttribute('data-i')); return; }
    var act = t.getAttribute('data-act');
    if (act === 'plus') { S.site = false; S.plus = !S.plus; render(); return; }
    if (act === 'site') { S.plus = false; S.site = !S.site; if (S.site) tick('private'); render(); return; }
    if (act === 'ads') { S.ads = !S.ads; render(); return; }
    if (act === 'new-folder') { newFolder(); return; }
    if (act === 'new-split') { S.plus = false; show('split'); return; }
    if (act === 'new-space') {
      S.plus = false;
      if (S.spaces.length < 5) S.spaces.push({ name: 'Space ' + (S.spaces.length + 1), icon: NEXT[S.spaces.length - 3].icon, accent: NEXT[S.spaces.length - 3].accent, kept: KEPT, today: [], sel: keptIds({ kept: KEPT })[0] || FAVS[0], split: null, showSplit: false, focus: 0 });
      goSpace(S.spaces.length - 1); render(); return;
    }
    S.plus = S.site = false;
    if (t.hasAttribute('data-open')) {
      var id = t.getAttribute('data-open');
      // ⌥-click opens a page beside the one on screen, as in Loon.
      if (e.altKey && splitWith(id, (space().showSplit && space().split ? space().split.length - 1 : 0), true)) return;
      open(id);
      // Some of the story's steps show the window larger than the screen; a page opened there would be cut off.
      bring();
    } else if (t.hasAttribute('data-folder')) {
      var f = space().kept[+t.getAttribute('data-folder')];
      f.open = !f.open;
      render();
    } else if (t.hasAttribute('data-space')) goSpace(+t.getAttribute('data-space'));
    else if (t.hasAttribute('data-pick')) { S.step = t.getAttribute('data-pick'); render(); }
    else if (act === 'show') show(S.step);
    else if (act === 'next') nextStep();
    else if (act === 'launcher') openLauncher(t);
    else if (act === 'article') openArticle(t.getAttribute('data-id'), t.getAttribute('data-title'));
    else if (act === 'results') { var id = t.getAttribute('data-id'); P[id] = P[id].from; open(id); }
    else if (act === 'unsplit') unsplit(+t.getAttribute('data-i'));
    else if (act === 'peek') openPeek(t.getAttribute('data-peek'), t);
    else if (act === 'peek-close') closePeek(false);
    else if (act === 'peek-tab') peekToTab();
    else if (act === 'peek-split') peekToTab(true);
    else if (act === 'close') closeTab(t.getAttribute('data-id'));
  }
  function onKey(e) {
    if (e.target.classList.contains('ld-name')) {
      if (e.key === 'Enter' || e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); endRename(e.key === 'Enter'); }
      return;
    }
    if ((S.plus || S.site) && e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); closePop(); return; }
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
    bring();
    openLauncher(t && within(t) ? t : null);
  }

  // Drag a page from the sidebar over the page area: the left or right third of a pane lights in the space's
  // accent and dropping there puts the page on that side. Touch has no drag here; Show me does it instead.
  function onDown(e) {
    if (S.rename !== null && !e.target.closest('.ld-name')) endRename(true);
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
    root.querySelectorAll('.ld-into').forEach(function (d) { d.classList.remove('ld-into'); });
    if (!z) {
      var under = document.elementFromPoint(e.clientX, e.clientY), fo = under && under.closest('[data-folder]'), fa = under && under.closest('.ld-favs');
      if (fo && side.contains(fo)) { z = { folder: +fo.getAttribute('data-folder') }; fo.classList.add('ld-into'); }
      else if (fa && side.contains(fa) && FAVS.indexOf(drag.id) < 0 && FAVS.length < 9) { z = { fav: true }; fa.classList.add('ld-into'); }
    }
    root.querySelectorAll('.ld-drop').forEach(function (d) { d.remove(); });
    drag.zone = z;
    if (z && z.el) {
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
    root.querySelectorAll('.ld-into').forEach(function (x) { x.classList.remove('ld-into'); });
    root.classList.remove('ld-is-dragging');
    root.querySelectorAll('.ld-drop').forEach(function (x) { x.remove(); });
    // A drag that ends over another element still fires one click on their common ancestor; skip just that one.
    suppressClick = true;
    setTimeout(function () { suppressClick = false; }, 0);
    if (d.zone && d.zone.folder !== undefined) { intoFolder(d.id, d.zone.folder); return; }
    if (d.zone && d.zone.fav) { takeOut(d.id); FAVS.push(d.id); render(); say(P[d.id].t + ' is a favorite.'); return; }
    if (!d.zone || !splitWith(d.id, d.zone.i, d.zone.after)) render();
  }

  function start() {
    var fig = build();
    mount.textContent = '';
    while (fig.firstChild) mount.appendChild(fig.firstChild);
    mount.classList.add('ld');
    root = mount;
    document.getElementById('parts').hidden = true;
    render();
    root.addEventListener('click', onClick);
    guide.addEventListener('click', onClick);
    root.addEventListener('keydown', onKey);
    root.addEventListener('focusout', function (e) { if (e.target.classList && e.target.classList.contains('ld-name')) setTimeout(function () { if (S.rename !== null && !root.querySelector('.ld-name:focus')) endRename(true); }, 0); });
    root.addEventListener('pointerdown', onDown);
    window.addEventListener('pointermove', onMove);
    window.addEventListener('pointerup', onUp);
    window.addEventListener('pointercancel', onUp);
    document.addEventListener('keydown', onDocKey);
    // A click on a link to the address already in the bar changes nothing there, and still opens its part.
    document.addEventListener('click', function (e) { if (e.target.closest('a[href^="#"]')) setTimeout(follow, 0); });
    window.addEventListener('hashchange', follow);
    follow();
  }
  start();
})();
