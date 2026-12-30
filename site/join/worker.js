// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The service behind the site's Sign up tab, a Cloudflare Worker at join.loonbrowser.com. POST /join adds an email
// to the list and POST /leave deletes it. Buttondown sends the release emails, and posts to /left when someone leaves
// through an email's link. Leaving either way deletes the email here and at Buttondown. docs/privacy.md promises that
// the list keeps only the email, so nothing here logs a request or stores anything else about it.
//
// It also keeps Loon's numbers. POST /seen, sent by each page of the site once per view, adds 1 to a count for the day,
// the page and the host of the site that linked to it, and keeps nothing else about the visit. The cron trigger saves
// GitHub's download counts of each release's files. GET /numbers shows both to the Loon maker's daily review, which
// sends NUMBERS_KEY; never the sign-up count.

const SITE = 'https://loonbrowser.com';
const JOINS_PER_DAY = 1000;
const SUBSCRIBERS = 'https://api.buttondown.com/v1/subscribers/';
// Before 2024-09-30 a DELETE only unsubscribes. Without this header the version picked for the API key decides.
const BUTTONDOWN_VERSION = '2026-11-10';

// The Workers Free plan allows 100,000 D1 rows written a day, and running out stops sign-ups too. A view writes 2 rows
// (its count and the day's tally), so views stop counting at 80,000 rows, leaving room for 1,000 sign-ups at 2 rows
// each and the download saves. The plan's 100,000 requests a day are the whole account's, and every view uses one
// even past this cap: past them sign-ups, leaving, Buttondown's /left messages and the request board fail until
// midnight UTC.
const VIEWS_PER_DAY = 40000;
// Distinct (page, referring host) counts a day. More fold into one '*' count, so posts naming made-up hosts can add
// only this many rows a day, and GET /numbers reads at most this many a day.
const COUNTS_PER_DAY = 200;
const RELEASES = 'https://api.github.com/repos/picturesuo/loon/releases';
// The files docs/release.md has each release attach: the disk image (new installs), the ZIP Loon updates itself from,
// and the feed every running Loon reads once a day.
const FILES = [['dmg', /^Loon-[\d.]+-\d+\.dmg$/], ['zip', /^Loon-[\d.]+-\d+\.zip$/], ['appcast', /^appcast\.xml$/]];
const PAGE = /^\/[a-z0-9._\/-]{0,100}$/i;
const HOST = /^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/i;

