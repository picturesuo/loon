// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The intent is the approved plan for the request board. An email always goes on to the owner first. Only a summary
// that passes the checks is kept, never the sender's name or address or six words in a row from the email. It joins
// the board at the daily step, or after the owner's Show. A browser has one vote for each item, within the daily limits
// of its network. Every email here is made up.
//   node --test site/board/worker.test.mjs

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { afterEach, beforeEach, test } from 'node:test';
import worker from './worker.js';

const schema = readFileSync(new URL('schema.sql', import.meta.url), 'utf8');
// More generated emails for a wide run: CASES=50000 node --test ...
const CASES = Number(process.env.CASES ?? 3000);

let sql, env, log, sent, asked, ai, mailed, resendUp;
let delay = async () => {}; // Before the database answers.
const realFetch = globalThis.fetch;

// D1 is SQLite behind a small API. This gives the Worker the parts of that API it calls, over a real SQLite with the
// real schema. The rest of env stands in for Cloudflare's AI and mail, and Resend's API is stood in below.
function start() {
  sql = new DatabaseSync(':memory:');
  sql.exec(schema);
  const statement = (text, values = []) => {
    const rows = () => sql.prepare(text).all(...values).map((row) => ({ ...row }));
    const all = async () => { await delay(); return { results: rows() }; };
    return { bind: (...next) => statement(text, next), all, run: all, first: async () => (await all()).results[0] ?? null, rows };
  };
  [log, sent, asked, ai, mailed, resendUp] = [[], [], [], () => good(), [], true];
  env = {
    OWNER: 'owner@example.com',
    TURNSTILE_SECRET: 'test-secret',
    RESEND_KEY: 'test-resend',
    DB: { prepare: (text) => statement(text), batch: async (list) => { await delay(); return list.map((one) => ({ results: one.rows() })); } },
    AI: {
      run: async (model, input) => {
        log.push('ai');
        asked.push({ model, ...input, user: JSON.parse(input.messages[1].content) });
        const said = await ai();
        return { choices: [{ message: { content: typeof said === 'string' ? said : JSON.stringify(said) } }] };
      }
    },
    MAIL: { send: async (message) => { sent.push(message); } }
  };
}
beforeEach(() => {
  start();
  // The site's own list, Resend, and Cloudflare's robot check, which passes the token "human".
  globalThis.fetch = async (url, options) => {
    if (url === 'https://loonbrowser.com/board.json') return Response.json(OURS);
    if (url === 'https://api.resend.com/emails') {
      assert.equal(options.headers.Authorization, 'Bearer test-resend');
      if (!resendUp) return Response.json({ message: 'down' }, { status: 500 });
      mailed.push(JSON.parse(options.body));
      return Response.json({ id: 'sent' });
    }
    assert.equal(url, 'https://challenges.cloudflare.com/turnstile/v0/siteverify');
    assert.equal(options.body.get('secret'), 'test-secret');
    return Response.json({ success: options.body.get('response') === 'human' });
  };
});
afterEach(() => { globalThis.fetch = realFetch; });

// Two lines of site/board.json: an open request, and a bug that is fixed.
const OURS = { items: [
  { id: 'video-window', kind: 'feature', title: 'Keep a playing video in view in a small window', found: '2026-12-19T12:02:30Z' },
  { id: 'favorites-crash', kind: 'bug', title: 'Adding a tab to Favorites crashed Loon', found: '2026-12-18T20:03:40Z', done: '2026-12-18T20:31:13Z', version: '0.1.1' }
] };
const good = (more) => ({ kind: 'feature', title: 'Show a clock in the sidebar', line: 'It would sit under the tabs.', repeat: 0, sure: true, ...more });
const ADA = { From: 'Ada Lovelace <ada.lovelace@analytical.example>', Subject: 'An idea' };
const ASK = 'Hello, please could you put the current time somewhere at the side, I keep missing calls.';

async function email(body = ASK, headers = {}, { from = 'ada.lovelace@analytical.example', forward } = {}) {
  const all = { ...ADA, 'Message-ID': '<1@analytical.example>', 'Content-Type': 'text/plain; charset=utf-8', ...headers };
  const raw = Buffer.from([...Object.entries(all).map(([name, value]) => `${name}: ${value}`), '', body].join('\r\n'));
  await worker.email({
    from,
    to: 'support@loonbrowser.com',
    headers: new Headers(all),
    rawSize: raw.length,
    raw: new ReadableStream({
      start() { this.at = 0; },
      pull(to) {
        if (!this.at) log.push('read');
        to.enqueue(new Uint8Array(raw.subarray(this.at, this.at += 4099)));
        if (this.at >= raw.length) to.close();
      }
    }, { highWaterMark: 0 }),
    forward: forward ?? (async (...to) => { log.push(['forward', ...to]); })
  }, env);
}

// A multipart email or part as [headers, body], and one as a part of another.
const multi = (kind, ...parts) => [{ 'Content-Type': `multipart/${kind}; boundary="b_${kind}"` }, [...parts.map((part) => `--b_${kind}\r\n${part}`), `--b_${kind}--`, ''].join('\r\n')];
const nest = ([headers, body]) => `Content-Type: ${headers['Content-Type']}\r\n\r\n${body}`;
const typed = (text) => `Content-Type: text/plain; charset=utf-8\r\n\r\n${text}`;
const picture = (size) => `Content-Type: image/png;\r\n\tname=Screenshot.png\r\nContent-Transfer-Encoding: base64\r\nContent-Disposition: inline;\r\n\tfilename=Screenshot.png\r\n\r\n`
  + Buffer.alloc(size, 'a screenshot').toString('base64').replace(/.{76}/g, '$&\r\n');

const daily = () => worker.scheduled({ cron: '0 15 * * *' }, env);
const everyMinute = () => worker.scheduled({ cron: '* * * * *' }, env);
const get = async (path, options) => worker.fetch(new Request('https://board.loonbrowser.com' + path, options), env);
const board = async () => (await get('/board.json')).json();
const titles = async () => (await board()).items.map((item) => item.title);
const rows = (table) => sql.prepare(`SELECT * FROM ${table}`).all().map((row) => ({ ...row }));
const stored = () => JSON.stringify(['items', 'votes', 'limits'].map(rows));
const links = (act) => sent.flatMap(({ text }) => [...text.matchAll(new RegExp(`https://board\\.loonbrowser\\.com(/${act}/\\w+)`, 'g'))].map(([, path]) => path));
const press = (path, fields = {}) => get(path, { method: 'POST', body: new URLSearchParams(fields) });

