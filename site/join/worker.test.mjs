// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The intent is the approved plan for the sign-up list: it keeps only the email, never tells whether an email is
// there, answers only the site's own form and takes a limited number of new emails a day. Leaving, on the site or
// through a release email's link, deletes the email here and at Buttondown, as docs/privacy.md promises. The
// list script prints a file Buttondown can import.
//   node --test site/join/worker.test.mjs

import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHmac } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { afterEach, beforeEach, test } from 'node:test';
import worker from './worker.js';

let sql, env, buttondown;
const realFetch = globalThis.fetch;

// D1 is SQLite behind a small API. This gives the Worker the parts of that API it calls, over a real SQLite with the
// real schema.
beforeEach(() => {
  sql = new DatabaseSync(':memory:');
  sql.exec(readFileSync(new URL('schema.sql', import.meta.url), 'utf8'));
  const statement = (text, values = []) => ({
    bind: (...next) => statement(text, next),
    run: async () => ({ results: sql.prepare(text).all(...values) })
  });
  env = {
    DB: { prepare: (text) => statement(text), batch: (list) => Promise.all(list.map((one) => one.run())) },
    BUTTONDOWN_API_KEY: 'test-api-key',
    BUTTONDOWN_SIGNING_KEY: 'test-signing-key',
    NUMBERS_KEY: 'test-numbers-key'
  };
  buttondown = new Buttondown();
  globalThis.fetch = (url, options) => buttondown.fetch(url, options);
});
afterEach(() => { globalThis.fetch = realFetch; });

// Buttondown's subscribers as its API reference describes them (docs.buttondown.com, December 26, 2026): one is read
// or deleted by id or email, and someone who leaves stays as unsubscribed until deleted. A DELETE deletes for good only
// from API version 2024-09-30 on. Without a version in the request the key's own counts, here the oldest there is.
// That a lookup ignores letter case is assumed: the reference does not say.
class Buttondown {
  subscribers = new Map();
  log = [];
  ids = 0;
  down = false;

  add(email) {
    const has = [...this.subscribers.values()].some((one) => one.email_address.toLowerCase() === email.toLowerCase());
    if (!has) this.subscribers.set(`sub_${++this.ids}`, { email_address: email, type: 'regular' });
  }

  // Someone presses the link in an email. Returns the message Buttondown then posts.
  unsubscribe(email) {
    const [id, one] = [...this.subscribers].find(([, each]) => each.email_address === email);
    one.type = 'unsubscribed';
    return JSON.stringify({ event_type: 'subscriber.unsubscribed', data: { newsletter: 'news_1', subscriber: id } });
  }

  async fetch(url, { method, headers }) {
    this.log.push(decodeURIComponent(url));
    if (this.down) return new Response(null, { status: 503 });
    if (headers.Authorization !== 'Token test-api-key') return new Response(null, { status: 401 });
    const who = decodeURIComponent(/^https:\/\/api\.buttondown\.com\/v1\/subscribers\/([^/]+)$/.exec(url)[1]);
    const found = [...this.subscribers].find(([id, one]) => id === who || one.email_address.toLowerCase() === who.toLowerCase());
    if (!found) return new Response(null, { status: 404 });
    if (method === 'GET') return Response.json({ id: found[0], ...found[1] });
    if ((headers['X-API-Version'] ?? '2024-07-01') >= '2024-09-30') this.subscribers.delete(found[0]);
    else found[1].type = 'unsubscribed';
    return new Response(null, { status: 204 });
  }

  emails = () => [...this.subscribers.values()].map((one) => one.email_address).sort();
}

const signature = (body, key = 'test-signing-key') => 'sha256=' + createHmac('sha256', key).update(body).digest('hex');

async function deliver(body, header = signature(body)) {
  const headers = header ? { 'X-Buttondown-Signature': header } : {};
  return (await worker.fetch(new Request('https://join.loonbrowser.com/left', { method: 'POST', headers, body }), env)).status;
}

