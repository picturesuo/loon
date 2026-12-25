// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The intent is the approved plan for the sign-up list: it keeps only the email, never tells whether an email is
// there, answers only the site's own form and takes a limited number of new emails a day.
//   node --test site/join/worker.test.mjs

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { beforeEach, test } from 'node:test';
import worker from './worker.js';

let sql, env;

// D1 is SQLite behind a small API. This gives the Worker the parts of that API it calls, over a real SQLite with the
// real schema.
beforeEach(() => {
  sql = new DatabaseSync(':memory:');
  sql.exec(readFileSync(new URL('schema.sql', import.meta.url), 'utf8'));
  const statement = (text, values = []) => ({
    bind: (...next) => statement(text, next),
    run: async () => ({ results: sql.prepare(text).all(...values) })
  });
  env = { DB: { prepare: (text) => statement(text), batch: (list) => Promise.all(list.map((one) => one.run())) } };
});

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