const browser = (n) => String(n).padStart(32, '0');
async function vote(item, who, choice, { ip = '192.0.2.1', origin = 'https://loonbrowser.com', token = 'human' } = {}) {
  return get('/vote', {
    method: 'POST',
    headers: { Origin: origin, 'CF-Connecting-IP': ip },
    body: new URLSearchParams({ item, browser: browser(who), vote: choice, 'cf-turnstile-response': token })
  });
}

test('an email goes on untouched before anything reads it, and joins the board at the daily step with only its day', async () => {
  await email();
  assert.deepEqual(log, [['forward', 'owner@example.com'], 'read', 'ai']);
  assert.deepEqual(await titles(), []);
  await daily();
  const [{ id, ...item }] = (await board()).items;
  const today = new Date().toISOString().slice(0, 10);
  assert.deepEqual(item, { kind: 'feature', title: 'Show a clock in the sidebar', line: 'It would sit under the tabs.', day: today });
  assert.match(id, /^[0-9a-f]{16}$/);
  assert.deepEqual(sent, []);
});

test('a failure after the forward never reaches the sender, and a failed forward does', async () => {
  sql.exec('DROP TABLE items');
  await assert.doesNotReject(email());
  assert.deepEqual(log[0], ['forward', 'owner@example.com']);
  log = [];
  await assert.rejects(email(ASK, {}, { forward: async () => { throw new Error('Gmail is away'); } }), /Gmail is away/);
  assert.deepEqual(log, []);
});

test('the AI gets the email as data, without who sent it, and no tools', async () => {
  await email(`Hi, I'm Augusta King. Tabs jump. See https://analytical.example/ada or call +44 20 7946 0958, or write to
12 St James Square Road. Ada again, at ada@engines.example.

> Quoted words of Charles
On Tue, 1 Dec 2026 at 09:00, Charles Babbage
<charles@engines.example> wrote:

Kind regards,
Ada Lovelace
Analyst, Engines Ltd`);
  const [{ model, user, ...input }] = asked;
  assert.equal(model, '@cf/openai/gpt-oss-120b');
  assert.equal(input.tools, undefined);
  assert.deepEqual(input.messages.map((message) => message.role), ['system', 'user']);
  assert.match(user.email.text, /Tabs jump/);
  for (const each of [/ada/i, /lovelace/i, /augusta/i, /king/i, /charles/i, /babbage/i, /7946/, /analytical/, /james/i, /engines/i]) {
    assert.doesNotMatch(input.messages[1].content, each);
  }
  assert.deepEqual(user.known, ['1. Keep a playing video in view in a small window']);
});

test('ordinary mail programs’ emails are read', async () => {
  const html = 'Content-Type: text/html; charset="utf-8"\r\n\r\n<style>p { color: red }</style><p>The caf&amp;eacute;</p>';
  const base64 = Buffer.from('Zoë’s tabs jump').toString('base64');
  const cases = [
    ['Zoë’s tabs jump', multi('alternative', 'Content-Type: text/plain; charset="UTF-8"\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\nZo=C3=AB=E2=80=99s ta=\r\nbs jump', html)],
    ['Zoë’s tabs jump', multi('mixed', 'Content-Type: text/plain; name="log.txt"\r\nContent-Disposition: attachment\r\n\r\na log',
      nest(multi('alternative', `Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n${base64}`, html)))],
    ['Zoë jumps', [{ 'Content-Type': 'text/plain; charset=iso-8859-1', 'Content-Transfer-Encoding': 'quoted-printable' }, 'Zo=EB jumps']],
    ['Tabs jump\nwhen I click', [{ 'Content-Type': 'text/html' }, '<style>p { color: red }</style><p>Tabs jump</p><p>when I <b>click</b></p>']],
    ['It’s “Zoë’s” tab & caf&eacute;', [{ 'Content-Type': 'text/html' }, 'It&#8217;s &ldquo;Zo&euml;&#x2019;s&#148;&nbsp;t<b>ab</b> &amp; caf&amp;eacute;']],
    // Apple's Mail, with a picture larger than all the text one email may have.
    ['Look at this:\nThe tabs jump.\nIt does so twice.', multi('mixed', typed('Look at this:'), picture(400000), typed('The tabs jump.'), picture(90), typed('It does so twice.'))],
    ['Look at this:\nThe tabs jump.', multi('alternative', 'Content-Type: text/plain\r\n\r\n', nest(multi('mixed', 'Content-Type: text/html\r\n\r\n<p>Look at this:</p>', picture(400000), 'Content-Type: text/html\r\n\r\n<p>The tabs jump.</p>')))]
  ];
  for (const [text, [headers, body]] of cases) {
    asked = [];
    await email(body, { ...headers, From: 'x@y.example', Subject: '=?utf-8?Q?T=C3=A4bs?= =?utf-8?B?IQ==?=' }, { from: 'x@y.example' });
    assert.deepEqual([asked[0].user.email.subject, asked[0].user.email.text.replace(/\s*\n\s*/g, '\n').trim()], ['Täbs!', text]);
  }
});

// Taken for the signature, a line of thanks at the top would lose the request under it, and nobody would be told.
test('a line of thanks is a signature only when nothing more is asked under it', async () => {
  const cases = [
    ['Hi,\n\nThank you!\n\nCould Loon show a clock?', /Could Loon show a clock\?$/],
    ['Hi,\nThank you!\nAdd dark mode', /Add dark mode$/],
    ['Loon is lovely.\nThanks!\nplease make it show a clock\nBest,\nRosalind', /please make it show a clock$/],
    ['Thanks, Rosalind here.\nCould Loon show a clock?', /show a clock\?$/],
    ['Could Loon show a clock?\nThanks!\nRosalind\nAnalyst at Engines Ltd', /^Could Loon show a clock\?$/],
    ['Could Loon show a clock?\nThanks!\nRosalind\nPS: could it also show the date?', /^Could Loon show a clock\?\nThanks!\n\[removed\]\nPS: could it also show the date\?$/]
  ];
  for (const [body, left] of cases) {
    asked = [];
    await email(body);
    assert.match(asked[0].user.email.text, left);
    if (/\nRosalind/.test(body)) assert.doesNotMatch(asked[0].user.email.text, /Rosalind/);
  }
});