const people = () => sql.prepare('SELECT * FROM people ORDER BY email').all().map((row) => ({ ...row }));

async function post(path, fields, { origin = 'https://loonbrowser.com', method = 'POST' } = {}) {
  const answer = await worker.fetch(new Request('https://join.loonbrowser.com' + path, {
    method,
    headers: origin ? { Origin: origin } : {},
    body: method === 'POST' ? new URLSearchParams(fields) : undefined
  }), env);
  return { status: answer.status, headers: [...answer.headers], body: await answer.text() };
}

test('joining keeps the email and nothing else, and leaving deletes it', async () => {
  const joined = await post('/join', { email: 'ada@example.com', website: '' });
  assert.equal(joined.status, 200);
  assert.ok(joined.headers.some(([name, value]) => name === 'access-control-allow-origin' && value === 'https://loonbrowser.com'));
  assert.deepEqual(people(), [{ email: 'ada@example.com' }]);
  assert.equal((await post('/leave', { email: 'Ada@Example.com', website: '' })).status, 200);
  assert.deepEqual(people(), []);
});

test('an answer does not tell whether the email was there', async () => {
  const first = await post('/join', { email: 'ada@example.com' });
  assert.deepEqual(await post('/join', { email: 'ada@example.com' }), first);
  assert.equal(people().length, 1);
  const left = await post('/leave', { email: 'ada@example.com' });
  assert.deepEqual(await post('/leave', { email: 'ada@example.com' }), left);
});

test('only the form on loonbrowser.com can post', async () => {
  const email = 'ada@example.com';
  for (const origin of ['https://example.com', 'https://loonbrowser.com.example.com', 'http://loonbrowser.com', 'null', '']) {
    assert.equal((await post('/join', { email }, { origin })).status, 403, origin);
  }
  assert.equal((await post('/join', {}, { method: 'GET' })).status, 405);
  assert.equal((await post('/', { email })).status, 404);
  assert.deepEqual(people(), []);
});

test('a filled trap or a bad email is refused', async () => {
  assert.equal((await post('/join', { email: 'ada@example.com', website: 'https://example.com' })).status, 400);
  const bad = ['', 'ada', 'ada@lake', 'ada@example.c', 'a b@example.com', 'ada@example.com,bob@example.com',
    'ada@example.com\nbob@example.com', 'Ada <ada@example.com>', '"ada"@example.com', 'ada@-example.com', 'a'.repeat(243) + '@example.com'];
  for (const email of bad) assert.equal((await post('/join', { email })).status, 400, email);
  assert.equal((await post('/join', {})).status, 400);
  assert.deepEqual(people(), []);
});

test('ordinary emails are taken as typed', async () => {
  const good = ['Grace.Hopper+loon@mail.example.co.uk', "o'neil@example.com", 'x@xn--bcher-kva.example'];
  for (const email of good) assert.equal((await post('/join', { email })).status, 200, email);
  assert.deepEqual(people().map((row) => row.email).sort(), good.sort());
});

test('a full day turns away new and listed emails alike, still lets people leave, and ends with the day', async () => {
  await post('/join', { email: 'ada@example.com' });
  sql.exec('UPDATE today SET joins = 999');
  assert.equal((await post('/join', { email: 'last@example.com' })).status, 200);
  const refused = await post('/join', { email: 'new@example.com' });
  assert.equal(refused.status, 503);
  assert.deepEqual(await post('/join', { email: 'ada@example.com' }), refused);
  assert.equal((await post('/leave', { email: 'last@example.com' })).status, 200);
  assert.equal((await post('/join', { email: 'last@example.com' })).status, 503);
  assert.deepEqual(people(), [{ email: 'ada@example.com' }]);
  sql.exec("UPDATE today SET day = date('now', '-1 day')");
  assert.equal((await post('/join', { email: 'new@example.com' })).status, 200);
  assert.deepEqual({ ...sql.prepare('SELECT joins FROM today').get() }, { joins: 1 });
});

