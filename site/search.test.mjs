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

const pages = readdirSync(out).filter((name) => name.endsWith('.html'));

// Also asked: a shared link to any page shows the picture picked for it, site/share.jpg, large.
for (const name of pages) {
  test(`${name} shows the share picture when its link is shared`, () => {
    const html = read(name);
    const canonical = html.match(/<link rel="canonical" href="([^"]*)">/)?.[1];
    assert.ok(canonical, 'canonical link');
    assert.ok(meta(html, 'og:title'), 'og:title');
    assert.ok(meta(html, 'og:description'), 'og:description');
    assert.ok(meta(html, 'og:type'), 'og:type');
    assert.equal(meta(html, 'og:url'), canonical);
    assert.equal(meta(html, 'og:image'), 'https://loonbrowser.com/share.jpg');
    assert.equal(meta(html, 'og:image:width'), '1200');
    assert.equal(meta(html, 'og:image:height'), '630');
    assert.ok(meta(html, 'og:image:alt'), 'og:image:alt');
    assert.equal(meta(html, 'twitter:card'), 'summary_large_image');
    assert.ok(meta(html, 'twitter:image:alt'), 'twitter:image:alt');
  });
}

// A JPEG's size is in its start-of-frame segment (SOF0 to SOF15, less DHT, JPG and DAC): height, then width.
function jpegSize(bytes) {
  assert.equal(bytes.readUInt16BE(0), 0xffd8, 'a JPEG');
  for (let at = 2; at + 9 < bytes.length; at += 2 + bytes.readUInt16BE(at + 2)) {
    assert.equal(bytes[at], 0xff, 'a JPEG segment');
    const marker = bytes[at + 1];
    if (marker >= 0xc0 && marker <= 0xcf && ![0xc4, 0xc8, 0xcc].includes(marker)) {
      return { width: bytes.readUInt16BE(at + 7), height: bytes.readUInt16BE(at + 5) };
    }
  }
  assert.fail('no frame header');
}

test('share.jpg is in the build at 1200 by 630', () => {
  assert.deepEqual(jpegSize(readFileSync(join(out, 'share.jpg'))), { width: 1200, height: 630 });
});

for (const [name, address] of [['index.html', 'https://loonbrowser.com/'], ['arc-backup.html', 'https://loonbrowser.com/arc-backup.html']]) {
  test(`${name} tells search engines what Loon is`, () => {
    const html = read(name);
    assert.match(html, new RegExp(`<link rel="canonical" href="${address}">`));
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