// What the HTML standard lets an email field hold, with a dot in the domain. It allows no comma, quote or angle
// bracket, so an address cannot add a column or a row to the file list.sh prints.
const EMAIL = /^[a-z0-9.!#$%&'*+/=?^_`{|}~-]+@(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9][a-z0-9-]{0,61}[a-z0-9]$/i;

export default {
  async fetch(request, env) {
    const { pathname } = new URL(request.url);
    if (pathname === '/left') return left(request, env);
    if (pathname === '/numbers') return numbers(request, env);
    if (pathname === '/seen') return seen(request, env);
    const act = { '/join': join, '/leave': leave }[pathname];
    if (!act) return answer(404, 'There is nothing here.');
    if (request.method !== 'POST') return answer(405, 'Use the form on the Sign up tab.', { Allow: 'POST' });
    if (request.headers.get('Origin') !== SITE) return answer(403, 'Use the form on the Sign up tab.');
    const form = await request.formData().catch(() => new FormData());
    const email = form.get('email');
    if (form.get('website') || typeof email !== 'string' || email.length > 254 || !EMAIL.test(email)) {
      return answer(400, 'That email doesn’t look right.');
    }
    try {
      return await act(env, email);
    } catch {
      return answer(503, 'That didn’t work. Try again.');
    }
  },

  async scheduled(controller, env) {
    await saveDownloads(env, day(controller.scheduledTime));
  }
};

// The UTC day, as SQLite's date() writes it.
const day = (time = Date.now()) => new Date(time).toISOString().slice(0, 10);

async function seen(request, env) {
  if (request.method !== 'POST') return new Response(null, { status: 405, headers: { Allow: 'POST' } });
  if (request.headers.get('Origin') !== SITE) return new Response(null, { status: 403 });
  const form = await request.formData().catch(() => new FormData());
  const page = form.get('page'), from = form.get('from') ?? '';
  if (typeof page !== 'string' || !PAGE.test(page) || typeof from !== 'string' || (from && !HOST.test(from))) {
    return new Response(null, { status: 400 });
  }
  try {
    await count(env.DB, day(), page.replace(/\/index\.html$/, '/'), from.toLowerCase());
  } catch {
    return new Response(null, { status: 503 });
  }
  return new Response(null, { status: 204, headers: { 'Access-Control-Allow-Origin': SITE, 'Cache-Control': 'no-store' } });
}

// One batch is one transaction. The tally starts the day over, the view adds 1 to its count while the day has room,
// and the tally takes the view and, when it made a new count, that count. `fits` is worked out alike in both
// statements: the tally has not changed between them, and a count the first made now exists.
async function count(db, today, page, from) {
  const fits = 'EXISTS (SELECT 1 FROM visits WHERE day = ?1 AND page = ?2 AND referrer = ?3) OR counts < ?5';
  await db.batch([
    // `<`, not `<>`: a view worked out just before midnight and written after the new day's first must not take the
    // tally back a day, which would start the new day's caps over.
    db.prepare('UPDATE tally SET day = ?1, views = 0, counts = 0 WHERE day < ?1').bind(today),
    db.prepare(`INSERT INTO visits (day, page, referrer, views)
      SELECT ?1, CASE WHEN fits THEN ?2 ELSE '*' END, CASE WHEN fits THEN ?3 ELSE '*' END, 1
      FROM (SELECT ${fits} AS fits FROM tally WHERE views < ?4)
      WHERE true ON CONFLICT DO UPDATE SET views = views + 1`).bind(today, page, from, VIEWS_PER_DAY, COUNTS_PER_DAY),
    db.prepare(`UPDATE tally SET views = views + 1, counts = counts + (
      SELECT views = 1 FROM visits WHERE day = ?1
        AND page = CASE WHEN ${fits} THEN ?2 ELSE '*' END AND referrer = CASE WHEN ${fits} THEN ?3 ELSE '*' END
      ) WHERE views < ?4`).bind(today, page, from, VIEWS_PER_DAY, COUNTS_PER_DAY)
  ]);
}

// GitHub keeps one running total per file. Saving it each day turns it into numbers a day can be compared by. The cron
// runs it four times a day and each run overwrites the day's rows, so a refused read leaves the day's last good one.
async function saveDownloads(env, today) {
  const rows = [];
  for (let page = 1; page <= 10; page++) {
    const response = await fetch(`${RELEASES}?per_page=100&page=${page}`, {
      headers: { Accept: 'application/vnd.github+json', 'User-Agent': 'loon-join', 'X-GitHub-Api-Version': '2022-11-28' }
    });
    if (!response.ok) throw new Error(`GitHub answered ${response.status}`);
    const releases = await response.json();
    for (const { tag_name, assets } of releases) {
      for (const [file, name] of FILES) {
        const asset = assets.find((one) => name.test(one.name));
        if (asset) rows.push([today, tag_name, file, asset.download_count]);
      }
    }
    if (releases.length < 100) break;
  }
  const save = env.DB.prepare('INSERT INTO downloads (day, tag, file, count) VALUES (?1, ?2, ?3, ?4) ON CONFLICT DO UPDATE SET count = excluded.count');
  if (rows.length) await env.DB.batch(rows.map((row) => save.bind(...row)));
}

// The last 7 UTC days, only to a request carrying `Authorization: Bearer NUMBERS_KEY`, so strangers read nothing and
// use none of the plan's rows read, which sign-ups need too.
async function numbers(request, env) {
  if (request.method !== 'GET') return new Response(null, { status: 405, headers: { Allow: 'GET' } });
  if (!await matches(request.headers.get('Authorization'), env.NUMBERS_KEY)) return new Response(null, { status: 403 });
  const since = day(Date.now() - 6 * 86400000);
  try {
    const [visits, downloads] = await env.DB.batch([
      env.DB.prepare('SELECT day, page, referrer AS "from", views FROM visits WHERE day >= ?1 ORDER BY day, page, views DESC, referrer').bind(since),
      env.DB.prepare('SELECT day, tag AS release, file, count FROM downloads WHERE day >= ?1 ORDER BY day, tag, file').bind(since)
    ]);
    return Response.json({ since, visits: visits.results, downloads: downloads.results }, {
      headers: { 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' }
    });
  } catch {
    return new Response(null, { status: 503 });
  }
}

async function join({ DB: db }, email) {
  // One batch is one transaction, so posts that arrive together cannot pass the cap. A full day turns everyone away
  // alike, and every sign-up counts, new or not: either difference would tell a stranger which emails are listed.
  const full = "SELECT 1 FROM today WHERE day = date('now') AND joins >= ?1";
  const [cap] = await db.batch([
    db.prepare(full).bind(JOINS_PER_DAY),
    db.prepare(`INSERT INTO people (email) SELECT ?2 WHERE NOT EXISTS (${full}) ON CONFLICT DO NOTHING`).bind(JOINS_PER_DAY, email),
    db.prepare("UPDATE today SET joins = CASE day WHEN date('now') THEN joins + 1 ELSE 1 END, day = date('now')")
  ]);
  return cap.results.length ? answer(503, 'Couldn’t sign you up. Try again tomorrow.') : answer(200, 'You’re on the list.');
}

async function leave(env, email) {
  await forget(env, email);
  return answer(200, 'You’re off the list. Your email is deleted.');
}

// Buttondown's message when someone leaves through an email's link. It names them only by Buttondown's id, so the
// email is read from Buttondown. Any answer but a success makes Buttondown send the message again.
async function left(request, env) {
  if (request.method !== 'POST') return new Response(null, { status: 405, headers: { Allow: 'POST' } });
  const body = await request.arrayBuffer();
  if (!await signed(body, request.headers.get('X-Buttondown-Signature'), env.BUTTONDOWN_SIGNING_KEY)) {
    return new Response(null, { status: 403 });
  }
  try {
    const { event_type, data } = JSON.parse(new TextDecoder().decode(body));
    if (event_type !== 'subscriber.unsubscribed') return new Response(null, { status: 204 });
    const found = await buttondown(env, 'GET', data.subscriber);
    // None there: an earlier copy of this message, or the site's Leave any time, already deleted them.
    if (found) await forget(env, (await found.json()).email_address, data.subscriber);
    return new Response(null, { status: 204 });
  } catch {
    return new Response(null, { status: 503 });
  }
}

// Buttondown last: a repeated /left message reads the email there, so with that record gone it could not finish here.
// Buttondown logs the path of each request, so an id, where there is one, keeps the email out of that log.
async function forget(env, email, id = email) {
  await env.DB.prepare('DELETE FROM people WHERE email = ?1').bind(email).run();
  await buttondown(env, 'DELETE', id);
}

// One subscriber, by id or email, or null when Buttondown has none.
async function buttondown(env, method, who) {
  const response = await fetch(SUBSCRIBERS + encodeURIComponent(who), {
    method,
    headers: { Authorization: `Token ${env.BUTTONDOWN_API_KEY}`, 'X-API-Version': BUTTONDOWN_VERSION }
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`Buttondown answered ${response.status}`);
  return response;
}

// Compares SHA-256 digests, so how long the comparison takes tells nothing about the key.
async function matches(header, key) {
  if (!key || !header) return false;
  const digest = async (text) => {
    const bytes = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text)));
    return btoa(String.fromCharCode(...bytes));
  };
  return await digest(header) === await digest(`Bearer ${key}`);
}