test('the day fills alike for a new and a listed email', async () => {
  const lastTwo = async (email) => {
    sql.exec("UPDATE today SET joins = 999, day = date('now')");
    return [(await post('/join', { email })).status, (await post('/join', { email: 'other@example.com' })).status];
  };
  assert.deepEqual(await lastTwo('ada@example.com'), [200, 503]);
  assert.deepEqual(await lastTwo('ada@example.com'), [200, 503]);
});

test('a list that cannot be reached is a failure a person can read', async () => {
  sql.exec('DROP TABLE people');
  const answer = await post('/join', { email: 'ada@example.com' });
  assert.equal(answer.status, 503);
  assert.match(answer.body, /Try again/);
});

test('leaving through an email link deletes the email here and at Buttondown', async () => {
  await post('/join', { email: 'ada@example.com' });
  await post('/join', { email: 'grace@example.com' });
  for (const { email } of people()) buttondown.add(email);
  assert.equal(await deliver(buttondown.unsubscribe('ada@example.com')), 204);
  assert.deepEqual(people(), [{ email: 'grace@example.com' }]);
  assert.deepEqual(buttondown.emails(), ['grace@example.com']);
  assert.ok(buttondown.log.length && !buttondown.log.some((url) => url.includes('@')), 'Buttondown logs each path');
});

test('a leave message that this list fails on finishes when it comes again', async () => {
  await post('/join', { email: 'ada@example.com' });
  buttondown.add('ada@example.com');
  const message = buttondown.unsubscribe('ada@example.com');
  const db = env.DB;
  env.DB = { prepare: () => { throw new Error('D1 cannot be reached'); } };
  assert.equal(await deliver(message), 503);
  env.DB = db;
  assert.equal(await deliver(message), 204);
  assert.deepEqual(people(), []);
  assert.deepEqual(buttondown.emails(), []);
});

test('a message Buttondown did not sign changes nothing', async () => {
  await post('/join', { email: 'ada@example.com' });
  buttondown.add('ada@example.com');
  const message = buttondown.unsubscribe('ada@example.com');
  const forged = [null, '', 'sha256=', signature(message).slice(7), signature(message, 'another-key'), signature(message + ' '),
    signature(message).slice(0, -1), signature(message) + '0'];
  for (const header of forged) assert.equal(await deliver(message, header), 403, String(header));
  delete env.BUTTONDOWN_SIGNING_KEY;
  assert.equal(await deliver(message, signature(message)), 403);
  assert.deepEqual(people(), [{ email: 'ada@example.com' }]);
  assert.deepEqual(buttondown.emails(), ['ada@example.com']);
});

// The rule: once a leave is answered with a success, neither list holds that email until the person joins again, and
// nobody else is ever removed. A join and then every order of four of these steps runs on the real service.
test('no order of joining, sending, leaving, repeats and outages keeps an email that left', async () => {
  const ada = 'ada@example.com', grace = 'grace@example.com';
  let messages, wants;
  const steps = {
    join: async () => { if ((await post('/join', { email: ada })).status === 200) wants = true; },
    send: async () => { for (const { email } of people()) buttondown.add(email); },
    leaveOnSite: async () => { if ((await post('/leave', { email: ada })).status === 200) wants = false; },
    pressLink: async () => { if (buttondown.emails().includes(ada)) messages.push(buttondown.unsubscribe(ada)); },
    // The newest message, which stays to be delivered again, as Buttondown may repeat one.
    deliver: async () => {
      const known = buttondown.emails().includes(ada);
      if (messages.length && await deliver(messages.at(-1)) === 204 && known) wants = false;
    },
    outage: async () => { buttondown.down = !buttondown.down; }
  };
  let orders = 0;
  const run = async (order) => {
    sql.exec("DELETE FROM people; UPDATE today SET day = '', joins = 0");
    buttondown = new Buttondown();
    [messages, wants] = [[], false];
    await post('/join', { email: grace });
    buttondown.add(grace);
    for (const step of order) {
      await steps[step]();
      const here = people().map((row) => row.email);
      assert.ok(here.includes(grace) && buttondown.emails().includes(grace), order.join(', '));
      if (!wants) assert.ok(!here.includes(ada) && !buttondown.emails().includes(ada), order.join(', '));
    }
    orders++;
  };
  const extend = async (order) => {
    if (order.length === 5) return run(order);
    for (const step of Object.keys(steps)) await extend([...order, step]);
  };
  await extend(['join']);
  assert.equal(orders, 6 ** 4);
});

