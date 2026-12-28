// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The intent is the approved plan for the request board's page: site/build.sh --board writes requests.html as plain
// HTML from site/board.json and the service's public list, with every text escaped, Loon's own items still there
// without votes when the service does not answer, and nothing of the board in the site without the switch. It runs
// the real build over a small fixed list, and over the real site/board.json for what holds whatever it says, with a
// stand-in for curl in place of board.loonbrowser.com.
//   node --test site/board/page.test.mjs

import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, test } from 'node:test';
import { fileURLToPath } from 'node:url';

const site = fileURLToPath(new URL('..', import.meta.url));
const scratch = mkdtempSync(join(tmpdir(), 'loon-board-'));
after(() => rmSync(scratch, { recursive: true, force: true }));
writeFileSync(join(scratch, 'curl'), '#!/bin/sh\n[ -n "$ANSWER" ] || exit 7\ncat "$ANSWER"\n');
chmodSync(join(scratch, 'curl'), 0o755);

// The service's /board.json in the shape worker.js answers, with an item written to break the page.
const SERVICE = {
  items: [
    { id: '9f2c4e1a7b3d5f60', kind: 'feature', title: 'Show a clock in the sidebar', line: 'It would sit under the tabs.', day: '2026-12-27' },
    { id: '4b7e0c2d9a1f3e58', kind: 'bug', title: 'Tabs <img src=x onerror=alert(1)> & "jump"', line: '</p><script>alert(2)</script>', day: '2026-12-28' }
  ],
  votes: { spelling: 5, '9f2c4e1a7b3d5f60': 2 }
};

// The site with site/board.json replaced by this list: 3 open items, 3 fixes of 1 hour, 3 hours and 2 days 12 hours,
// and one built feature.
const LIST = { items: [
  { id: 'spelling', kind: 'feature', title: 'Mark misspelled words as you type', found: '2026-12-25T10:33:52Z' },
  { id: 'copy-https', kind: 'bug', title: 'Copying an address leaves out https://', found: '2026-12-25T12:17:11Z' },
  { id: 'arc-history', kind: 'feature', title: 'Bring over Arc’s page history', found: '2026-12-25T12:17:13Z' },
  { id: 'copy-link', kind: 'bug', title: 'The copy link button did not copy', found: '2026-12-18T20:00:00Z', done: '2026-12-18T21:00:00Z', version: '0.1.1' },
  { id: 'half-loaded', kind: 'bug', title: 'Some pages froze half loaded', found: '2026-12-19T02:00:00Z', done: '2026-12-19T05:00:00Z', version: '0.1.1' },
  { id: 'tab-highlight', kind: 'bug', title: 'The open tab lost its highlight after a click', found: '2026-12-24T09:30:11Z', done: '2026-12-26T21:30:11Z' },
  { id: 'share-boost', kind: 'feature', title: 'Share a Boost as a file', found: '2026-12-18T14:20:38Z', done: '2026-12-23T00:42:04Z', version: '0.1.1' }
] };
const fixed = join(scratch, 'site');
mkdirSync(fixed);
for (const name of readdirSync(site)) if (name !== 'board.json') symlinkSync(join(site, name), join(fixed, name));
writeFileSync(join(fixed, 'board.json'), JSON.stringify(LIST));

function build(flags, answer, from = fixed) {
  const out = mkdtempSync(join(scratch, 'out-'));
  let env = { PATH: `${scratch}:/usr/bin:/bin` };
  if (answer !== undefined) {
    writeFileSync(join(out, '..', 'answer.json'), answer);
    env = { ...env, ANSWER: join(out, '..', 'answer.json') };
  }
  execFileSync('/bin/sh', [join(from, 'build.sh'), out, ...flags], { env, stdio: 'ignore' });
  return out;
}
const page = (out) => readFileSync(join(out, 'requests.html'), 'utf8');
const count = (html, pattern) => (html.match(pattern) ?? []).length;
const shown = (html) => html.replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' ');

test('without --board the site has no board, no button and no list', () => {
  const out = build([]);
  for (const name of ['requests.html', 'board.js', 'board.json']) assert.equal(existsSync(join(out, name)), false, name);
  assert.match(readFileSync(join(out, 'index.html'), 'utf8'), /data-when="board" hidden href="requests.html"/);
});

