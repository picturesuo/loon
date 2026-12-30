// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The intent is an asked change: search engines and AI answers took loonbrowser.com for other things called Loon or
// Lun, so the home page and the Arc backup guide say what Loon is to a machine - a schema.org SoftwareApplication entry,
// Open Graph and Twitter tags - and the site has sitemap.xml, robots.txt and an IndexNow key. It runs the real build
// with the request board on, as the live site has it, and fails when a page lacks one of them.
//   node --test site/search.test.mjs

import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { chmodSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, test } from 'node:test';
import { fileURLToPath } from 'node:url';

const site = fileURLToPath(new URL('.', import.meta.url));
const scratch = mkdtempSync(join(tmpdir(), 'loon-search-'));
after(() => rmSync(scratch, { recursive: true, force: true }));
const out = join(scratch, 'site');
// board.loonbrowser.com does not answer this stand-in for curl, so the board shows Loon's own items.
writeFileSync(join(scratch, 'curl'), '#!/bin/sh\nexit 7\n');
chmodSync(join(scratch, 'curl'), 0o755);
execFileSync('/bin/sh', [join(site, 'build.sh'), out, '--sign-up', '--board', '0x4AAAAAAHGcmI6_nNwC8l-P'], { env: { PATH: `${scratch}:/usr/bin:/bin` }, stdio: 'ignore' });

const read = (name) => readFileSync(join(out, name), 'utf8');
const meta = (html, key) => html.match(new RegExp(`<meta (?:property|name)="${key}" content="([^"]*)">`))?.[1];

for (const [name, address] of [['index.html', 'https://loonbrowser.com/'], ['arc-backup.html', 'https://loonbrowser.com/arc-backup.html']]) {
  test(`${name} tells search engines what Loon is`, () => {
    const html = read(name);
    assert.match(html, new RegExp(`<link rel="canonical" href="${address}">`));
    assert.ok(meta(html, 'og:title'), 'og:title');
    assert.ok(meta(html, 'og:description'), 'og:description');
    assert.equal(meta(html, 'og:url'), address);
    assert.equal(meta(html, 'twitter:card'), 'summary');
    const entries = [...html.matchAll(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/g)];
    assert.equal(entries.length, 1, 'one JSON-LD entry');
    const app = JSON.parse(entries[0][1]);
    assert.equal(app['@type'], 'SoftwareApplication');
    assert.equal(app.name, 'Loon');
    assert.equal(app.url, 'https://loonbrowser.com/');
    assert.equal(app.operatingSystem, 'macOS');
    assert.deepEqual(app.offers, { '@type': 'Offer', price: '0', priceCurrency: 'USD' });
    assert.deepEqual(app.sameAs, ['https://github.com/picturesuo/loon', 'https://x.com/loonbrowser', 'https://bsky.app/profile/loonbrowser.bsky.social']);
    assert.doesNotMatch(html, /<!-- software -->/);
  });
}

test('sitemap.xml lists every page by its canonical address', () => {
  const listed = [...read('sitemap.xml').matchAll(/<loc>([^<]*)<\/loc>/g)].map((m) => m[1]).sort();
  assert.deepEqual(listed, ['https://loonbrowser.com/', 'https://loonbrowser.com/arc-backup.html', 'https://loonbrowser.com/requests.html']);
});

test('robots.txt allows every crawler and names the sitemap', () => {
  assert.equal(read('robots.txt'), 'User-agent: *\nAllow: /\n\nSitemap: https://loonbrowser.com/sitemap.xml\n');
});

test('the IndexNow key file holds its own name', () => {
  const keys = readdirSync(out).filter((name) => /^[0-9a-f]{32}\.txt$/.test(name));
  assert.equal(keys.length, 1);
  assert.equal(read(keys[0]), keys[0].slice(0, -4));
});