// The script reads the real list through `npx wrangler`, so a stand-in npx answers with what Wrangler prints.
test('the list script prints a file to import, and nothing when the list cannot be read', () => {
  const bin = mkdtempSync(join(tmpdir(), 'loon-join-'));
  const list = (npx) => {
    writeFileSync(join(bin, 'npx'), `#!/bin/sh\n${npx}\n`, { mode: 0o755 });
    const env = { ...process.env, PATH: `${bin}:${process.env.PATH}` };
    return spawnSync(fileURLToPath(new URL('list.sh', import.meta.url)), { env, encoding: 'utf8' });
  };
  try {
    const rows = JSON.stringify([{ results: [{ email: 'ada@example.com' }, { email: 'grace+loon@example.com' }], success: true }]);
    assert.equal(list(`echo '${rows}'`).stdout, 'email\nada@example.com\ngrace+loon@example.com\n');
    const failed = list(`echo '${rows}'; exit 1`);
    assert.notEqual(failed.status, 0);
    assert.equal(failed.stdout, '');
  } finally {
    rmSync(bin, { recursive: true });
  }
});

// Loon's numbers. The intent is the approved plan for them: the home page sends one count per view with only
// its page and the host of the site that linked there, the service adds 1 to a count for the UTC day, page and host and
// keeps no IP, cookie, browser or log, a daily cron saves GitHub's download totals of each release's .dmg, .zip and
// appcast.xml, and GET /numbers shows both but never the sign-up count, all inside Cloudflare's free plan. Its maker then
// chose that every page of the site counts and that only their daily review, with a key, reads /numbers.

const today = () => new Date().toISOString().slice(0, 10);
const visits = () => sql.prepare('SELECT * FROM visits ORDER BY page, referrer').all().map((row) => ({ ...row }));
const tally = () => ({ ...sql.prepare('SELECT views, counts FROM tally').get() });

async function view(fields, { origin = 'https://loonbrowser.com', method = 'POST' } = {}) {
  const answer = await worker.fetch(new Request('https://join.loonbrowser.com/seen', {
    method,
    headers: origin ? { Origin: origin } : {},
    body: method === 'POST' ? new URLSearchParams(fields) : undefined
  }), env);
  return { status: answer.status, headers: Object.fromEntries(answer.headers) };
}

test('a view adds 1 to its day, page and referring host, and nothing else is kept', async () => {
  const first = await view({ page: '/', from: 'news.ycombinator.com' });
  assert.equal(first.status, 204);
  assert.equal(first.headers['access-control-allow-origin'], 'https://loonbrowser.com');
  assert.equal(first.headers['set-cookie'], undefined);
  await view({ page: '/index.html', from: 'News.YCombinator.com' });
  await view({ page: '/', from: '' });
  await view({ page: '/' });
  assert.deepEqual(visits(), [
    { day: today(), page: '/', referrer: '', views: 2 },
    { day: today(), page: '/', referrer: 'news.ycombinator.com', views: 2 }
  ]);
  assert.deepEqual(sql.prepare('SELECT name FROM pragma_table_info(?)').all('visits').map((row) => row.name), ['day', 'page', 'referrer', 'views']);
  assert.deepEqual(tally(), { views: 4, counts: 2 });
});

