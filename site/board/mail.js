// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Reads an email for the request board, and checks what the AI wrote about it. Everything here is plain code: the
// email and the AI's answer are both a stranger's words.

// The most text one email may have. A longer one is not cut, because "keep this private" could be in the rest.
const TEXT = 32 * 1024;
// Enough for that text in base64 with its headers and an HTML copy, not counting pictures and other files, which are
// skipped. The free plan allows 10 ms of work for an email.
const RAW = 128 * 1024;
// The largest email that is read at all. Skipping a file costs time too, and past those 10 ms Cloudflare stops the service
// with nothing kept to tell the owner.
const SIZE = 3 * 1024 * 1024;

// The email as { subject, text, words, names, addresses }. text is null when there is none to read or it is too long.
// words is all of it as fold() leaves it, made once because that is slow for a long email.
export async function read(message) {
  const raw = message.rawSize > SIZE ? null : await withoutFiles(message.raw);
  const header = (name) => decodeWords(message.headers.get(name) ?? '').slice(0, 1000);
  const from = ['From', 'Sender', 'Reply-To'].map(header).join(' ') + ' ' + message.from;
  const address = /[^\s<>"(),;:]{1,64}@[^\s<>"(),;:]{1,255}/g;
  const subject = header('Subject');
  const all = raw === null ? null : wording(raw)?.text() ?? null;
  const text = all !== null && all.length <= TEXT ? all : null;
  return {
    subject,
    text,
    words: fold(`${subject}\n${text ?? ''}`),
    names: letters(from.replace(address, ' ')),
    addresses: from.match(address) ?? []
  };
}

export const wantsPrivacy = ({ words }) =>
  /\bkeep (?:this|it|that|my) (?:(?:email|mail|message|note|request|report|letter|all|strictly|completely) )?(?:private|confidential)\b/
    .test(words);