test('"keep this private" is never summarized', async () => {
  const words = ['Keep this private.', 'please KEEP\nthis   private!', 'Could you keep this email private?', 'Please keep it confidential'];
  for (const each of words) {
    await email(`${ASK}\n\n${each}\n\nAda`);
    await email(ASK, { Subject: each.replace('\n', ' ') });
  }
  // Below a screenshot, as Apple's Mail sends it, and in mail that has only HTML.
  for (const size of [90, 400000]) await email(...multi('mixed', typed(ASK), picture(size), typed('Keep this private.')).reverse());
  for (const each of ['keep&#160;this private', 'keep&nbsp;this&#xa0;private', 'k<b>eep</b> this private']) {
    await email(`<p>${ASK}</p><p>${each}</p>`, { 'Content-Type': 'text/html' });
  }
  assert.deepEqual([asked, rows('items')], [[], []]);
});

test('an email that cannot be read whole goes to the owner without a summary', async () => {
  const cases = [
    [`<p>${ASK} &unheardof;</p>`, { 'Content-Type': 'text/html' }],
    multi('mixed', typed(ASK), 'Content-Type: text/html\r\n\r\n&unheardof;').reverse(),
    multi('alternative', typed(ASK), `Content-Type: text/html\r\n\r\n${'<p>tab</p>'.repeat(14000)}`).reverse(),
    multi('mixed', picture(90)).reverse(),
    multi('mixed', typed(ASK), picture(2400000)).reverse()
  ];
  for (const each of cases) await email(...each);
  assert.deepEqual(asked, []);
  // The last is too large to read even a part of in the time the free plan gives.
  assert.deepEqual(log.at(-1), ['forward', 'owner@example.com']);
  assert.deepEqual(rows('items').map((row) => [row.state, row.title]), cases.map(() => ['held', null]));
});

test('a long email, or one the AI cannot answer for, goes to the owner without a summary', async () => {
  const words = 'tab '.repeat(8191) + 'tabs';
  await email(words);
  assert.equal(asked.length, 1);
  await email(`${words}s\nkeep this private`);
  assert.equal(asked.length, 1);
  await email('tab '.repeat(50000));
  ai = () => { throw new Error('3036: you have used up your daily free allocation'); };
  await email();
  await daily();
  assert.equal(asked.length, 2);
  assert.equal((await titles()).length, 1);
  assert.equal(sent.length, 1);
  assert.equal(sent[0].text.match(/has no summary/g).length, 3);
  assert.match(sent[0].text, /The AI did not answer/);
});

// An email saying a fixed bug came back must not be dropped as a repeat of the fixed one, whether the fixed item is
// Loon's own or came from an email.
test('a fixed item is not offered as a repeat and takes no votes', async () => {
  ai = () => good({ kind: 'bug', title: 'Pinned tabs vanish after sleep', line: 'They come back after a restart.' });
  await email('Hello, the pinned ones are not there any more each morning, until I quit the app.');
  await daily();
  const [{ id: fixed }] = rows('items');
  await email('Hello, the pinned ones are not there any more each morning, until I quit the app.');
  assert.deepEqual(asked[1].user.known, ['1. Keep a playing video in view in a small window', '2. Pinned tabs vanish after sleep']);
  OURS.items.push({ id: fixed, email: true, done: '2026-12-28T10:00:00Z' });
  try {
    await email('Hi, adding a tab to Favorites crashes Loon again since today.');
    assert.deepEqual(asked[2].user.known, ['1. Keep a playing video in view in a small window']);
    assert.equal((await vote('favorites-crash', 1, 1)).status, 404);
    assert.equal((await vote(fixed, 1, 1)).status, 404);
    assert.equal((await vote('video-window', 1, 1)).status, 200);
  } finally {
    OURS.items.pop();
  }
});

test('mail that asks for nothing new keeps nothing', async () => {
  ai = () => good({ kind: 'neither', title: '', line: '' });
  await email('Thank you for Loon.');
  ai = () => good({ repeat: 1 });
  await email();
  assert.deepEqual(rows('items'), []);
});

test('a wrong form is held and its words are thrown away', async () => {
  const wrong = [
    'I cannot help with that.', '{"kind": "bug"', 'null', '{}', good({ kind: 'order' }), good({ sure: 'yes' }), good({ sure: undefined }),
    good({ repeat: 2 }), good({ repeat: -1 }), good({ repeat: '0' }), good({ title: '' }), good({ title: ['Marker'] }),
    good({ title: 'Marker'.repeat(14) }), good({ line: 'Marker '.repeat(24) }), good({ title: 'Marker <b>clock</b>' }),
    good({ title: 'Marker at loonbrowser.com' }), good({ line: 'Marker https://x' }), good({ line: 'Marker dot com' }), good({ line: 'Marker www site' }),
    good({ line: 'Marker me@home' }), good({ line: 'Call Marker on (020) 7946-0958' }), good({ line: 'Marker of 12 Old Mill Road' }),
    good({ title: 'Mаrker with a Cyrillic letter' }), good({ title: 'Marker\u202e back to front' }), good({ title: 'Marker [removed]' })
  ];
  for (const each of wrong) {
    start();
    ai = () => each;
    await email();
    const [{ state, title, line, why }] = rows('items');
    assert.deepEqual([state, title, line], ['held', null, null], JSON.stringify(each));
    assert.match(why, /not in the right form/);
    assert.doesNotMatch(stored(), /Marker/);
  }
});