test('with the service answering, the board shows every item, its votes and the fix times', () => {
  const out = build(['--board', '1x00000000000000000000AA'], JSON.stringify(SERVICE));
  const html = page(out);
  assert.match(readFileSync(join(out, 'index.html'), 'utf8'), /data-when="board" href="requests.html"/);
  assert.deepEqual(JSON.parse(readFileSync(join(out, 'board.json'), 'utf8')), LIST);
  // 3 open items of Loon's and the two emailed ones; 3 fixes and 1 feature done.
  assert.match(html, /Open <span>5<\/span>/);
  assert.match(html, /Done <span>4<\/span>/);
  assert.equal(count(html, /<span>Fixed in /g), 3);
  assert.equal(count(html, /<span>Built in /g), 1);
  assert.match(shown(html), /3 hours Half of our 3 bug fixes took less than this\. The longest took 2 days 12 hours\./);
  assert.match(html, /<span>Fixed in 2 days 12 hours<\/span><span class="q">Comes with the next Loon<\/span>/);
  assert.match(html, /<span>Fixed in 1 hour<\/span><span class="q">Out in Loon 0\.1\.1<\/span>/);
  assert.match(html, /data-item="spelling"[^]*?<b title="Votes">5<\/b>/);
  assert.match(html, /<h3>Show a clock in the sidebar<\/h3><p>It would sit under the tabs\.<\/p>[^]*?From an email<\/span>/);
  assert.match(html, /id="board" data-key="1x00000000000000000000AA"/);
  assert.doesNotMatch(html, /Nobody has written in yet/);
  // The most voted comes first.
  assert.ok(html.indexOf('id="spelling"') < html.indexOf('id="9f2c4e1a7b3d5f60"'));
});

test('every line of the real site/board.json shows, in the list its done time calls for', () => {
  const real = JSON.parse(readFileSync(join(site, 'board.json'), 'utf8')).items;
  const html = page(build(['--board', '1x00000000000000000000AA'], JSON.stringify(SERVICE), site));
  const [open, done] = html.split('<div class="list" id="done">');
  for (const item of real) assert.match(item.done ? done : open, new RegExp(`id="${item.id}"`), item.id);
  assert.match(html, new RegExp(`Open <span>${real.filter((item) => !item.done).length + SERVICE.items.length}</span>`));
  assert.match(html, new RegExp(`Done <span>${real.filter((item) => item.done).length}</span>`));
});

test('a stranger’s words are text on the page, never markup', () => {
  const html = page(build(['--board', '1x00000000000000000000AA'], JSON.stringify(SERVICE)));
  assert.equal(count(html, /<script/g), 1); // board.js
  assert.equal(count(html, /<img /g), 2); // the two loon icons
  assert.match(html, /<h3>Tabs &lt;img src=x onerror=alert\(1\)&gt; &amp; &quot;jump&quot;<\/h3><p>&lt;\/p&gt;&lt;script&gt;alert\(2\)&lt;\/script&gt;<\/p>/);
  assert.match(html, /From an email, not confirmed yet/);
});

test('an item or vote in another shape is left out', () => {
  const html = page(build(['--board', '1x00000000000000000000AA'], JSON.stringify({
    items: [...SERVICE.items, { id: 'Not An Id', kind: 'bug', title: 'Left out one', day: '2026-12-28' }, { id: 'aa', kind: 'spam', title: 'Left out two', day: '2026-12-28' }],
    votes: { spelling: '<b>9</b>' }
  })));
  assert.doesNotMatch(html, /Left out/);
  assert.match(html, /data-item="spelling"[^]*?<b title="Votes">0<\/b>/);
});

test('with no answer, or a broken one, Loon’s own items show without votes', () => {
  for (const answer of [undefined, '<html>Bad gateway</html>', '{"items": "none"}']) {
    const html = page(build(['--board', '1x00000000000000000000AA'], answer));
    assert.match(html, /Open <span>3<\/span>/);
    assert.match(html, /Done <span>4<\/span>/);
    assert.equal(count(html, /class="vote"/g), 0);
    assert.doesNotMatch(html, /Nobody has written in yet|From an email/);
  }
});

test('on the first day, with nobody writing in yet, the board says so', () => {
  const html = page(build(['--board', '1x00000000000000000000AA'], JSON.stringify({ items: [], votes: {} })));
  assert.match(html, /Nobody has written in yet\. We found these ourselves\./);
  assert.equal(count(html, /class="vote"/g), 3);
});

test('a missing site key, or one that could break the page, is refused', () => {
  for (const flags of [['--board', '"><script>'], ['--board'], ['--board', '--christmas'], ['--board', 'key']]) {
    assert.throws(() => build(flags), undefined, flags.join(' '));
  }
});