test('only loonbrowser.com can count a view, and only with a page path and a host', async () => {
  for (const origin of ['https://example.com', 'https://loonbrowser.com.example.com', 'http://loonbrowser.com', 'null', '']) {
    assert.equal((await view({ page: '/' }, { origin })).status, 403, origin);
  }
  assert.equal((await view({}, { method: 'GET' })).status, 405);
  const bad = [{}, { page: '' }, { page: 'index.html' }, { page: '/?q=ada' }, { page: '/#join' }, { page: '/' + 'a'.repeat(101) },
    { page: '/', from: 'https://example.com/path' }, { page: '/', from: 'a b.com' }, { page: '/', from: 'ada@example.com' },
    { page: '/', from: 'a'.repeat(64) + '.com' }];
  for (const fields of bad) assert.equal((await view(fields)).status, 400, JSON.stringify(fields));
  assert.deepEqual(visits(), []);
  assert.deepEqual(tally(), { views: 0, counts: 0 });
});

test('a view worked out just before midnight does not start the new day over', async () => {
  sql.exec("UPDATE tally SET day = date('now', '+1 day'), views = 5, counts = 1");
  await view({ page: '/', from: 'github.com' });
  assert.deepEqual({ ...sql.prepare("SELECT day = date('now', '+1 day') AS kept, views FROM tally").get() }, { kept: 1, views: 6 });
});

test('a new day starts its own counts and its own caps', async () => {
  await view({ page: '/', from: 'github.com' });
  sql.exec("UPDATE visits SET day = date('now', '-1 day'); UPDATE tally SET day = date('now', '-1 day'), views = 40000, counts = 200");
  assert.equal((await view({ page: '/', from: 'github.com' })).status, 204);
  assert.deepEqual(visits().map((row) => [row.day, row.views]).sort(), [[sql.prepare("SELECT date('now', '-1 day') AS d").get().d, 1], [today(), 1]]);
  assert.deepEqual(tally(), { views: 1, counts: 1 });
});

// The rule: on one UTC day, whatever posts arrive and in whatever order, every view taken adds exactly 1 to one count,
// no more than 40,000 views a day are taken and no more than 200 counts a day are made, plus the one '*' count new hosts
// fold into once the day has 200. Those two caps are what keep the service inside the free plan's 100,000 rows written
// (docs/release.md). Every order of 4 posts, from a day 3 views and 2 counts short of the caps, runs on the real service.
test('no order of views passes the daily caps or loses or doubles a view', async () => {
  const VIEWS = 40000, COUNTS = 200;
  const posts = {
    known: { page: '/', from: 'github.com' },
    hostA: { page: '/', from: 'a.example' },
    hostB: { page: '/', from: 'b.example' },
    hostC: { page: '/', from: 'c.example' },
    stranger: null
  };
  let orders = 0;
  const run = async (order) => {
    sql.exec('DELETE FROM visits');
    const insert = sql.prepare('INSERT INTO visits VALUES (?, ?, ?, ?)');
    insert.run(today(), '/', 'github.com', 1);
    // 198 counts holding 39,997 views: 197 of 1, and one with the rest.
    insert.run(today(), '/', 'busy.example', VIEWS - 3 - (COUNTS - 3));
    for (let i = 1; i < COUNTS - 3; i++) insert.run(today(), '/', `seen${i}.example`, 1);
    sql.prepare('UPDATE tally SET day = ?, views = ?, counts = ?').run(today(), VIEWS - 3, COUNTS - 2);
    const sum = () => sql.prepare('SELECT sum(views) AS s FROM visits').get().s;
    assert.equal(sum(), VIEWS - 3);
    let taken = 0;
    for (const step of order) {
      const before = visits();
      const status = posts[step] ? (await view(posts[step])).status : (await view({ page: '/' }, { origin: 'https://example.com' })).status;
      const room = taken < 3;
      if (posts[step] && room) taken++;
      const after = visits();
      const where = order.join(', ');
      assert.equal(status, posts[step] ? 204 : 403, where);
      assert.equal(sum(), VIEWS - 3 + taken, where);
      assert.ok(after.length <= COUNTS + 1, where);
      assert.equal(after.filter((row) => row.referrer !== '*').length <= COUNTS, true, where);
      assert.deepEqual(tally(), { views: VIEWS - 3 + taken, counts: after.length }, where);
      if (step === 'known' && room) {
        const known = (rows) => rows.find((row) => row.referrer === 'github.com').views;
        assert.equal(known(after), known(before) + 1, where);
      }
    }
    orders++;
  };
  const extend = async (order) => {
    if (order.length === 4) return run(order);
    for (const step of Object.keys(posts)) await extend([...order, step]);
  };
  await extend([]);
  assert.equal(orders, 5 ** 4);
});