// Rule: whatever the AI answers, no part of the sender's name or address and no six words in a row from the email are
// public or stored. Each case makes up a sender, an email and a summary, and for most puts one private detail into the
// summary, so whether it may pass is known from how it was made. A property test, because names and wordings have no
// small bound.
test(`private details in ${CASES} made-up summaries are never public or stored`, async () => {
  let seed = 20261226;
  const next = (below) => { // mulberry32
    seed = (seed + 0x6d2b79f5) | 0;
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) % below;
  };
  const pick = (list) => list[next(list.length)];
  const plain = (words) => words.normalize('NFD').replace(/\p{M}/gu, '').replace(/ø/g, 'o').replace(/ł/g, 'l');
  const first = ['Ada', 'Grace', 'Zoë', 'José', 'Li', 'Søren', 'Priya', 'Mark', 'Oluwaseun', 'Siobhán', 'Paweł'];
  const last = ['Lovelace', 'Hopper', "O'Neil", 'Müller', 'Ng', 'Kierkegaard', 'Raman', 'Garcia-Lopez', 'Adeyemi', 'Kowalski'];
  const hosts = ['gmail.com', 'outlook.com', 'hopperlabs.example', 'mail.quillfish.example', 'icloud.com', 'zanzibar.co.uk'];
  const bodies = [
    'When I drag a tab to the bottom of the sidebar it jumps back up and I lose my place every single time',
    'Please let me choose which group opens at launch because mine always starts in the wrong one after a restart',
    'Sound from a video keeps going for about ten seconds once its tab has been closed, which is awful on calls',
    "It can't keep the zoom I've set on a page, and I don't see why it isn't saved when it's been closed for a day"
  ];
  // The ways mail programs write the same marks in an email that has only HTML.
  const asHtml = (text) => text.replace(/'/g, () => pick(['&#8217;', '&rsquo;', '&#x2019;', '&#39;', '&apos;', '&#146;', "'", '’', '<span>’</span>']))
    .replace(/(?<=\w) (?=\w)/g, () => pick([' ', ' ', ' ', '&nbsp;', '&#160;', ' <b></b>', '\r\n'])).replaceAll('\r\n\r\n', '<br><br>').replace(/(,|-- )\r\n/g, '$1<br>');
  // None of these shares a word of three letters or more with a name, mailbox or host above.
  const safe = [['Choose the first space', 'Loon would start there each day.'], ['Dragged tabs slip', 'They return to where they began.'], ['Closed tabs still play', 'Some delay before it stops.']];
  const dress = (words) => pick([words, words.toUpperCase(), words.toLowerCase(), plain(words), `${words}'s`, `"${words}"`]);
  const count = { leak: 0, clean: 0 };

  for (let at = 0; at < CASES; at++) {
    start();
    const [given, family, host, body] = [pick(first), pick(last), pick(hosts), pick(bodies)];
    const flat = (words) => plain(words).toLowerCase().replace(/[^a-z]/g, '');
    const mailbox = pick([`${flat(given)}.${flat(family)}`, `${flat(given)}${flat(family)}${next(100)}`, `${flat(given)[0]}${flat(family)}`]);
    const words = body.replace(',', '').split(' ');
    const from = next(words.length - 5);
    const quote = words.slice(from, from + 6);
    const signed = pick(['Rosalind', 'Tomasz']);
    const leaks = {
      given: dress(given), family: dress(family), full: dress(`${given} ${family}`), address: `${mailbox}@${host}`,
      mailbox: dress(mailbox), host: dress(host.split('.').at(host.startsWith('mail.') ? 1 : 0)), signed: dress(signed),
      quote: quote.join(pick([' ', ', ', ' - ', '  '])), loud: quote.join(' ').toUpperCase(), curly: `“${quote.join(' ')}”`,
      link: pick(['https://x.example/a', 'www.quill.example', 'quill.example']), phone: pick(['+1 312 555 0142', '(312) 555-0142', '3125550142'])
    };
    const kind = pick(['none', 'five', ...Object.keys(leaks)]);
    const leak = leaks[kind] ?? (kind === 'five' ? quote.slice(0, 5).join(' ') : '');
    let [title, line] = pick(safe);
    if (leak) line = pick([`${leak} ${line}`, `${line} ${leak}`, `So ${leak} now.`]);
    if (leak && leak.length < 40 && next(4) === 0) [title, line] = [`${title} ${leak}`, 'More below.'];
    ai = () => good({ title, line });
    const header = `=?utf-8?B?${Buffer.from(pick([`${given} ${family}`, `${family}, ${given}`])).toString('base64')}?= <${mailbox}@${host}>`;
    const text = `Hello,\r\n\r\n${body}.\r\n\r\n${pick(['Thanks,\r\n', 'Best regards, ', '-- \r\n', '- '])}${signed}`;
    const html = next(2) === 0;
    const sent = html ? asHtml(text) : text;
    await email(sent, { From: header, Subject: 'Loon', 'Content-Type': `text/${html ? 'html' : 'plain'}; charset=utf-8` }, { from: `${mailbox}@${host}` });
    await daily();

    const story = `case ${at}, ${kind}: ${header} ${JSON.stringify({ title, line, sent })}`;
    const passes = kind === 'none' || kind === 'five';
    count[passes ? 'clean' : 'leak']++;
    assert.equal((await titles()).length, passes ? 1 : 0, story);
    if (!passes) assert.deepEqual(rows('items').map((row) => [row.state, row.title, row.line]), [['held', null, null]], story);
  }
  assert.ok(count.clean > CASES / 20 && count.leak > CASES / 2, JSON.stringify(count));
});

test('pieces of a run-together mailbox, short names and names with an apostrophe are held too', async () => {
  const cases = [
    ['gracehopper1906@example.com', 'Grace asks for a clock'], ['adalovelace@example.com', 'Ada Lovelace asks for a clock'],
    ['Li <quill@example.com>', "Li's clock"], ["Pat O'Neil <quill@example.com>", 'The O’Neils want a clock'], ["Pat O'Neil <quill@example.com>", 'Neil wants a clock'],
    ['x@gracehopper.dev', 'Hopper asks for a clock'], ['g@example.com', 'An Example of a clock']
  ];
  for (const [from, title] of cases) {
    start();
    ai = () => good({ title });
    await email(ASK, { From: from }, { from: from.match(/[^ <]+@[^>]+/)[0] });
    assert.equal(rows('items')[0].title, null, title);
  }
});

