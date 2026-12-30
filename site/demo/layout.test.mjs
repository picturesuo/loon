// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The intent is a fixed bug: on a phone, tapping Contact in the small Loon on the home page showed Ask for anything cut
// off on the right, See what people asked for left 'for' alone on its own line and the email box cut its placeholder. It
// builds the real site with the request board and the sign-up form on, as the live site has them, and taps Contact in
// Chrome's and Safari's engines. A second intent is a standing ask from Loon's maker: no text on the home page or the
// requests page is set in all capitals, by its letters or by text-transform; abbreviations written in capitals stay.
//   npm install --no-save --no-package-lock playwright-core@1.64.1
//   npx playwright-core install chromium-headless-shell webkit
//   node --test site/demo/layout.test.mjs

import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { chmodSync, createReadStream, existsSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { extname, join, normalize } from 'node:path';
import { after, before, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { chromium, webkit } from 'playwright-core';

const site = fileURLToPath(new URL('..', import.meta.url));
const scratch = mkdtempSync(join(tmpdir(), 'loon-layout-'));
const out = join(scratch, 'site');
// board.loonbrowser.com does not answer this stand-in for curl, so the board shows Loon's own items.
writeFileSync(join(scratch, 'curl'), '#!/bin/sh\nexit 7\n');
chmodSync(join(scratch, 'curl'), 0o755);
execFileSync('/bin/sh', [join(site, 'build.sh'), out, '--sign-up', '--board', '0x4AAAAAAHGcmI6_nNwC8l-P'], { env: { PATH: `${scratch}:/usr/bin:/bin` }, stdio: 'ignore' });

const TYPES = { '.woff2': 'font/woff2', '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg', '.webp': 'image/webp', '.json': 'application/json' };
const server = createServer((request, response) => {
  let path = decodeURIComponent(new URL(request.url, 'http://x').pathname);
  if (path.endsWith('/')) path += 'index.html';
  const file = normalize(join(out, path));
  if (!file.startsWith(out) || !existsSync(file)) { response.writeHead(404); response.end(); return; }
  response.writeHead(200, { 'content-type': TYPES[extname(file)] || 'application/octet-stream' });
  createReadStream(file).pipe(response);
});
let home;
before(async () => {
  await new Promise((done) => server.listen(0, '127.0.0.1', done));
  home = `http://127.0.0.1:${server.address().port}/`;
});
after(() => { server.close(); rmSync(scratch, { recursive: true, force: true }); });

async function still(page) {
  await page.waitForFunction(() => new Promise((done) => {
    const box = () => JSON.stringify(document.querySelector('.ld-win').getBoundingClientRect());
    const first = box();
    requestAnimationFrame(() => requestAnimationFrame(() => requestAnimationFrame(() => done(first === box()))));
  }), null, { polling: 100 });
}

// What the Contact page shows of itself: the window's page, each part's box, each multi-word link's words by line,
// and the placeholder's width against the room its box has.
function read() {
  const box = (el) => { const r = el.getBoundingClientRect(); return { left: r.left, right: r.right }; };
  const ask = document.getElementById('ask');
  const input = document.getElementById('join-email');
  const look = getComputedStyle(input, '::placeholder');
  const pen = document.createElement('canvas').getContext('2d');
  pen.font = `${look.fontWeight} ${look.fontSize} ${look.fontFamily}`;
  const own = getComputedStyle(input);
  const lines = [...ask.querySelectorAll('.more a')].filter((a) => a.offsetParent && /\s/.test(a.textContent.trim())).map((a) => {
    const rows = new Map();
    for (const node of a.childNodes) {
      for (const word of node.textContent.matchAll(/\S+/g)) {
        const range = document.createRange();
        range.setStart(node, word.index);
        range.setEnd(node, word.index + word[0].length);
        const top = Math.round(range.getBoundingClientRect().top);
        rows.set(top, [...(rows.get(top) || []), word[0]]);
      }
    }
    return [...rows.values()].map((words) => words.join(' '));
  });
  return {
    screen: innerWidth,
    page: box(ask.closest('.ld-page')),
    parts: [ask.querySelector('h2'), ask.querySelector('.line'), ...ask.querySelectorAll('.more a'), document.getElementById('join-form')]
      .filter((el) => el.offsetParent).map((el) => ({ text: el.textContent.trim().slice(0, 30), ...box(el) })),
    lines,
    placeholder: pen.measureText(input.placeholder).width,
    room: input.clientWidth - parseFloat(own.paddingLeft) - parseFloat(own.paddingRight)
  };
}

const PHONES = [{ width: 390, height: 844 }, { width: 320, height: 568 }];
for (const [name, engine] of [['Chrome', chromium], ['Safari', webkit]]) {
  for (const screen of PHONES) {
    test(`${name} at ${screen.width} px: Contact reads whole`, async () => {
      const browser = await engine.launch({ headless: true, args: engine === chromium ? ['--mute-audio'] : [] });
      try {
        const page = await browser.newPage({ viewport: screen });
        await page.goto(home, { waitUntil: 'load' });
        await page.click('.ld-fav[data-open="contact"]');
        await still(page);
        const seen = await page.evaluate(read);
        assert.ok(seen.page.left >= 0 && seen.page.right <= seen.screen, `the page inside the small Loon spans ${seen.page.left}-${seen.page.right} on a ${seen.screen} px screen`);
        for (const part of seen.parts) {
          assert.ok(part.left >= seen.page.left - 0.5 && part.right <= seen.page.right + 0.5, `"${part.text}" spans ${part.left}-${part.right}, outside the page's ${seen.page.left}-${seen.page.right}`);
        }
        for (const rows of seen.lines) {
          for (const row of rows) assert.ok(/\s/.test(row), `a link breaks as ${JSON.stringify(rows)}, leaving "${row}" alone`);
        }
        assert.ok(seen.placeholder <= seen.room, `you@example.com is ${seen.placeholder.toFixed(1)} px wide in a box with ${seen.room} px of room`);
      } finally {
        await browser.close();
      }
    });
  }
}

// Names the pages show in capitals as they are normally written: the licences MPL 2.0 and CC BY-SA 4.0, and PDF in
// the request board's items.
const ABBREVIATIONS = new Set(['MPL', 'CC', 'BY', 'SA', 'PDF']);
for (const name of ['index.html', 'requests.html']) {
  for (const screen of [{ width: 1440, height: 900 }, PHONES[0]]) {
    test(`Chrome at ${screen.width} px: ${name} sets nothing in all capitals`, async () => {
      const browser = await chromium.launch({ headless: true, args: ['--mute-audio'] });
      try {
        const page = await browser.newPage({ viewport: screen });
        await page.goto(home + name, { waitUntil: 'load' });
        const seen = await page.evaluate(() => {
          const shown = [...document.body.querySelectorAll('*')].filter((el) => el.checkVisibility() && [...el.childNodes].some((n) => n.nodeType === 3 && /[a-z]/i.test(n.textContent)));
          return {
            transformed: shown.filter((el) => getComputedStyle(el).textTransform === 'uppercase').map((el) => el.textContent.trim().slice(0, 40)),
            words: document.body.innerText.match(/\b[A-Z]{2,}\b/g) || []
          };
        });
        assert.deepEqual(seen.transformed, [], 'text-transform: uppercase on shown text');
        assert.deepEqual(seen.words.filter((word) => !ABBREVIATIONS.has(word)), [], 'words written in all capitals');
      } finally {
        await browser.close();
      }
    });
  }
}