// The email without who wrote it: no quoted mail, signature, address, link, phone number or name. names are the
// sender's own and those the signature or an introduction gave.
export function strip({ subject, text, names }) {
  const { body, signed } = unsigned(text.replace(/^On (?:.{1,200}\n)?.{0,200}wrote:$/gm, '').replace(/^>.*$/gm, ''));
  const introduced = [...body.matchAll(/\b(?:[Mm]y name is|I am|I['’]m|[Tt]his is) (\p{Lu}[\p{L}'’-]*(?: \p{Lu}[\p{L}'’-]*){0,2})/gu)];
  // "This is Loon 0.1.1" introduces no one.
  const found = [...signed, ...introduced.flatMap(([, name]) => letters(name))].filter((name) => fold(name) !== 'loon');
  const all = [...new Set([...names, ...found])];
  const drop = [/(?<![^\s<>"])[^\s<>"@]+@[^\s<>"]+/g, /\b(?:https?:\/\/|www\.)\S+/gi, new RegExp(PHONE, 'g'), new RegExp(STREET, 'gi')];
  const long = all.filter((name) => name.length > 2);
  if (long.length) drop.push(new RegExp(`(?<!\\p{L})(?:${long.join('|')})(?!\\p{L})`, 'giu'));
  const clean = (words) => drop.reduce((left, each) => left.replace(each, '[removed]'), words).trim();
  return { subject: clean(subject), text: clean(body), names: all };
}

const PHONE = /(?:\d[\s().+/-]{0,3}){7,}/;
const STREET = /\b\d+\s+(?:\w+\s+){1,3}(?:street|st|avenue|ave|road|rd|lane|ln|(?<!google )drive|dr|boulevard|blvd|court|ct)\b/i;
const LINK = /:\/\/|\bwww\b|[a-z0-9]\.[a-z]{2,}|\bdot\s+(?:com|net|org|io|dev|me|co|app)\b/i;

// One line of the public list with its typography made plain, or null when it is not fit to show: too long, a link, an
// address, a phone number, or any character beyond the plain ones, which look-alike letters and hidden marks need.
export function fit(words, most) {
  if (typeof words !== 'string') return null;
  const line = words.replace(/[‘’]/g, "'").replace(/[“”]/g, '"').replace(/[‐-―]/g, '-').replace(/…/g, '...')
    .replace(/\s+/g, ' ').trim();
  if (!line || line.length > most || !/^[ -~⌘⌥⇧⌃]+$/.test(line) || /[<>@[\]]/.test(line)) return null;
  return [PHONE, STREET, LINK].some((each) => each.test(line)) ? null : line;
}

// Whether the summary holds any part of the sender's name or address, or six words in a row from the email.
export function tells(summary, { words, names, addresses }) {
  const list = fold(summary).split(' ');
  const joined = list.join('');
  const holds = (part) => list.some((word) => part.length < 3 ? word === part || word === `${part}s` : word.startsWith(part))
    || (part.length > 4 && joined.includes(part));

  // The last label of a domain, such as com or in, names nobody and is in ordinary sentences.
  const pieces = addresses.flatMap((address) => {
    const [mailbox, domain] = address.split('@');
    return [mailbox, ...domain.split('.').slice(0, -1)];
  });
  // O'Neil is both "oneil" and "neil".
  const parts = [...names, ...pieces].flatMap((piece) => [...piece.split(/['’]/), piece].flatMap((each) => [...fold(each).split(' '), squeeze(each)]));
  if (parts.some((part) => part.length > 1 && holds(part))) return true;

  // "grace" in gracehopper1906@.
  const run = pieces.map(squeeze);
  if (list.some((word) => word.length > 2 && !ORDINARY.has(word) && run.some((piece) => piece.includes(word)))) return true;

  return list.some((_, at) => at + 6 <= list.length && ` ${words} `.includes(` ${list.slice(at, at + 6).join(' ')} `));
}

// Words so ordinary that finding them inside a mailbox name, such as "and" in alexandra, says nothing about it.
const ORDINARY = new Set(['all', 'and', 'any', 'are', 'but', 'can', 'for', 'has', 'her', 'his', 'look', 'loon', 'mail', 'not', 'one', 'out', 'the']);

// Lower-case words with single spaces, the same for "Zoë's" and "zoes".
function fold(words) {
  return words.normalize('NFKD').replace(/[\p{M}\p{Cf}'’‘`]/gu, '').toLowerCase()
    .replace(/[øłßæœđðþı]/g, (letter) => PLAIN[letter]).replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
}
const PLAIN = { ø: 'o', ł: 'l', ß: 'ss', æ: 'ae', œ: 'oe', đ: 'd', ð: 'd', þ: 'th', ı: 'i' };
const squeeze = (words) => fold(words).replaceAll(' ', '');
const letters = (words) => words.match(/\p{L}[\p{L}\p{M}'’]*/gu) ?? [];

// Takes the signature off the end, and gives the names in it.
function unsigned(text) {
  const lines = text.split('\n').map((line) => line.trim());
  const isName = (line) => /^\p{Lu}[\p{L}'’.-]*(?: \p{Lu}[\p{L}'’.-]*){0,3}$/u.test(line);
  const signed = [];
  const cut = (at, name) => ({ body: lines.slice(0, at).join('\n'), signed: [...signed, ...letters(name)] });
  const after = (at) => lines.slice(at + 1).find((line) => line) ?? '';

  const mark = lines.indexOf('--');
  if (mark >= 0) return cut(mark, after(mark));
  const full = lines.flatMap((line, at) => line && !/^sent from my /i.test(line) ? [at] : []);
  for (const at of full.slice(-12)) {
    const closing = /^(?:(?:many |with )?thanks|thank you|thx|cheers|(?:best|kind|warm) regards|best wishes|best|regards|sincerely|yours|love)\b[\s,.!-]*/i.exec(lines[at]);
    const rest = closing && lines[at].slice(closing[0].length);
    if (!closing || (rest && !isName(rest))) continue;
    const name = rest || after(at);
    const size = /[.?!]$/.test(name) ? 9 : name.split(' ').length;
    // "Thank you!" can also open an email, or stand above one more request.
    const asked = lines.slice(0, at).some((line) => line && !GREETING.test(line));
    if (asked && !full.some((line) => line > at && isSentence(lines[line]))) return cut(at, isName(name) || size < 4 ? name : '');
    if (isName(name) || size === 1) signed.push(...letters(name));
  }
  const last = full.length > 1 ? full.at(-1) : -1;
  if (last > 0 && (/^[-–—]\s*\p{L}/u.test(lines[last]) || (isName(lines[last]) && lines[last].split(' ').length < 3))) return cut(last, lines[last]);
  return { body: lines.join('\n'), signed };
}

const GREETING = /^(?:hi|hello|hey|dear|good (?:morning|afternoon|evening))\b[,.!]?(?:\s+\S+){0,3}$/i;
// The lines of a signature are mostly capitals and numbers: "Analyst at Engines Ltd".
const isSentence = (line) => /[?!]$/.test(line) || (line.match(/(?<!\S)\p{Ll}/gu) ?? []).length > 2;

// The raw email, one character for each byte, without the contents of its pictures and other files. Text can follow a
// picture of many megabytes. null when what is left is too long.
async function withoutFiles(stream) {
  const reader = stream.getReader();
  let [raw, seen, skipping, before] = ['', 0, false, 0];
  for (;;) {
    const { done, value } = await reader.read();
    if (done) return raw.replaceAll('\r\n', '\n');
    let at = 0;
    while (at < value.length) {
      if (skipping) {
        // To the next line that starts with "-", as each boundary does. A file in base64 has no other "-".
        const dash = value.indexOf(45, at);
        if (dash < 0) break;
        at = dash + 1;
        if ((dash ? value[dash - 1] : before) !== 10) continue;
        [skipping, at] = [false, dash];
      }
      const piece = value.subarray(at, at + 8192);
      raw += String.fromCharCode.apply(null, piece);
      at += piece.length;
      const file = fileIn(raw, seen);
      if (file) {
        at -= raw.length - file;
        [raw, seen, skipping] = [raw.slice(0, file), file - 2, true];
      } else {
        seen = Math.max(seen, raw.length - 4096); // Longer headers than that make the file count as text.
      }
      if (raw.length > RAW) {
        await reader.cancel();
        return null;
      }
    }
    if (value.length) before = value.at(-1);
  }
}

// Where the contents of the first file after seen start.
function fileIn(raw, seen) {
  const part = /\n(--[^\r\n]+)\r?\n((?:[^\r\n][^\n]*\n){1,40})\r?\n/g;
  part.lastIndex = seen;
  for (let found; (found = part.exec(raw)); part.lastIndex -= 2) {
    const [whole, boundary, head] = found;
    // Declared, so not an email's text about emails.
    if (headers(head).file && raw.slice(0, found.index).includes(boundary.slice(2).trim())) return found.index + whole.length;
  }
  return 0;
}

// What a MIME entity's headers say. file is true for all but an email's own text.
function headers(head) {
  const flat = head.replace(/\r/g, '').replace(/\n[ \t]+/g, ' ');
  const header = (name) => new RegExp(`^${name}:(.*)$`, 'im').exec(flat)?.[1].trim() ?? '';
  const full = header('Content-Type') || 'text/plain';
  const type = full.split(';')[0].trim().toLowerCase();
  const option = (name) => new RegExp(`;\\s*${name}=(?:"([^"]*)"|([^;\\s]*))`, 'i').exec(full)?.slice(1).find(Boolean);
  const several = type.startsWith('multipart/');
  const named = /;\s*name\*?[\d*]*=/i.test(full) || /^attachment|filename/i.test(header('Content-Disposition'));
  return { type, option, several, coding: header('Content-Transfer-Encoding').toLowerCase(), file: !several && (named || !/^text\/(?:plain|html)$/.test(type)) };
}

// The words of a MIME entity as { html, text() }, or null when it has none. text() is null when they cannot be read.
function wording(entity, depth = 0) {
  const gap = entity.startsWith('\n') ? 0 : entity.indexOf('\n\n');
  const { type, option, several, coding, file } = headers(gap < 0 ? entity : entity.slice(0, gap));
  // Kept with the line break before it, which a boundary on its first line needs.
  const body = gap < 0 ? '' : entity.slice(gap && gap + 1);
  if (file) return null;
  if (!several) {
    const html = type === 'text/html';
    const plain = () => decode({ charset: option('charset'), coding, body: body.slice(1) });
    return { html, text: html ? () => untag(plain()) : plain };
  }
  const boundary = option('boundary');
  if (!boundary || depth > 4) return { html: false, text: () => null };
  const pieces = body.split(`\n--${boundary}`).slice(1);
  const end = pieces.findIndex((piece) => piece.startsWith('--'));
  const parts = pieces.slice(0, end < 0 ? undefined : end).map((piece) => wording(piece.slice(piece.indexOf('\n') + 1), depth + 1)).filter(Boolean);
  if (!parts.length) return null;
  // The same words twice, so one is enough.
  if (type === 'multipart/alternative') return parts.find((part) => !part.html && part.text()?.trim()) ?? parts.at(-1);
  return {
    html: parts.some((part) => part.html),
    text: () => {
      const all = parts.map((part) => part.text());
      return all.includes(null) ? null : all.join('\n');
    }
  };
}

function decode({ charset, coding, body }) {
  if (coding === 'base64') return bytes(atob(body.replace(/[^A-Za-z0-9+/]/g, '')), charset);
  return bytes(coding === 'quoted-printable' ? unquote(body.replace(/=[ \t]*\n/g, '')) : body, charset);
}

const unquote = (body) => body.replace(/=([0-9a-f]{2})/gi, (_, hex) => String.fromCharCode(parseInt(hex, 16)));

function bytes(raw, charset = 'utf-8') {
  // A loop, because Uint8Array.from takes a quarter of the free plan's 10 ms on a long email.
  const list = new Uint8Array(raw.length);
  for (let at = 0; at < raw.length; at++) list[at] = raw.charCodeAt(at);
  try {
    return new TextDecoder(charset).decode(list);
  } catch {
    return new TextDecoder().decode(list);
  }
}

// "=?utf-8?B?...?=" in a header.
function decodeWords(header) {
  return header.replace(/\?=\s+=\?/g, '?==?').replace(/=\?([^?]+)\?([bq])\?([^?]*)\?=/gi, (_, charset, coding, body) => {
    try {
      return bytes(coding.toLowerCase() === 'b' ? atob(body) : unquote(body.replaceAll('_', ' ')), charset);
    } catch {
      return ' ';
    }
  });
}

// The text of an HTML email, or null when it has a code this does not know, which could hide a word from the checks.
function untag(html) {
  const seen = html.split(/<(?=\/?(?:style|script)\b)/i).filter((piece) => !/^(?:style|script)\b/i.test(piece)).join('<');
  let known = true;
  const text = seen.replace(/<(?:br|\/p|\/div|\/li|\/tr|\/h\d)\b[^<>]*>/gi, '\n')
    // These can stand inside a word.
    .replace(/<\/?(?:a|b|i|u|s|em|strong|span|font|wbr)\b[^<>]*>/gi, '').replace(/<[^<>]*>/g, ' ')
    .replace(/&(?:#(\d+);?|#x([0-9a-f]+);?|([a-z][a-z0-9]*);)/gi, (_, decimal, hex, name) => {
      const mark = name ? named(name) : numbered(decimal ? Number(decimal) : parseInt(hex, 16));
      known &&= mark !== undefined;
      return mark;
    });
  return known ? text.replace(/[^\S\n]+/g, ' ').trim() : null;
}

function numbered(code) {
  // Browsers read 128 to 159 as Windows characters: 146 is ’.
  if (code > 127 && code < 160) return bytes(String.fromCharCode(code), 'windows-1252');
  return code > 0 && code < 0x110000 ? String.fromCodePoint(code) : ' ';
}

const MARKS = {
  nbsp: ' ', ensp: ' ', emsp: ' ', thinsp: ' ', amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", lsquo: '‘', rsquo: '’', sbquo: '‚',
  ldquo: '“', rdquo: '”', bdquo: '„', laquo: '«', raquo: '»', ndash: '–', mdash: '—', hellip: '…', bull: '•', middot: '·', shy: '\u00ad',
  zwj: '\u200d', zwnj: '\u200c', copy: '©', reg: '®', trade: '™', deg: '°', times: '×', rarr: '→', larr: '←', euro: '€', pound: '£', szlig: 'ß',
  iexcl: '¡', iquest: '¿'
};
const ACCENTS = { acute: '\u0301', grave: '\u0300', circ: '\u0302', uml: '\u0308', tilde: '\u0303', cedil: '\u0327', ring: '\u030a', caron: '\u030c' };
function named(name) {
  if (Object.hasOwn(MARKS, name)) return MARKS[name];
  const [, letter, accent] = /^([a-z])([a-z]+)$/i.exec(name) ?? [];
  if (Object.hasOwn(ACCENTS, accent ?? '')) return (letter + ACCENTS[accent]).normalize();
  return { oslash: 'ø', Oslash: 'Ø', aelig: 'æ', AElig: 'Æ', oelig: 'œ', OElig: 'Œ' }[name];
}