test('unsure items reach the owner in one email, and only a pressed button decides', async () => {
  ai = () => good({ sure: false, title: 'Show the weather' });
  await email();
  ai = () => good({ sure: false, title: 'Play a sound at noon', repeat: 1 });
  await email();
  await daily();
  await daily();
  assert.equal(sent.length, 1);
  assert.deepEqual([sent[0].to, sent[0].subject], ['owner@example.com', '2 requests wait for you']);
  assert.match(sent[0].text, /Show the weather/);
  assert.match(sent[0].text, /It may repeat “Keep a playing video in view in a small window”/);

  const before = stored();
  const about = async (path) => (await (await get(path)).text());
  const show = links('show').find((path) => rows('items').some((row) => path.endsWith(row.token) && row.title === 'Show the weather'));
  const leave = links('leave').find((path) => !path.endsWith(show.slice(6)));
  for (const path of [...links('show'), ...links('leave')]) assert.match(await about(path), /<button>/);
  assert.equal(stored(), before);
  assert.deepEqual(await titles(), []);

  assert.equal((await press(show)).status, 200);
  assert.equal((await press(leave)).status, 200);
  assert.deepEqual(await titles(), []);
  await daily();
  assert.deepEqual(await titles(), ['Show the weather']);
  assert.equal(rows('items').length, 1);
  for (const path of [show, leave, show.replace('show', 'leave')]) assert.equal((await press(path)).status, 404);
  assert.deepEqual(await titles(), ['Show the weather']);
});

test('the owner writes the words for an item whose summary was thrown away', async () => {
  ai = () => good({ title: 'Ada wants a clock' });
  await email();
  await daily();
  const [show] = links('show');
  for (const bad of [{}, { kind: 'bug', title: 'See loonbrowser.com', line: 'More' }, { kind: 'x', title: 'Clock', line: 'More' }]) {
    assert.equal((await press(show, bad)).status, 400);
  }
  assert.equal((await press(show, { kind: 'feature', title: 'Show a clock', line: 'Near the tabs.' })).status, 200);
  await daily();
  assert.deepEqual(await titles(), ['Show a clock']);
});

test('an owner’s email that fails is sent the next day, and an item without an answer goes after 30 days', async () => {
  ai = () => good({ sure: false });
  await email();
  const { send } = env.MAIL;
  env.MAIL.send = async () => { throw new Error('mail is away'); };
  await assert.rejects(daily(), /mail is away/);
  env.MAIL.send = send;
  await daily();
  assert.equal(sent.length, 1);
  sql.exec("UPDATE items SET day = date('now', '-29 days')");
  await daily();
  assert.equal(rows('items').length, 1);
  sql.exec("UPDATE items SET day = date('now', '-30 days')");
  await daily();
  assert.deepEqual(rows('items'), []);
});

// Runs every order of `length` steps, checking after each one, and gives how many orders that was. Orders that begin
// alike share that beginning: the database goes back to a savepoint instead of playing it again.
async function everyOrder(length, model, choices, step, order = []) {
  if (order.length === length) return 1;
  let orders = 0;
  for (const each of choices(model)) {
    sql.exec(`SAVEPOINT step${order.length}`);
    const next = [...order, each];
    orders += await everyOrder(length, await step(each, next, model), choices, step, next);
    sql.exec(`ROLLBACK TO step${order.length}; RELEASE step${order.length}`);
  }
  return orders;
}

// Rule: an item is public only after its summary passed the checks or the owner pressed Show, and only from the next
// daily step. Every order of five of these events runs on the real code.
test('nothing unscreened is public, in every order of five events', async () => {
  const mails = { sure: 'passed', unsure: 'held', leaky: 'lost', private: 'lost' };
  const events = [...Object.keys(mails), 'daily', 'scan', 'show', 'leave'];
  const after = async (event, at, model) => { // The items after the event, worked out from the rule.
    const title = `Item ${'abcde'[at]}`;
    const waiting = model.find((item) => item.state === 'held');
    const path = (act) => `/${act}/${rows('items').find((row) => row.title === waiting.title).token}`;
    const wait = (state) => model.map((item) => item === waiting ? { ...item, state } : item);
    if (mails[event]) {
      ai = () => good({ title: event === 'leaky' ? `${title} for Ada` : title, sure: event !== 'unsure' });
      await email(event === 'private' ? 'Keep this private' : ASK);
      return [...model, { title, state: mails[event] }];
    }
    if (event === 'daily') {
      await daily();
      return model.map((item) => item.state === 'passed' ? { ...item, state: 'public' } : item);
    }
    if (!waiting) return model;
    if (event === 'scan') {
      for (const act of ['show', 'leave']) await get(path(act));
      return model;
    }
    await press(path(event));
    return wait(event === 'show' ? 'passed' : 'lost');
  };
  const orders = await everyOrder(5, [], () => events, async (event, order, model) => {
    const now = await after(event, order.length - 1, model);
    assert.deepEqual((await titles()).sort(), now.filter((item) => item.state === 'public').map((item) => item.title), order.join(', '));
    return now;
  });
  assert.equal(orders, 8 ** 5);
});

// Rule: a browser has at most one vote on an item, its last one, and one network adds at most three browsers' votes to
// an item in a day. Every order of five votes by up to four browsers runs on the real code. Browsers are numbered as
// they first appear, because swapping two of them changes nothing.
test('one vote per browser and three per network on an item, in every order of five votes', async () => {
  const none = { votes: new Map(), counted: new Set(), seen: 0 };
  const choices = ({ seen }) => Array.from({ length: Math.min(seen, 3) + 1 }, (_, who) => [1, -1, 0].map((choice) => [who, choice])).flat();
  const orders = await everyOrder(5, none, choices, async ([who, choice], order, model) => {
    const [votes, counted] = [new Map(model.votes), new Set(model.counted)];
    const allowed = choice === 0 || votes.has(who) || counted.has(who) || counted.size < 3;
    if (choice === 0) votes.delete(who);
    else if (allowed) {
      votes.set(who, choice);
      counted.add(who);
    }
    const answer = await vote('video-window', who, choice);
    const score = [...votes.values()].reduce((sum, each) => sum + each, 0);
    assert.deepEqual([answer.status, await answer.json()], [allowed ? 200 : 429, { score }], JSON.stringify(order));
    assert.equal(rows('votes').length, votes.size, JSON.stringify(order));
    return { votes, counted, seen: Math.max(model.seen, who + 1) };
  });
  assert.equal(orders, 51 * 3 ** 5);
});

