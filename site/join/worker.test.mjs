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
    BUTTONDOWN_SIGNING_KEY: 'test-signing-key'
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
