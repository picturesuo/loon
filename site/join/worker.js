// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The service behind the site's Sign up tab, a Cloudflare Worker at join.loonbrowser.com. POST /join adds an email
// to the list and POST /leave deletes it. docs/privacy.md promises that the list keeps only the email, so nothing
// here logs a request or stores anything else about it.

const SITE = 'https://loonbrowser.com';
const JOINS_PER_DAY = 1000;

// What the HTML standard lets an email field hold, with a dot in the domain. It allows no comma, quote or angle
// bracket, so an address cannot add another recipient when the list is pasted into Bcc.
const EMAIL = /^[a-z0-9.!#$%&'*+/=?^_`{|}~-]+@(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9][a-z0-9-]{0,61}[a-z0-9]$/i;

export default {
  async fetch(request, env) {
    const { pathname } = new URL(request.url);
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
      return await act(env.DB, email);
    } catch {
      return answer(503, 'That didn’t work. Try again.');
    }
  }
};

async function join(db, email) {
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

async function leave(db, email) {
  await db.prepare('DELETE FROM people WHERE email = ?1').bind(email).run();
  return answer(200, 'You’re off the list. Your email is deleted.');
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