test('votes that arrive together keep the limits', async (t) => {
  // Long enough that every vote has begun before the database answers the first.
  const quick = delay;
  delay = () => new Promise((go) => { setTimeout(go, 20); });
  t.after(() => { delay = quick; });
  await Promise.all(Array.from({ length: 10 }, () => vote('video-window', 1, 1)));
  assert.equal(rows('votes').length, 1);
  await Promise.all(Array.from({ length: 10 }, (_, who) => vote('video-window', who + 2, 1)));
  assert.deepEqual((await board()).votes, { 'video-window': 3 });
});

test('a network has 40 votes a day, an IPv6 home is one network, and a new day starts over', async () => {
  const items = Array.from({ length: 15 }, (_, n) => ({ id: `own-${n}`, title: 'One' }));
  const check = globalThis.fetch;
  globalThis.fetch = async (url, options) => url.endsWith('/board.json') ? Response.json({ items }) : check(url, options);
  const home = (n) => ({ ip: ['2001:db8:0:7::' + n, `2001:0db8::7:${n}:0:0:1`][n % 2] });
  for (let n = 0; n < 40; n++) assert.equal((await vote(`own-${n % 14}`, n, 1, home(n + 1))).status, 200, `vote ${n}`);
  assert.equal((await vote('own-14', 99, 1, home(3))).status, 429);
  assert.equal((await vote('own-0', 0, -1, home(3))).status, 200);
  assert.equal((await vote('own-14', 99, 1, { ip: '2001:db8:0:8::1' })).status, 200);
  assert.ok(!stored().includes('2001'));

  const net = rows('limits').find((row) => row.item === 'own-0').net;
  sql.exec("UPDATE today SET day = date('now', '-1 day')");
  await everyMinute();
  assert.deepEqual(rows('limits'), []);
  assert.equal((await vote('own-14', 98, 1, home(3))).status, 200);
  assert.notEqual(rows('limits')[0].net, net);
});

test('a vote needs the site’s own page, the robot check and an item on the board', async () => {
  ai = () => good({ sure: false });
  await email();
  const [{ id }] = rows('items');
  assert.equal((await vote('video-window', 1, 1, { origin: 'https://example.com' })).status, 403);
  assert.equal((await vote('video-window', 1, 1, { token: 'robot' })).status, 403);
  assert.equal((await vote('video-window', 1, 1, { token: '' })).status, 403);
  assert.equal((await vote(id, 1, 1)).status, 404);
  assert.equal((await vote('no-such-item', 1, 1)).status, 404);
  assert.equal((await vote('video-window', 1, 2)).status, 400);
  assert.equal((await vote('video-window', 'x', 1)).status, 400);
  assert.equal((await get('/vote')).status, 405);
  assert.deepEqual(rows('votes'), []);
  const taken = await vote('video-window', 1, 1);
  assert.equal(taken.headers.get('Access-Control-Allow-Origin'), 'https://loonbrowser.com');
  assert.ok(!stored().includes(browser(1)));
});

// Feedback accounts. The intent is LOON-1070's approved plan: an address is proven with a 6-digit code emailed through
// Resend, which lasts 15 minutes and 5 tries; then Loon sends reports with the key it was given, and each one is emailed
// to the owner with Reply-To the person and kept nowhere. Delete My Account leaves no row. Addresses are example.com ones.

const SAM = 'sam@example.com';
const LEE = 'lee@example.com';
const realNow = Date.now;
let minutes = 0; // How far the Worker's clock is moved on.
afterEach(() => { Date.now = realNow; minutes = 0; });
const tick = () => { Date.now = () => realNow() + minutes * 60 * 1000; };

const call = async (path, body, { ip = '192.0.2.1', type = 'application/json' } = {}) => {
  const response = await get(path, { method: 'POST', headers: { 'Content-Type': type, 'CF-Connecting-IP': ip }, body: JSON.stringify(body) });
  return [response.status, await response.json()];
};
const lastCode = (email) => mailed.findLast((one) => one.to[0] === email)?.subject.slice(0, 6);
// The five lines as Loon's feedback window shows and sends them (Feedback.Facts in the app); its picture goes on its own.
const WINDOW_LINES = ['Loon version: 0.1.2', 'macOS version: 26.2', 'Mac: MacBook Air (M1, 2020)', 'This window’s engine: WebKit',
  'This page’s address: https://shop.example.com/checkout?step=2&item=4417'];

async function proven(email, ip) {
  assert.equal((await call('/account/code', { email }, { ip }))[0], 200);
  const [status, { key }] = await call('/account/confirm', { email, code: lastCode(email) });
  assert.equal(status, 200);
  return key;
}

const owned = (email) => ['accounts', 'codes'].flatMap((table) => rows(table).filter((row) => row.email === email).map(() => table));