async function signed(body, header, key) {
  const hex = /^sha256=([0-9a-f]{64})$/.exec(header ?? '')?.[1];
  if (!hex || !key) return false;
  const hmac = { name: 'HMAC', hash: 'SHA-256' };
  const secret = await crypto.subtle.importKey('raw', new TextEncoder().encode(key), hmac, false, ['verify']);
  return crypto.subtle.verify(hmac, secret, Uint8Array.from(hex.match(/../g), (byte) => parseInt(byte, 16)), body);
}

// The page's script reads only the status. The words are for a browser without JavaScript, which shows this answer.
function answer(status, words, headers = {}) {
  const page = `<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Loon</title>
<style>
  :root { color-scheme: light dark; }
  body { margin: 20vh auto 0; padding: 0 24px; max-width: 32rem; text-align: center; font: 1.1rem/1.5 ui-rounded, system-ui, sans-serif; }
  h1 { font-size: 1.7rem; line-height: 1.25; }
</style>
<h1>${words}</h1>
<p><a href="${SITE}/#join">Back to Loon</a></p>
</html>
`;
  return new Response(page, {
    status,
    headers: {
      'Content-Type': 'text/html; charset=utf-8',
      'Access-Control-Allow-Origin': SITE,
      'Cache-Control': 'no-store',
      'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'",
      'X-Content-Type-Options': 'nosniff',
      ...headers
    }
  });
}