// GitHub's public releases list for picturesuo/loon as it answered on December 29, 2026, cut to the fields the service reads.
const releases = () => [
  { tag_name: 'v0.1.2', assets: [['appcast.xml', 4], ['Loon-0.1.2-620.dmg', 10], ['Loon-0.1.2-620.zip', 4], ['release.json', 19], ['SHA256SUMS', 3]] },
  { tag_name: 'v0.1.1', assets: [['appcast.xml', 4], ['Loon-0.1.1-566.dmg', 11], ['Loon-0.1.1-566.zip', 8], ['release.json', 25], ['SHA256SUMS', 4]] },
  { tag_name: 'v0.1.0', assets: [['Loon-0.1.0-475.dmg', 7], ['Loon-0.1.0-475.zip', 1], ['release.json', 3], ['SHA256SUMS', 3]] }
].map(({ tag_name, assets }) => ({ tag_name, assets: assets.map(([name, download_count]) => ({ name, download_count })) }));

function github(list = releases(), status = 200) {
  const asked = [];
  globalThis.fetch = async (url, { headers }) => {
    asked.push({ url, agent: headers['User-Agent'] });
    return status === 200 ? Response.json(list) : new Response('rate limited', { status });
  };
  return asked;
}

const downloads = () => sql.prepare('SELECT * FROM downloads ORDER BY day, tag, file').all().map((row) => ({ ...row }));
const save = (time = Date.now()) => worker.scheduled({ scheduledTime: time, cron: '55 5,11,17,23 * * *' }, env);

test('the daily save keeps GitHub’s dmg, zip and appcast totals of each release for that day', async () => {
  const list = releases();
  const asked = github(list);
  await save();
  assert.equal(asked.length, 1);
  assert.match(asked[0].url, /^https:\/\/api\.github\.com\/repos\/picturesuo\/loon\/releases\?/);
  assert.ok(asked[0].agent, 'GitHub refuses a request without a User-Agent');
  const d = today();
  assert.deepEqual(downloads(), [
    { day: d, tag: 'v0.1.0', file: 'dmg', count: 7 }, { day: d, tag: 'v0.1.0', file: 'zip', count: 1 },
    { day: d, tag: 'v0.1.1', file: 'appcast', count: 4 }, { day: d, tag: 'v0.1.1', file: 'dmg', count: 11 }, { day: d, tag: 'v0.1.1', file: 'zip', count: 8 },
    { day: d, tag: 'v0.1.2', file: 'appcast', count: 4 }, { day: d, tag: 'v0.1.2', file: 'dmg', count: 10 }, { day: d, tag: 'v0.1.2', file: 'zip', count: 4 }
  ]);
  list[0].assets[1].download_count = 12;
  await save();
  assert.equal(downloads().find((row) => row.tag === 'v0.1.2' && row.file === 'dmg').count, 12);
  await save(Date.now() + 86400000);
  assert.equal(downloads().length, 16);
});

test('a refused GitHub read saves nothing and fails the run', async () => {
  github(releases(), 403);
  await assert.rejects(save(), /GitHub answered 403/);
  assert.deepEqual(downloads(), []);
});