// Rule: a report reaches the owner's mail only for an address proven by a code, and Delete leaves no row for that
// address. Every order of four of these steps runs on the real code, for two addresses: ask a code, type the emailed
// code, type a wrong one, report or delete as one address with either address's key or a guessed one, and wait 16
// minutes. What should
// happen is worked out from the emails Resend was given, never from the Worker's tables.
test('a report reaches the owner only for an address proven by a code, and Delete leaves no row, in every order of four steps', async () => {
  const who = [SAM, LEE];
  const steps = [
    ...who.flatMap((x) => [['code', x], ['right', x], ['wrong', x]]),
    ...who.flatMap((x) => [...who, 'guess'].flatMap((y) => [['report', x, y], ['delete', x, y]])),
    ['late']
  ];
  const none = { minutes: 0, code: {}, asks: {}, keys: { guess: 'a'.repeat(64) }, account: {} };
  const orders = await everyOrder(4, none, () => steps, async ([act, x, y], order, model) => {
    const next = structuredClone(model);
    minutes = model.minutes;
    tick();
    const [mails, reports] = [mailed.length, sent.length];
    const live = next.code[x] && next.minutes - next.code[x].at < 15 && next.code[x].tries < 5;
    const at = JSON.stringify(order);
    if (act === 'late') {
      next.minutes += 16;
    } else if (act === 'code') {
      const allowed = (next.asks[x] ?? 0) < 3;
      assert.equal((await call('/account/code', { email: x }))[0], allowed ? 200 : 429, at);
      assert.equal(mailed.length, mails + (allowed ? 1 : 0), at);
      if (allowed) {
        next.asks[x] = (next.asks[x] ?? 0) + 1;
        next.code[x] = { digits: lastCode(x), at: next.minutes, tries: 0 };
      }
    } else if (act === 'right' || act === 'wrong') {
      const digits = next.code[x]?.digits ?? '123456';
      const typed = act === 'right' ? digits : String((Number(digits) + 1) % 1e6).padStart(6, '0');
      const [status, body] = await call('/account/confirm', { email: x, code: typed });
      if (!live) {
        assert.equal(status, 410, at);
        delete next.code[x];
      } else if (act === 'wrong') {
        assert.deepEqual([status, body], [400, { error: 'code', left: 4 - next.code[x].tries }], at);
        next.code[x].tries += 1;
      } else {
        assert.equal(status, 200, at);
        assert.match(body.key, /^[0-9a-f]{64}$/);
        next.keys[x] = next.account[x] = body.key;
        delete next.code[x];
      }
    } else {
      const key = next.keys[y];
      const owns = key !== undefined && next.account[x] === key;
      const body = act === 'report' ? { kind: 'bug', text: 'Tabs jump.', lines: [] } : {};
      assert.equal((await call(act === 'report' ? '/report' : '/account/delete', { email: x, key, ...body }))[0], owns ? 200 : 401, at);
      if (act === 'report') {
        assert.equal(sent.length, reports + (owns ? 1 : 0), at);
        if (owns) assert.equal(sent.at(-1).replyTo, x, at);
      } else if (owns) {
        delete next.account[x];
        delete next.code[x];
        assert.deepEqual(owned(x), [], at);
      }
    }
    if (act !== 'report') assert.equal(sent.length, reports, at);
    assert.deepEqual(rows('accounts').map((row) => row.email).sort(), Object.keys(next.account).sort(), at);
    return next;
  });
  assert.equal(orders, 19 ** 4);
});

// Rule: a report carries only the lines Loon sends, which are the ones left ticked. Every set of the window's five lines.
test('a report’s email holds its words and exactly the lines sent, for every set of the five lines', async () => {
  const key = await proven(SAM);
  for (let set = 0; set < 32; set++) {
    sql.exec('DELETE FROM asks');
    const lines = WINDOW_LINES.filter((_, at) => set & (1 << at));
    assert.equal((await call('/report', { email: SAM, key, kind: 'idea', text: 'Show a clock in the sidebar.', lines }))[0], 200);
    const { text, subject, replyTo, from, to, attachments } = sent.at(-1);
    assert.equal(text, lines.length ? `Show a clock in the sidebar.\n\n${lines.join('\n')}\n` : 'Show a clock in the sidebar.\n');
    assert.deepEqual([subject, replyTo, from, to, attachments],
      ['Idea: Show a clock in the sidebar.', SAM, { email: 'feedback@loonbrowser.com', name: 'Loon feedback' }, 'owner@example.com', undefined]);
  }
  assert.equal(rows('asks').length, 1);
  assert.ok(!JSON.stringify(['accounts', 'codes', 'asks', 'items'].map(rows)).includes('clock'));
});

test('the code email comes from support@ through Resend, and its code is kept only as a one-way code', async () => {
  assert.deepEqual(await call('/account/code', { email: ' Sam@Example.com ' }), [200, {}]);
  const [{ from, to, subject, text }] = mailed;
  const digits = subject.slice(0, 6);
  assert.deepEqual([from, to, subject], ['Loon <support@loonbrowser.com>', [SAM], `${digits} is your Loon code`]);
  assert.match(digits, /^\d{6}$/);
  assert.match(text, new RegExp(`^Your Loon code is ${digits}\\. Type it in Loon’s feedback window within 15 minutes\\.`));
  const [row] = rows('codes');
  assert.equal(row.email, SAM);
  assert.ok(!JSON.stringify(rows('codes')).includes(digits));
  const minutesLeft = (row.expires - realNow()) / 60000;
  assert.ok(minutesLeft > 14.9 && minutesLeft <= 15, String(minutesLeft));
});

test('a code lasts 15 minutes and 5 tries, a new code replaces the old one, and a used code is gone', async () => {
  await call('/account/code', { email: SAM });
  const first = lastCode(SAM);
  minutes = 14; tick();
  for (let left = 4; left > 0; left--) assert.deepEqual(await call('/account/confirm', { email: SAM, code: first === '000000' ? '000001' : '000000' }), [400, { error: 'code', left }]);
  assert.equal((await call('/account/confirm', { email: SAM, code: first }))[0], 200);
  assert.deepEqual(rows('codes'), []);
  assert.equal((await call('/account/confirm', { email: SAM, code: first }))[0], 410);

  await call('/account/code', { email: LEE });
  for (let n = 0; n < 5; n++) await call('/account/confirm', { email: LEE, code: lastCode(LEE) === '999999' ? '999998' : '999999' });
  assert.equal((await call('/account/confirm', { email: LEE, code: lastCode(LEE) }))[0], 410);
  assert.deepEqual(rows('codes'), []);

  await call('/account/code', { email: LEE });
  const old = lastCode(LEE);
  await call('/account/code', { email: LEE });
  if (old !== lastCode(LEE)) assert.equal((await call('/account/confirm', { email: LEE, code: old }))[0], 400);
  minutes = 30; tick();
  assert.equal((await call('/account/confirm', { email: LEE, code: lastCode(LEE) }))[0], 410);
  assert.deepEqual(rows('codes'), []);
});

// LOON-1070's approved words: "A code is deleted once used or after 15 minutes." Nothing else need be called.
test('a code nobody types is deleted by the step that runs every minute, once its 15 minutes are over', async () => {
  await call('/account/code', { email: SAM });
  minutes = 14.9; tick();
  await everyMinute();
  assert.deepEqual(rows('codes').map((row) => row.email), [SAM]);
  minutes = 15; tick();
  await everyMinute();
  assert.deepEqual(rows('codes'), []);
});

