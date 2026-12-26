// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Runs index.html as a Loon window: one page at a time beside the sidebar or two in a split, with spaces, the launcher,
// Peek and web search. Nothing typed here leaves the page except a search, which goes to Wikipedia, and the sign-up form's
// email. Every page keeps its #address, so links from elsewhere and the browser's own Back and Forward land on it.
(() => {
  const $ = (id) => document.getElementById(id);
  const win = $('win'), side = $('side'), stage = $('stage'), scrim = $('scrim'), typed = $('typed'), found = $('found');
  const phone = matchMedia('(max-width: 719px)');
  const siteTitle = document.title;

  function make(tag, props, ...kids) {
    const el = Object.assign(document.createElement(tag), props);
    el.append(...kids);
    return el;
  }
  function icon(name) {
    const app = name.startsWith('app-');
    const box = make('span');
    box.innerHTML = `<svg class="${app ? 'art' : 'i'}" viewBox="0 0 ${app ? '32 32' : '24 24'}" aria-hidden="true"><use href="#${name}"/></svg>`;
    return box.firstChild;
  }
  function iconButton(name, label, run, more) {
    const b = make('button', { type: 'button', title: label, ...more }, icon(name));
    b.setAttribute('aria-label', label);
    b.addEventListener('click', run);
    return b;
  }
  function say(text) { $('status').textContent = text; }

  // ---- Pages ----

  const HOST = 'loonbrowser.com';
  const pane = (id) => { const el = $(id); return el && el.matches('.pane:not(.no-js, [hidden])') ? el : null; };
  const nameOf = (id) => $(id).dataset.name;
  const iconOf = (id) => $(id).dataset.icon;
  const hostOf = (id) => $(id).dataset.host || HOST;

  // What each space holds beyond its fixed rows: tabs opened here, its split, and the page it was last left on.
  const spaces = {
    home: { name: 'Home', icon: 'i-loon', tint: 0, tabs: [], split: null, last: ['home'] },
    lake: { name: 'Sample tabs', icon: 'i-leaf', tint: 0, tabs: [], split: null, last: ['notes'] },
  };
  let view = { panes: [], focus: 0, space: 'home' };
  let share = 50;
  let peeked = null;
  let imported = false;

  function addBar(p) {
    const id = p.id;
    p.prepend(make('div', { className: 'bar js-only' },
      iconButton('i-swap', 'Swap sides', () => go([...view.panes].reverse(), { focus: 1 - view.focus }), { className: 'sp' }),
      make('b', {}, icon(iconOf(id)), hostOf(id)),
      iconButton('i-split', 'Open in a split', () => { closePeek(); splitWith(id); }, { className: 'pk' }),
      iconButton('i-grow', 'Open as a tab', () => { closePeek(); go([id]); }, { className: 'pk' }),
      iconButton('i-x', 'Close', () => (peeked === id ? closePeek() : unsplit(id)))));
  }
  document.querySelectorAll('.pane:not(.no-js)').forEach(addBar);

  const sash = make('div', { className: 'sash', tabIndex: 0 });
  sash.setAttribute('role', 'separator');
  sash.setAttribute('aria-orientation', 'vertical');
  sash.setAttribute('aria-label', 'Resize the split');
  sash.setAttribute('aria-valuemin', 37);
  sash.setAttribute('aria-valuemax', 63);
  const dim = make('div', { className: 'dim' });
  stage.append(sash, dim);

  // ---- History ----
  // Each entry carries its place, so Back and Forward know when there is nowhere to go. The newest place is kept for a
  // reload, which keeps the browser's history but not this script's memory.

  const TOP = 'loon-win-top';
  let place = 0;
  function top() { try { return Number(sessionStorage.getItem(TOP)) || 0; } catch { return 0; } }
  function setTop(n) { try { sessionStorage.setItem(TOP, n); } catch { /* A browser that keeps no storage loses only Forward's dimming. */ } }
  function address({ panes }) {
    if (panes.length > 1) return '#split';
    if (panes[0] === 'home' || $(panes[0]).dataset.made) return location.pathname + location.search;
    return '#' + panes[0];
  }

  // Shows one page or two. With no space named, the page's own space comes forward with it.
  function go(panes, { space, focus = 0, record = true, quiet = false } = {}) {
    panes = panes.filter((id, i) => pane(id) && panes.indexOf(id) === i);
    if (!panes.length) panes = ['home'];
    space = space || $(panes[focus] || panes[0]).dataset.space || view.space;
    if (peeked) closePeek();
    const same = view.space === space && view.panes.join() === panes.join();
    const before = view;
    view = { panes, focus: Math.min(focus, panes.length - 1), space };
    const here = spaces[space];
    panes.forEach((id) => { if (!hasRow(id) && !here.tabs.includes(id)) here.tabs.unshift(id); });
    here.last = panes;
    if (panes.length > 1) { here.split = panes; tick('split'); }
    if (before.panes.length && before.space !== space) {
      side.classList.add('moved');
      tick('space');
    }
    if (record && !same) {
      place += 1;
      setTop(place);
      history.pushState({ at: place, ...view }, '', address(view));
    } else {
      history.replaceState({ at: place, ...view }, '', address(view));
    }
    draw();
    panes.forEach((id) => { if (!before.panes.includes(id)) $(id).scrollTop = 0; });
    if (phone.matches && !same) scrollTo(0, 0);
    if (panes.includes('join') && !before.panes.includes('join')) document.dispatchEvent(new Event('loon:join'));
    if (quiet) return;
    say(panes.map(nameOf).join(' and ') + (panes.length > 1 ? ' are side by side.' : ' is open.'));
    focusPage(panes[view.focus]);
  }
  // Whether the sidebar always has a row or favorite for this page.
  function hasRow(id) { return !!side.querySelector(`.favs a[href="#${id}"], .space a[href="#${id}"]`); }
  function focusPage(id) {
    const h = $(id).querySelector('h1, h2');
    h.tabIndex = -1;
    h.focus({ preventScroll: true });
  }

  function splitWith(id, onLeft) {
    const now = view.panes[view.focus];
    if (id === now && view.panes.length === 1) return;
    let next = view.panes.length > 1 && !view.panes.includes(id) ? [...view.panes] : [now === id ? view.panes[1 - view.focus] : now];
    if (next.length > 1) next[onLeft ? 0 : 1] = id;
    else next = onLeft ? [id, next[0]] : [next[0], id];
    go(next, { space: view.space, focus: next.indexOf(id) });
  }
  function unsplit(id) {
    spaces[view.space].split = null;
    go(view.panes.filter((x) => x !== id), { space: view.space });
  }
  function closeTab(id) {
    const s = spaces[view.space];
    s.tabs = s.tabs.filter((x) => x !== id);
    if (s.split && s.split.includes(id)) s.split = null;
    const shown = view.panes.includes(id);
    const rest = view.panes.filter((x) => x !== id);
    s.last = s.last.filter((x) => x !== id);
    if (!s.last.length) s.last = [view.space === 'home' ? 'home' : 'notes'];
    if (shown) go(rest.length ? rest : s.last, { space: view.space });
    if ($(id).dataset.made) $(id).remove();
    if (!shown) draw();
  }

  function goSpace(id) {
    go(spaces[id].last, { space: id });
  }

  // ---- Drawing ----

  function draw() {
    const two = view.panes.length > 1;
    const s = spaces[view.space];
    document.querySelectorAll('.pane').forEach((p) => {
      const i = view.panes.indexOf(p.id);
      p.classList.toggle('on', i >= 0);
      p.classList.toggle('first', two && i === 0);
      p.classList.toggle('second', two && i === 1);
      p.classList.toggle('focus', two && i === view.focus);
    });
    stage.classList.toggle('split', two);
    stage.style.setProperty('--share', share);
    sash.setAttribute('aria-valuenow', Math.round(share));

    const current = view.panes[view.focus];
    $('addr').textContent = hostOf(current);
    document.title = current === 'home' && !two ? siteTitle : view.panes.map(nameOf).join(' and ') + ' · Loon';
    $('back').disabled = place <= 0;
    $('fwd').disabled = place >= top();

    side.querySelectorAll('.favs a, .space a').forEach((a) => {
      if (!two && a.getAttribute('href') === '#' + current) a.setAttribute('aria-current', 'page');
      else a.removeAttribute('aria-current');
    });
    side.querySelectorAll('.space').forEach((n) => {
      const id = n.dataset.space, sp = spaces[id];
      n.hidden = id !== view.space;
      n.setAttribute('aria-label', sp.name + ' space');
      n.querySelector('.space-name use').setAttribute('href', '#' + sp.icon);
      const b = side.querySelector(`[data-to="${id}"]`);
      b.setAttribute('aria-pressed', id === view.space);
      b.setAttribute('aria-label', sp.name);
      b.title = sp.name;
      b.querySelector('use').setAttribute('href', '#' + sp.icon);
    });
    $('lake-name').textContent = spaces.lake.name;
    $('folder').hidden = !imported;

    win.style.setProperty('--glass', TINTS[s.tint].glass);
    win.style.setProperty('--acc', TINTS[s.tint].accent);
    document.querySelectorAll('#tints input').forEach((r, i) => { r.checked = i === s.tint; });
    document.querySelectorAll('#icons input').forEach((r) => { r.checked = r.value === s.icon; });

    const today = $('today');
    today.replaceChildren();
    if (s.split) {
      const pair = make('button', { type: 'button', className: 'pair' }, ...s.split.map((id, i) =>
        make('span', { className: two && i === view.focus ? 'focus' : '' }, icon(iconOf(id)), make('b', {}, nameOf(id)))));
      pair.setAttribute('aria-label', 'Split view: ' + s.split.map(nameOf).join(' and '));
      if (two) pair.setAttribute('aria-current', 'page');
      pair.addEventListener('click', (e) => {
        const half = [...pair.children].indexOf(e.target.closest('span'));
        go(s.split, { space: view.space, focus: Math.max(half, 0) });
      });
      today.append(pair);
    }
    s.tabs.filter((id) => !(s.split || []).includes(id)).forEach((id) => {
      const a = make('a', { className: 'row', href: '#' + id }, icon(iconOf(id)), make('span', {}, nameOf(id)));
      if (!two && id === current) a.setAttribute('aria-current', 'page');
      today.append(make('div', { className: 'shown' }, a, iconButton('i-x', 'Close ' + nameOf(id), () => closeTab(id))));
    });
    if (phone.matches) {
      const row = side.querySelector('.list [aria-current]');
      if (row) $('list').scrollLeft = row.offsetLeft - ($('list').clientWidth - row.offsetWidth) / 2;
    }
  }

  function setFocus(i) {
    if (i < 0 || view.focus === i || view.panes.length < 2) return;
    view.focus = i;
    history.replaceState({ at: place, ...view }, '', address(view));
    draw();
  }
  ['pointerdown', 'focusin'].forEach((type) => stage.addEventListener(type, (e) => {
    const p = e.target.closest('.pane');
    if (p && !peeked) setFocus(view.panes.indexOf(p.id));
  }));

  // ---- Try it ----

  function tick(step) {
    const b = document.querySelector(`[data-step="${step}"]`);
    if (b.classList.contains('done')) return;
    b.classList.add('done');
    b.append(make('span', { className: 'sr' }, ' (done)'));
  }
  const steps = {
    space: () => goSpace(view.space === 'home' ? 'lake' : 'home'),
    launcher: () => openLauncher(),
    split: () => go(['notes', 'map'], { space: 'lake' }),
    peek: () => { go(['notes'], { quiet: true }); openPeek('calls'); },
    // Fills in a search and stops there: it leaves the page only when the visitor presses Return.
    search: () => openLauncher('common loon'),
  };

  // ---- Peek ----

  let peekFrom = null;
  function openPeek(id) {
    closePeek();
    peekFrom = document.activeElement;
    peeked = id;
    $(id).classList.add('peeked');
    $(id).scrollTop = 0;
    stage.classList.add('peeking');
    view.panes.forEach((p) => { $(p).inert = true; });
    tick('peek');
    say(nameOf(id) + ' is open in Peek. Escape closes it.');
    focusPage(id);
  }
  function closePeek() {
    if (!peeked) return;
    $(peeked).classList.remove('peeked');
    stage.classList.remove('peeking');
    view.panes.forEach((p) => { $(p).inert = false; });
    peeked = null;
    if (peekFrom && peekFrom.isConnected) peekFrom.focus({ preventScroll: true });
  }
  dim.addEventListener('click', closePeek);

  // ---- The launcher ----

  let rows = [], picked = 0, launchFrom = null;
  function matches(query) {
    const q = query.trim().toLowerCase();
    const all = [...document.querySelectorAll('.pane:not(.no-js, [hidden])')].map((p) => p.id).filter((id) => !(view.panes.length === 1 && view.panes[0] === id));
    const where = (id) => ($(id).dataset.space ? spaces[$(id).dataset.space].name : spaces[view.space].name);
    const page = (id) => ({ name: nameOf(id), icon: iconOf(id), note: where(id), run: () => go([id]) });
    const split = { name: 'Split view', icon: 'i-split', note: spaces.lake.name, words: 'side by side two', run: steps.split };
    const others = Object.keys(spaces).filter((id) => id !== view.space)
      .map((id) => ({ name: spaces[id].name, icon: spaces[id].icon, note: 'Space', words: 'switch', run: () => goSpace(id) }));
    const pages = all.map((id) => ({ ...page(id), words: $(id).dataset.words || '' }));
    if (!q) return [...pages.filter((r) => r.name !== 'Welcome'), split].slice(0, 5);
    const rank = (r) => {
      const n = r.name.toLowerCase();
      if (n.startsWith(q)) return 0;
      if (n.split(' ').some((w) => w.startsWith(q))) return 1;
      if (r.words.split(' ').some((w) => w.startsWith(q))) return 2;
      return n.includes(q) ? 3 : -1;
    };
    const hits = [...pages, split, ...others].map((r) => [rank(r), r]).filter(([n]) => n >= 0).sort((a, b) => a[0] - b[0]).map(([, r]) => r);
    const web = { name: `Search Wikipedia for “${query.trim()}”`, icon: 'i-search', note: 'Web', run: () => webSearch(query.trim()) };
    return [...hits.slice(0, 5), web];
  }
  function drawRows() {
    found.replaceChildren(...rows.map((r, i) => {
      const el = make('div', { className: 'hit', id: 'hit-' + i }, icon(r.icon), make('b', {}, r.name), make('small', {}, r.note));
      el.setAttribute('role', 'option');
      el.setAttribute('aria-selected', i === picked);
      el.addEventListener('click', () => choose(i));
      return el;
    }));
    typed.setAttribute('aria-activedescendant', 'hit-' + picked);
  }
  function openLauncher(text = '') {
    closeMenu();
    if (scrim.hidden) launchFrom = document.activeElement;
    scrim.hidden = false;
    side.inert = stage.inert = true;
    typed.value = text;
    rows = matches(text);
    picked = 0;
    drawRows();
    typed.focus();
    tick('launcher');
  }
  function closeLauncher() {
    if (scrim.hidden) return;
    scrim.hidden = true;
    side.inert = stage.inert = false;
    // The browser takes the focus out of a hidden field only when it next draws; until then a T would still be typing.
    typed.blur();
    if (launchFrom && launchFrom.isConnected) launchFrom.focus({ preventScroll: true });
  }
  function choose(i) {
    const row = rows[i];
    closeLauncher();
    row.run();
  }
  typed.addEventListener('input', () => { rows = matches(typed.value); picked = 0; drawRows(); });
  typed.addEventListener('keydown', (e) => {
    if (e.isComposing) return;
    const step = { ArrowDown: 1, ArrowUp: -1 }[e.key];
    if (step) { picked = (picked + step + rows.length) % rows.length; drawRows(); }
    else if (e.key === 'Enter') choose(picked);
    else if (e.key !== 'Tab') return;
    e.preventDefault();
  });
  scrim.addEventListener('pointerdown', (e) => { if (e.target === scrim) { e.preventDefault(); closeLauncher(); } });

  // ---- Web search ----
  // Wikipedia answers, because a web page may read its search but not a search engine's. In Loon itself the visitor's own
  // search engine does.

  const WIKI = 'https://en.wikipedia.org';
  let searches = 0;
  async function getJSON(url) {
    const answer = await fetch(url, { credentials: 'omit', signal: AbortSignal.timeout(8000) });
    if (!answer.ok) throw new Error(answer.status);
    return answer.json();
  }
  // Parsed as a document of its own, which loads and runs nothing the answer might hold.
  const plain = (html) => new DOMParser().parseFromString(html, 'text/html').body.textContent;
  function outLink(href, text) { return make('a', { href, target: '_blank', rel: 'noopener' }, text + ' ↗'); }

  function webSearch(query) {
    const id = 'web-' + (++searches);
    const page = make('div', { className: 'page' });
    const p = make('section', { className: 'pane web', id }, page);
    Object.assign(p.dataset, { made: 'yes', name: query, icon: 'i-search', host: 'en.wikipedia.org', space: view.space });
    p.setAttribute('aria-label', query);
    sash.before(p);
    addBar(p);
    p.again = () => results(p, page, query);
    p.again();
    tick('search');
    go([id], { space: view.space });
  }
  // The newest thing asked of a page is the one it shows, whichever answer comes first.
  function results(p, page, query) {
    const turn = p.turn = {};
    const web = make('p', { className: 'links' }, outLink('https://duckduckgo.com/?q=' + encodeURIComponent(query), `Search the whole web for “${query}”`));
    const show = (...body) => page.replaceChildren(make('p', { className: 'kicker' }, 'Wikipedia'), make('h2', {}, query), ...body, web);
    show(make('p', { className: 'sub' }, 'Searching…'));
    getJSON(`${WIKI}/w/api.php?action=query&list=search&format=json&origin=*&srlimit=6&srprop=snippet&srsearch=${encodeURIComponent(query)}`).then((j) => {
      if (p.turn !== turn) return;
      const hits = j.query.search;
      if (!hits.length) show(make('p', { className: 'sub' }, 'Nothing on Wikipedia for this.'));
      else {
        show(make('div', { className: 'hits' }, ...hits.map((hit) => {
          const b = make('button', { type: 'button' }, make('b', {}, hit.title), make('span', {}, plain(hit.snippet)));
          b.addEventListener('click', () => article(p, page, hit.title, query));
          return b;
        })));
      }
      say(`${hits.length} results for ${query}.`);
    }).catch(() => {
      if (p.turn !== turn) return;
      show(make('p', { className: 'sub' }, 'Wikipedia did not answer. Reload to try again.'));
      say('The search did not finish.');
    });
  }
  function article(p, page, title, query) {
    const turn = p.turn = {};
    const path = encodeURIComponent(title.replace(/ /g, '_'));
    const back = make('button', { type: 'button', className: 'link' }, `‹ Results for “${query}”`);
    back.addEventListener('click', () => { p.again = () => results(p, page, query); p.again(); p.scrollTop = 0; focusPage(p.id); });
    const show = (...body) => page.replaceChildren(make('p', { className: 'kicker' }, back), make('h2', {}, title), ...body,
      make('p', { className: 'links' }, outLink(`${WIKI}/wiki/${path}`, 'Read it all on Wikipedia')));
    p.again = () => article(p, page, title, query);
    show(make('p', { className: 'sub' }, 'Opening…'));
    p.scrollTop = 0;
    focusPage(p.id);
    getJSON(`${WIKI}/api/rest_v1/page/summary/${path}`).then((j) => {
      if (p.turn !== turn) return;
      const text = make('div', { className: 'article' });
      const picture = j.thumbnail && j.thumbnail.source;
      if (/^https:\/\/[a-z]+\.wikimedia\.org\//.test(picture)) text.append(make('img', { src: picture, alt: '' }));
      text.append(make('p', {}, j.extract || 'This page has no summary.'));
      show(text);
      focusPage(p.id);
    }).catch(() => {
      if (p.turn !== turn) return;
      show(make('p', { className: 'sub' }, 'Wikipedia did not answer. Reload to try again.'));
      focusPage(p.id);
    });
  }

  // ---- Moving from Arc ----

  let undoTimer = 0;
  function bring(on) {
    clearTimeout(undoTimer);
    imported = on;
    spaces.lake.name = on ? 'North Shore' : 'Sample tabs';
    $('notice').hidden = !on;
    if (on) {
      $('folder').setAttribute('aria-expanded', 'true');
      undoTimer = setTimeout(() => { $('notice').hidden = true; }, 30000);
      go(['notes', 'map'], { space: 'lake' });
    } else {
      spaces.lake.split = null;
      spaces.lake.last = ['notes'];
      go(['arc']);
      say('Undone. The sample Arc space is gone.');
    }
  }
  $('bring').addEventListener('click', () => bring(true));
  $('undo').addEventListener('click', () => bring(false));
  $('folder').addEventListener('click', () => {
    $('folder').setAttribute('aria-expanded', $('folder').getAttribute('aria-expanded') !== 'true');
  });

  // ---- Color and icon ----
  // A space's color is its hue laid at 18% over Loon's Neutral Glass, as Tinted Glass does; the accent is the same hue
  // dark enough for white words.

  const over = (hex) => '#' + [1, 3, 5].map((i, n) => Math.round(parseInt(hex.slice(i, i + 2), 16) * .18 + [246, 246, 247][n] * .82).toString(16).padStart(2, '0')).join('');
  const TINTS = [
    { name: 'Neutral', dot: '#fff', glass: '#f6f6f7', accent: '#2f6f97' },
    ...[['Sky', '#5cb3f2', '#1f6da6'], ['Teal', '#5cf2e6', '#12736a'], ['Orange', '#f2985c', '#a4501a'], ['Pink', '#f25ca7', '#ad2d6b'],
      ['Violet', '#a25cf2', '#7137c4'], ['Blue', '#5c70f2', '#3b4fc4']].map(([name, dot, accent]) => ({ name, dot, accent, glass: over(dot) })),
  ];
  const ICONS = [['Loon', 'i-loon'], ['Leaf', 'i-leaf'], ['Star', 'i-star'], ['Heart', 'i-heart'], ['Sun', 'i-sun'], ['Folder', 'i-folder']];
  function choice(group, name, value, pick, ...kids) {
    const input = make('input', { type: 'radio', name: group, value, title: name });
    input.setAttribute('aria-label', name);
    input.addEventListener('change', () => { pick(); draw(); say(`${spaces[view.space].name} is now ${name}.`); });
    const label = make('label', {}, input, ...kids);
    $(group).append(label);
    return label;
  }
  TINTS.forEach((t, i) => choice('tints', t.name, i, () => { spaces[view.space].tint = i; }).style.setProperty('--c', t.dot));
  ICONS.forEach(([name, id]) => choice('icons', name, id, () => { spaces[view.space].icon = id; }, icon(id)));
  $('reset').addEventListener('click', () => {
    Object.assign(spaces.home, { tint: 0, icon: 'i-loon' });
    Object.assign(spaces.lake, { tint: 0, icon: 'i-leaf' });
    draw();
    say('Colors and icons are back to how they were.');
  });

  // ---- The email ----

  const write = $('write'), mail = $('mail');
  mail.addEventListener('input', () => {
    const body = $('words').value.trim().replace(/\r?\n/g, '\r\n');
    write.href = `mailto:${$('address').textContent}?subject=${encodeURIComponent(mail.elements.topic.value)}` + (body && '&body=' + encodeURIComponent(body));
  });
  mail.addEventListener('submit', (e) => { e.preventDefault(); write.click(); });

  document.querySelectorAll('[data-copy]').forEach((b) => b.addEventListener('click', async () => {
    const target = $(b.dataset.copy);
    try {
      await navigator.clipboard.writeText(target.textContent);
      b.textContent = 'Copied';
      say('Copied.');
      setTimeout(() => { b.textContent = 'Copy'; }, 2000);
    } catch {
      // The browser kept the clipboard to itself: select the words, so Command-C finishes the job.
      getSelection().selectAllChildren(target);
      say('Selected. Press Command C to copy.');
    }
  }));

  // ---- The sidebar's own buttons ----

  function tuck(on) {
    win.classList.toggle('tucked', on);
    win.classList.toggle('going', on);
    const label = on ? 'Keep sidebar open' : 'Hide sidebar';
    $('tuck').setAttribute('aria-expanded', !on);
    $('tuck').setAttribute('aria-label', label);
    $('tuck').title = label;
    if (on) focusPage(view.panes[view.focus]);
  }
  $('tuck').addEventListener('click', () => tuck(!win.classList.contains('tucked')));
  $('edge').addEventListener('click', () => { tuck(false); $('tuck').focus(); });
  // The pointer is still over the sidebar it just hid; it may bring it back only after moving off it.
  stage.addEventListener('pointermove', () => win.classList.remove('going'));

  $('back').addEventListener('click', () => history.back());
  $('fwd').addEventListener('click', () => history.forward());
  $('reload').addEventListener('click', () => {
    const p = $(view.panes[view.focus]);
    p.scrollTop = 0;
    if (p.again) p.again();
    say(nameOf(p.id) + ' reloaded.');
  });
  side.querySelectorAll('[data-to]').forEach((b) => b.addEventListener('click', () => goSpace(b.dataset.to)));
  $('new').addEventListener('click', () => openLauncher());
  $('menu-tab').addEventListener('click', () => openLauncher());

  function closeMenu() { $('menu').hidden = true; $('add').setAttribute('aria-expanded', 'false'); }
  $('add').addEventListener('click', () => {
    $('menu').hidden = !$('menu').hidden;
    $('add').setAttribute('aria-expanded', !$('menu').hidden);
  });

  // ---- Links, keys and the pointer ----

  let dragged = false;
  document.addEventListener('click', (e) => {
    if (!e.target.closest('#menu, #add')) closeMenu();
    if (dragged) { e.preventDefault(); return; }
    const step = e.target.closest('[data-step]');
    if (step) { steps[step.dataset.step](); return; }
    const beside = e.target.closest('[data-beside]');
    if (beside) { splitWith(beside.dataset.beside); return; }
    const a = e.target.closest('a[href^="#"]');
    if (!a || e.metaKey || e.ctrlKey || e.shiftKey) return;
    e.preventDefault();
    closeMenu();
    const id = a.getAttribute('href').slice(1);
    if (id === 'launcher') openLauncher();
    else if (id === 'split') steps.split();
    else if (e.altKey) splitWith(id);
    else if (a.classList.contains('to-peek')) openPeek(id);
    else go([id], { space: a.closest('.favs, #today') ? view.space : undefined });
  });

  document.addEventListener('keydown', (e) => {
    const t = e.key.toLowerCase() === 't' && !e.altKey && !e.shiftKey && !e.repeat;
    const typing = e.target.closest && e.target.closest('textarea, input:not([type=radio], [type=checkbox])');
    if (t && (e.metaKey || (!e.ctrlKey && !typing))) {
      e.preventDefault();
      if (scrim.hidden) openLauncher();
      else closeLauncher();
    } else if (e.key === 'Escape' && !e.isComposing) {
      if (drag) endDrag();
      else if (!scrim.hidden) closeLauncher();
      else if (!$('menu').hidden) { closeMenu(); $('add').focus(); }
      else if (peeked) closePeek();
    }
  }, true);

  // Dragging a tab to the page's left or right third splits there. The rows are links, whose own drag would carry off a URL.
  let drag = null;
  side.addEventListener('dragstart', (e) => e.preventDefault());
  side.addEventListener('pointerdown', (e) => {
    dragged = false;
    const a = e.target.closest('a.row, a.fav');
    const id = a && a.hash.slice(1);
    if (e.button || e.pointerType === 'touch' || phone.matches || !id || !pane(id)) return;
    drag = { id, x: e.clientX, y: e.clientY };
  });
  document.addEventListener('pointermove', (e) => {
    if (!drag) return;
    if (!drag.ghost) {
      if (Math.hypot(e.clientX - drag.x, e.clientY - drag.y) < 6) return;
      drag.ghost = make('div', { className: 'row carried' }, icon(iconOf(drag.id)), make('span', {}, nameOf(drag.id)));
      drag.mark = make('div', { className: 'drop', hidden: true });
      document.body.append(drag.ghost);
      stage.append(drag.mark);
      document.body.classList.add('dragging');
    }
    drag.ghost.style.transform = `translate(${e.clientX + 8}px, ${e.clientY + 8}px)`;
    const r = stage.getBoundingClientRect();
    const across = (e.clientX - r.left) / r.width;
    const inside = across >= 0 && across <= 1 && e.clientY >= r.top && e.clientY <= r.bottom;
    const lone = view.panes.length === 1 && view.panes[0] === drag.id;
    drag.to = !inside || lone ? '' : across < 1 / 3 ? 'left' : across > 2 / 3 ? 'right' : '';
    drag.mark.hidden = !drag.to;
    drag.mark.className = 'drop ' + drag.to;
  });
  function endDrag() {
    const d = drag;
    drag = null;
    if (!d || !d.ghost) return null;
    d.ghost.remove();
    d.mark.remove();
    document.body.classList.remove('dragging');
    dragged = true;
    return d;
  }
  document.addEventListener('pointerup', () => {
    const d = endDrag();
    if (d && d.to) splitWith(d.id, d.to === 'left');
    // The click that ends a drag comes right after this, before any timer.
    setTimeout(() => { dragged = false; }, 0);
  });
  document.addEventListener('pointercancel', endDrag);

  function resize(to) {
    share = Math.min(63, Math.max(37, to));
    stage.style.setProperty('--share', share);
    sash.setAttribute('aria-valuenow', Math.round(share));
  }
  sash.addEventListener('pointerdown', (e) => {
    sash.setPointerCapture(e.pointerId);
    document.body.classList.add('resizing');
    e.preventDefault();
  });
  sash.addEventListener('pointermove', (e) => {
    if (!sash.hasPointerCapture(e.pointerId)) return;
    const r = stage.getBoundingClientRect();
    resize((e.clientX - r.left - 8) / (r.width - 18) * 100);
  });
  sash.addEventListener('lostpointercapture', () => document.body.classList.remove('resizing'));
  sash.addEventListener('dblclick', () => resize(50));
  sash.addEventListener('keydown', (e) => {
    const step = { ArrowLeft: -4, ArrowRight: 4 }[e.key];
    if (!step) return;
    e.preventDefault();
    resize(share + step);
  });

  // ---- Start ----

  function fromAddress(record) {
    const id = decodeURIComponent(location.hash.slice(1));
    const el = id && $(id);
    const p = el && el.closest('.pane');
    if (id === 'split') go(['notes', 'map'], { space: 'lake', record, quiet: true });
    else go([p && pane(p.id) ? p.id : 'home'], { record, quiet: true });
    if (id === 'launcher') openLauncher();
  }
  addEventListener('popstate', (e) => {
    closeLauncher();
    if (e.state && e.state.panes) {
      place = e.state.at;
      go(e.state.panes, { space: e.state.space, focus: e.state.focus, record: false });
    } else {
      // An address typed by hand, or a link followed without this script: it already made its own history entry.
      place += 1;
      setTop(place);
      fromAddress(false);
    }
  });
  history.scrollRestoration = 'manual';
  const kept = history.state;
  if (kept && kept.panes) {
    place = kept.at;
    go(kept.panes, { space: kept.space, focus: kept.focus, record: false, quiet: true });
  } else {
    setTop(0);
    fromAddress(false);
  }
  // The browser scrolls to a #address's element and focuses it as the page finishes loading; its page opens at the top
  // instead, with the focus on its heading as after any other move.
  addEventListener('load', () => {
    scrollTo(0, 0);
    stage.scrollTop = 0;
    view.panes.forEach((id) => { $(id).scrollTop = 0; });
    if (location.hash && scrim.hidden) focusPage(view.panes[view.focus]);
  });
})();

// Clips play only while on screen. With reduced motion asked for, each shows its first frame and its player controls instead.
(() => {
  const still = matchMedia('(prefers-reduced-motion: reduce)');
  const clips = document.querySelectorAll('.pane:not(.no-js) video.clip');
  const settle = () => clips.forEach((v) => { v.controls = still.matches; if (still.matches) v.pause(); });
  settle();
  still.addEventListener('change', settle);
  const seen = new IntersectionObserver((entries) => entries.forEach(({ target: v, isIntersecting }) => {
    // A browser that refuses to start a muted video keeps its poster.
    if (isIntersecting && !still.matches) v.play().catch(() => {});
    else v.pause();
  }), { threshold: .35 });
  clips.forEach((v) => seen.observe(v));
})();

// Sign up: the email goes to the form's own address, and Leave any time and Undo send it to the leave address, which
// deletes it. The window above sends 'loon:join' each time the page opens, and the form starts over.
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
    el('keep').hidden = el('skip').hidden = mode === 'leave';
    back.hidden = mode === 'join';
  }
  function finish() {
    title.textContent = words[mode].done;
    line.textContent = mode === 'join' ? 'The next Loon goes to ' + email.value + '.' : 'Your email is deleted.';
    form.hidden = el('keep').hidden = el('skip').hidden = back.hidden = true;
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
