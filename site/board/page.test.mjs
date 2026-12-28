// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The intent is the approved plan for the request board's page: site/build.sh --board writes requests.html as plain
// HTML from site/board.json and the service's public list, with every text escaped, Loon's own items still there
// without votes when the service does not answer, and nothing of the board in the site without the switch. It runs
// the real build over the real site/board.json, with a stand-in for curl in place of board.loonbrowser.com.
//   node --test site/board/page.test.mjs

import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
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

function build(flags, answer) {
  const out = mkdtempSync(join(scratch, 'out-'));
  let env = { PATH: `${scratch}:/usr/bin:/bin` };
  if (answer !== undefined) {
    writeFileSync(join(out, '..', 'answer.json'), answer);
    env = { ...env, ANSWER: join(out, '..', 'answer.json') };
  }
  execFileSync('/bin/sh', [join(site, 'build.sh'), out, ...flags], { env, stdio: 'ignore' });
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
  assert.deepEqual(JSON.parse(readFileSync(join(out, 'board.json'), 'utf8')), JSON.parse(readFileSync(join(site, 'board.json'), 'utf8')));
  // The plan's real items: 10 open, 30 fixes and 6 features done, and the two emailed items.
  assert.match(html, /Open <span>12<\/span>/);
  assert.match(html, /Done <span>36<\/span>/);
  assert.equal(count(html, /<span>Fixed in /g), 30);
  assert.equal(count(html, /<span>Built in /g), 6);
  // From the pull requests' merge times: the middle of 30 fixes is 9 hours 40 minutes and the longest 2 days 12 hours.
  assert.match(shown(html), /10 hours Half of our 30 bug fixes took less than this\. The longest took 2 days 12 hours\./);
  assert.match(html, /data-item="spelling"[^]*?<b title="Votes">5<\/b>/);
  assert.match(html, /<h3>Show a clock in the sidebar<\/h3><p>It would sit under the tabs\.<\/p>[^]*?From an email<\/span>/);
  assert.match(html, /id="board" data-key="1x00000000000000000000AA"/);
  assert.doesNotMatch(html, /Nobody has written in yet/);
  // The most voted comes first.
  assert.ok(html.indexOf('id="spelling"') < html.indexOf('id="9f2c4e1a7b3d5f60"'));
});

test('a stranger’s words are text on the page, never markup', () => {
  const html = page(build(['--board', 'key'], JSON.stringify(SERVICE)));
  assert.equal(count(html, /<script/g), 1); // board.js
  assert.equal(count(html, /<img /g), 2); // the two loon icons
  assert.match(html, /<h3>Tabs &lt;img src=x onerror=alert\(1\)&gt; &amp; &quot;jump&quot;<\/h3><p>&lt;\/p&gt;&lt;script&gt;alert\(2\)&lt;\/script&gt;<\/p>/);
  assert.match(html, /From an email, not confirmed yet/);
});

test('an item or vote in another shape is left out', () => {
  const html = page(build(['--board', 'key'], JSON.stringify({
    items: [...SERVICE.items, { id: 'Not An Id', kind: 'bug', title: 'Left out one', day: '2026-12-28' }, { id: 'aa', kind: 'spam', title: 'Left out two', day: '2026-12-28' }],
    votes: { spelling: '<b>9</b>' }
  })));
  assert.doesNotMatch(html, /Left out/);
  assert.match(html, /data-item="spelling"[^]*?<b title="Votes">0<\/b>/);
});

test('with no answer, or a broken one, Loon’s own items show without votes', () => {
  for (const answer of [undefined, '<html>Bad gateway</html>', '{"items": "none"}']) {
    const html = page(build(['--board', 'key'], answer));
    assert.match(html, /Open <span>10<\/span>/);
    assert.match(html, /Done <span>36<\/span>/);
    assert.equal(count(html, /class="vote"/g), 0);
    assert.doesNotMatch(html, /Nobody has written in yet|From an email/);
  }
});

test('on the first day, with nobody writing in yet, the board says so', () => {
  const html = page(build(['--board', 'key'], JSON.stringify({ items: [], votes: {} })));
  assert.match(html, /Nobody has written in yet\. We found these ourselves\./);
  assert.equal(count(html, /class="vote"/g), 10);
});

test('a site key that could break the page is refused', () => {
  assert.throws(() => build(['--board', '"><script>']));
});