test('codes are 3 an address, 10 a network and 50 in all a day, and a new day starts over', async () => {
  const ask = (email, n) => call('/account/code', { email }, { ip: `192.0.2.${n}` });
  for (let n = 0; n < 3; n++) assert.equal((await ask(SAM, n))[0], 200);
  const [status, { until }] = await ask(SAM, 9);
  assert.equal(status, 429);
  assert.equal(until, new Date(new Date().setUTCHours(24, 0, 0, 0)).toISOString());
  for (let n = 0; n < 10; n++) assert.equal((await call('/account/code', { email: `p${n}@example.com` }, { ip: '198.51.100.7' }))[0], 200);
  assert.equal((await call('/account/code', { email: 'p10@example.com' }, { ip: '198.51.100.7' }))[0], 429);
  for (let n = 13; n < 50; n++) assert.equal((await ask(`q${n}@example.com`, n))[0], 200);
  assert.equal((await ask('q50@example.com', 50))[0], 429);
  assert.equal((await ask('q51@example.com', 51))[0], 429);
  assert.equal(mailed.length, 50);
  assert.ok(!JSON.stringify(rows('asks')).includes('example.com'));

  sql.exec("UPDATE today SET day = date('now', '-1 day')");
  await everyMinute();
  assert.deepEqual(rows('asks'), []);
  assert.equal((await ask(SAM, 1))[0], 200);
});

// One network must not send a stranger more codes by spelling the address differently.
test('the 3 codes a day are counted for the mailbox, so a +tag gets no more', async () => {
  const spellings = ['sam+1@example.com', 'sam+2@example.com', 'SAM@example.com', 'sam+3@example.com'];
  const answers = [];
  for (const [n, email] of spellings.entries()) answers.push((await call('/account/code', { email }, { ip: `192.0.2.${n}` }))[0]);
  assert.deepEqual(answers, [200, 200, 200, 429]);
  assert.deepEqual(mailed.map((one) => one.to[0]), ['sam+1@example.com', 'sam+2@example.com', 'sam@example.com']);
  assert.equal((await call('/account/code', { email: 'lee+1@example.com' }))[0], 200, 'another mailbox has its own 3');
});

test('reports are 10 an account a day, up to 5,000 characters, with a JPEG of up to 1 MB', async () => {
  const key = await proven(SAM);
  const send = (more) => call('/report', { email: SAM, key, kind: 'bug', text: 'The checkout page stays blank after I press Pay.', ...more });
  const jpeg = (size) => Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(size - 4, 7)]).toString('base64');
  assert.equal((await send({ text: 'x'.repeat(5001) }))[0], 400);
  assert.equal((await send({ text: '   ' }))[0], 400);
  assert.equal((await send({ kind: 'praise' }))[0], 400);
  assert.equal((await send({ lines: ['two\nlines'] }))[0], 400);
  assert.equal((await send({ lines: [...WINDOW_LINES, 'A sixth line'] }))[0], 400);
  assert.equal((await send({ picture: jpeg(1024 * 1024 + 1) }))[0], 400);
  assert.equal((await send({ picture: Buffer.from('a PNG, not a JPEG').toString('base64') }))[0], 400);
  assert.equal((await send({ picture: '' }))[0], 400);
  assert.equal((await send({ picture: jpeg(1000).slice(1) }))[0], 400, 'not whole base64');
  assert.equal((await send({ picture: 42 }))[0], 400);
  // A picture is base64 only, so nothing typed into it can reach the email as text, such as a header line.
  const sneaked = jpeg(3000).slice(0, 40) + '\r\nBcc: lee@example.com\r\n';
  assert.equal((await send({ picture: sneaked + 'A'.repeat((4 - sneaked.length % 4) % 4) }))[0], 400);
  assert.deepEqual(sent, []);

  assert.equal((await send({ text: 'x'.repeat(5000), picture: jpeg(1024 * 1024) }))[0], 200);
  // The picture goes as its bytes: send_email attaches a string as text, so Gmail got base64 named window.jpg.
  assert.deepStrictEqual(sent[0].attachments, [{ content: new Uint8Array(Buffer.from(jpeg(1024 * 1024), 'base64')), filename: 'window.jpg', type: 'image/jpeg', disposition: 'attachment' }]);
  assert.equal(sent[0].subject, `Bug: ${'x'.repeat(59)}…`);
  for (let n = 1; n < 10; n++) assert.equal((await send({ kind: 'other' }))[0], 200);
  assert.equal(sent.at(-1).subject, 'Note: The checkout page stays blank after I press Pay.');
  assert.equal((await send())[0], 429);
  assert.equal(sent.length, 10);
});

// The brief's rule: nothing a person types can add a line to the head of an email. The subject and the addresses are
// the parts that become headers; the words, lines and picture are checked in the tests above.
test('a report cannot add an email header through its subject or its address', async () => {
  const key = await proven(SAM);
  assert.equal((await call('/report', { email: SAM, key, kind: 'bug', text: 'Tabs jump\rBcc: lee@example.com\nmore' }))[0], 200);
  assert.equal(sent.at(-1).subject, 'Bug: Tabs jump Bcc: lee@example.com');
  const before = [mailed.length, sent.length];
  for (const email of ['sam@example.com\r\nBcc: lee@example.com', 'sam@example.com,lee@example.com']) {
    assert.equal((await call('/account/code', { email }))[0], 400, JSON.stringify(email));
    assert.equal((await call('/report', { email, key, kind: 'bug', text: 'Tabs jump' }))[0], 401, JSON.stringify(email));
  }
  assert.deepEqual([mailed.length, sent.length], before);
  assert.deepEqual(rows('codes'), []);
});

test('the account calls take only JSON, and a failed code email keeps no code', async () => {
  assert.equal((await call('/account/code', { email: SAM }, { type: 'application/x-www-form-urlencoded' }))[0], 400);
  assert.equal((await get('/account/code')).status, 400);
  assert.equal((await call('/account/code', { email: 'not an address' }))[0], 400);
  resendUp = false;
  assert.deepEqual(await call('/account/code', { email: SAM }), [503, { error: 'unavailable' }]);
  assert.deepEqual(rows('codes'), []);
  const response = await get('/account/code', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: '{}' });
  assert.equal(response.headers.get('Access-Control-Allow-Origin'), null);
});

test('a second Mac’s proof replaces the first one’s key', async () => {
  const first = await proven(SAM);
  const second = await proven(SAM, '192.0.2.9');
  assert.equal((await call('/report', { email: SAM, key: first, kind: 'idea', text: 'Hi' }))[0], 401);
  assert.equal((await call('/report', { email: SAM, key: second, kind: 'idea', text: 'Hi' }))[0], 200);
  assert.equal(rows('accounts').length, 1);
});
