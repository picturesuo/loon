// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The intent is the approved plan for outside pull requests: the Sign-off check passes a pull request only when every
// commit between its base and head carries a Signed-off-by line, as CONTRIBUTING.md asks. This is a bounded check of
// scripts/check-signoff.sh in a real git repository: every sequence of up to 3 commits on top of an unsigned base,
// each commit one of the kinds below, with whether that kind is signed off typed by hand.
//   node --test scripts/check-signoff.test.mjs

import assert from 'node:assert/strict';
import { spawnSync, execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, test } from 'node:test';
import { fileURLToPath } from 'node:url';

const script = fileURLToPath(new URL('check-signoff.sh', import.meta.url));
const sign = 'Signed-off-by: Ada Lovelace <ada@example.com>';

const kinds = [
  { name: 'signed', signed: true, body: `Adds a thing.\n\n${sign}` },
  { name: 'signed-among-trailers', signed: true, body: `Adds a thing.\n\nCo-authored-by: Bo <bo@example.com>\n${sign}` },
  { name: 'unsigned', signed: false, body: 'Adds a thing.' },
  { name: 'sign-off-above-the-end', signed: false, body: `${sign}\n\nThe line above is not in the last paragraph.` },
  { name: 'sign-off-without-email', signed: false, body: 'Adds a thing.\n\nSigned-off-by: Ada Lovelace' },
  { name: 'unsigned-merge', signed: false, merge: true, body: 'Merge branch side.' },
];

const repo = mkdtempSync(join(tmpdir(), 'loon-signoff-'));
after(() => rmSync(repo, { recursive: true, force: true }));

const env = {
  ...process.env,
  GIT_AUTHOR_NAME: 'Ada Lovelace', GIT_AUTHOR_EMAIL: 'ada@example.com',
  GIT_COMMITTER_NAME: 'Ada Lovelace', GIT_COMMITTER_EMAIL: 'ada@example.com',
  GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1',
};
const git = (...args) => execFileSync('git', args, { cwd: repo, env, encoding: 'utf8' }).trim();

git('init', '-q');
const tree = git('write-tree');
const commit = (message, ...parents) =>
  git('commit-tree', tree, ...parents.flatMap((p) => ['-p', p]), '-m', message);
// The base itself is unsigned, so a check that read past BASE would fail every case.
const base = commit('base, unsigned');
const side = commit(`side\n\n${sign}`, base);

function* sequences(length) {
  if (length === 0) { yield []; return; }
  for (const rest of sequences(length - 1)) for (const kind of kinds) yield [...rest, kind];
}

test('passes exactly the pull requests whose every commit is signed off, for every sequence of up to 3 commits', () => {
  for (let length = 0; length <= 3; length++) {
    for (const sequence of sequences(length)) {
      let head = base;
      const unsigned = [];
      sequence.forEach((kind, i) => {
        const subject = `c${i}-${kind.name}`;
        head = kind.merge ? commit(`${subject}\n\n${kind.body}`, head, side) : commit(`${subject}\n\n${kind.body}`, head);
        if (!kind.signed) unsigned.push(subject);
      });
      const run = spawnSync('bash', [script, base, head], { cwd: repo, env, encoding: 'utf8' });
      const label = sequence.map((k) => k.name).join(', ') || 'no commits';
      assert.equal(run.status, unsigned.length === 0 ? 0 : 1, `${label}: ${run.stdout}${run.stderr}`);
      const listed = run.stdout.split('\n').filter((l) => l.startsWith('not signed off: ')).map((l) => l.split(' ')[4]);
      assert.deepEqual(listed.sort(), unsigned.sort(), label);
    }
  }
});
