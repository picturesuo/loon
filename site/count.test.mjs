// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The intent is an asked change: count loonbrowser.com's visitors without cookies or an analytics service. Every page
// the real build publishes loads count.js, the build publishes it, and count.js sends only the page's path and the
// linking site's host (docs/privacy.md, The website), and only from loonbrowser.com itself.
//   node --test site/count.test.mjs

import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { chmodSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';

const site = fileURLToPath(new URL('.', import.meta.url));
const scratch = mkdtempSync(join(tmpdir(), 'loon-count-'));
after(() => rmSync(scratch, { recursive: true, force: true }));
const out = join(scratch, 'site');
// board.loonbrowser.com does not answer this stand-in for curl, so the board shows Loon's own items.
writeFileSync(join(scratch, 'curl'), '#!/bin/sh\nexit 7\n');
chmodSync(join(scratch, 'curl'), 0o755);
execFileSync('/bin/sh', [join(site, 'build.sh'), out, '--sign-up', '--board', '0x4AAAAAAHGcmI6_nNwC8l-P'], { env: { PATH: `${scratch}:/usr/bin:/bin` }, stdio: 'ignore' });

test('every published page loads count.js, and the build publishes it', () => {
  const pages = readdirSync(out).filter((name) => name.endsWith('.html')).sort();
  assert.deepEqual(pages, ['arc-backup.html', 'index.html', 'requests.html']);
  for (const name of pages) assert.match(readFileSync(join(out, name), 'utf8'), /<script src="count\.js"><\/script>/, name);
  assert.equal(readFileSync(join(out, 'count.js'), 'utf8'), readFileSync(join(site, 'count.js'), 'utf8'));
});

function run(href, referrer) {
  const sent = [];
  const url = new URL(href);
  runInNewContext(readFileSync(join(site, 'count.js'), 'utf8'), {
    location: { hostname: url.hostname, pathname: url.pathname, href },
    document: { referrer, cookie: '' },
    URL, URLSearchParams,
    fetch: (address, options) => { sent.push({ address, options }); return Promise.resolve(); }
  });
  return sent;
}

test('a view on loonbrowser.com sends only the path and the linking host, with no credentials', () => {
  const sent = run('https://loonbrowser.com/arc-backup.html?ref=x#move', 'https://news.ycombinator.com/item?id=42');
  assert.equal(sent.length, 1);
  assert.equal(sent[0].address, 'https://join.loonbrowser.com/seen');
  assert.equal(sent[0].options.method, 'POST');
  assert.equal(sent[0].options.credentials, 'omit');
  assert.deepEqual([...sent[0].options.body], [['page', '/arc-backup.html'], ['from', 'news.ycombinator.com']]);
  assert.deepEqual([...run('https://loonbrowser.com/', '')[0].options.body], [['page', '/'], ['from', '']]);
});

test('a copy on any other address sends nothing', () => {
  for (const href of ['http://localhost:8000/', 'https://loonbrowser.github.io/', 'https://www.loonbrowser.com/', 'file:///site/index.html']) {
    assert.deepEqual(run(href, ''), [], href);
  }
});