test('the save reads every page of a long releases list', async () => {
  const many = Array.from({ length: 130 }, (_, i) => ({ tag_name: `v0.${i}.0`, assets: [{ name: `Loon-0.${i}.0-${i}.dmg`, download_count: i }] }));
  const asked = [];
  globalThis.fetch = async (url) => {
    asked.push(url);
    const page = Number(new URL(url).searchParams.get('page'));
    return Response.json(many.slice((page - 1) * 100, page * 100));
  };
  await save();
  assert.equal(asked.length, 2);
  assert.equal(downloads().length, 130);
});

async function read(query = '', authorization = 'Bearer test-numbers-key') {
  const headers = authorization ? { Authorization: authorization } : {};
  const answer = await worker.fetch(new Request('https://join.loonbrowser.com/numbers' + query, { headers }), env);
  return { status: answer.status, body: await answer.text() };
}

test('/numbers shows the last 7 days of visits and downloads, never the sign-ups', async () => {
  await post('/join', { email: 'ada@example.com' });
  await view({ page: '/', from: 'github.com' });
  github();
  await save();
  sql.exec("INSERT INTO visits VALUES (date('now', '-7 day'), '/', 'old.example', 5)");
  const { status, body } = await read();
  assert.equal(status, 200);
  assert.doesNotMatch(body, /ada|joins|people/);
  const numbers = JSON.parse(body);
  assert.deepEqual(Object.keys(numbers), ['since', 'visits', 'downloads']);
  assert.equal(numbers.since, sql.prepare("SELECT date('now', '-6 day') AS d").get().d);
  assert.deepEqual(numbers.visits, [{ day: today(), page: '/', from: 'github.com', views: 1 }]);
  assert.deepEqual(numbers.downloads[0], { day: today(), release: 'v0.1.0', file: 'dmg', count: 7 });
  assert.equal(numbers.downloads.length, 8);
  assert.deepEqual(JSON.parse((await read('?days=31')).body), numbers);
  assert.equal((await worker.fetch(new Request('https://join.loonbrowser.com/numbers', { method: 'POST' }), env)).status, 405);
});

test('/numbers answers only the daily review’s key', async () => {
  await view({ page: '/', from: 'github.com' });
  for (const authorization of [null, '', 'Bearer', 'Bearer ', 'Bearer test-numbers-ke', 'Bearer test-numbers-keyy', 'test-numbers-key',
    'Basic test-numbers-key', 'Bearer TEST-NUMBERS-KEY']) {
    assert.deepEqual(await read('', authorization), { status: 403, body: '' }, String(authorization));
  }
  delete env.NUMBERS_KEY;
  assert.equal((await read('', 'Bearer undefined')).status, 403);
  assert.equal((await read('', 'Bearer ')).status, 403);
});

// The service already runs with the first tables. Running schema.sql again over them adds the new ones and changes nothing
// in the list or the sign-up cap.
test('schema.sql runs again over the first database and keeps its list', () => {
  const first = new DatabaseSync(':memory:');
  first.exec(`CREATE TABLE people (email TEXT PRIMARY KEY COLLATE NOCASE) WITHOUT ROWID;
    CREATE TABLE today (day TEXT NOT NULL, joins INTEGER NOT NULL);
    INSERT INTO today VALUES ('', 0);
    INSERT INTO people VALUES ('ada@example.com'); UPDATE today SET day = '2026-12-28', joins = 3;`);
  const schema = readFileSync(new URL('schema.sql', import.meta.url), 'utf8');
  first.exec(schema);
  first.exec(schema);
  assert.deepEqual(first.prepare('SELECT * FROM people').all().map((row) => ({ ...row })), [{ email: 'ada@example.com' }]);
  assert.deepEqual(first.prepare('SELECT * FROM today').all().map((row) => ({ ...row })), [{ day: '2026-12-28', joins: 3 }]);
  assert.deepEqual(first.prepare('SELECT * FROM tally').all().map((row) => ({ ...row })), [{ day: '', views: 0, counts: 0 }]);
});
