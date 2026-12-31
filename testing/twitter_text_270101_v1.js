// Created: 2027-01-01
// Purpose: Derive the Swift tables of XTextLength from twitter-text 3.1.0, and write texts with its weighted length.
// Dependencies: node, and a directory where `npm install twitter-text@3.1.0` was run
// Test Status: its output is compared with TextMetrics by XLengthTests and testing/x_length_fuzz_270101_v1.swift
// Usage: node testing/twitter_text_270101_v1.js <directory> tables > Sources/OhMyTweetDeckCore/TwitterTextTables.swift
//        node testing/twitter_text_270101_v1.js <directory> normalization > Sources/OhMyTweetDeckCore/UnicodeNormalizationTables.swift
//        node testing/twitter_text_270101_v1.js <directory> corpus > Tests/OhMyTweetDeckCoreTests/x-lengths.json
//        node testing/twitter_text_270101_v1.js <directory> fuzz <seed> <count>   (one JSON pair per line)
//        node testing/twitter_text_270101_v1.js <directory> characters <first code point> <count>
//        node testing/twitter_text_270101_v1.js <directory> emoji   (how many current emoji it counts as one)
const path = require('path');
const [, , root, mode, seedArgument, countArgument] = process.argv;
const modules = path.resolve(root, 'node_modules');
const version = require(path.join(modules, 'twitter-text/package.json')).version;
if (version !== '3.1.0') throw new Error('expected twitter-text 3.1.0, found ' + version);
// Under node, require('punycode') is node's own 2.x and not the 1.4.1 that twitter-text declares.
const Module = require('module'), loadModule = Module._load;
Module._load = function (name, ...rest) {
  return loadModule.call(this, name === 'punycode' ? path.join(modules, 'punycode/punycode.js') : name, ...rest);
};
if (require('punycode').version !== '1.4.1') throw new Error('expected punycode 1.4.1');
const load = name => { const m = require(path.join(modules, name)); return m.default || m; };
const rule = name => load('twitter-text/dist/regexp/' + name);
const { parseTweet } = require(path.join(modules, 'twitter-text'));
const emoji = load('twemoji-parser/dist/lib/regex');

const topLevel = name => rule(name).source.replace(/^\(\?:\(\?:/, '').split(')(?=')[0].split('|');
const generic = topLevel('validGTLD'), country = topLevel('validCCTLD');

// UTF-16 units that `source` matches in full, with the case folding extractUrl uses (no u flag).
const units = source => {
  const whole = new RegExp('^(?:' + source + ')$', 'i'), ranges = [];
  for (let u = 0; u <= 0xffff; u++) {
    if (!whole.test(String.fromCharCode(u))) continue;
    const last = ranges[ranges.length - 1];
    if (last && last[1] === u - 1) last[1] = u; else ranges.push([u, u]);
  }
  return ranges;
};
const classes = {
  preceding: units(rule('validUrlPrecedingChars').source.replace('|^', '')),
  domain: units(rule('validDomainChars').source),
  asciiDomain: units('[\\-a-z0-9' + rule('latinAccentChars').source + ']'),
  path: units(rule('validGeneralUrlPathChars').source),
  pathEnding: units(rule('validUrlPathEndingChars').source),
  query: units(rule('validUrlQueryChars').source),
  queryEnding: units(rule('validUrlQueryEndingChars').source),
};

// The pattern for ICU: surrogate pairs become code points, because ICU matches code points.
function emojiPattern() {
  const point = (h, l) => 0x10000 + ((parseInt(h, 16) - 0xd800) << 10) + parseInt(l, 16) - 0xdc00;
  const icu = n => '\\x{' + n.toString(16).toUpperCase() + '}';
  const pattern = emoji.source
    .replace(/\\u(d8[0-9a-f]{2})\[((?:\\ud[c-f][0-9a-f]{2}-?)+)\]/g, (_, h, set) =>
      '[' + set.replace(/\\u(d[c-f][0-9a-f]{2})/g, (_, l) => icu(point(h, l))) + ']')
    .replace(/\\u(d[89ab][0-9a-f]{2})\\u(d[c-f][0-9a-f]{2})/g, (_, h, l) => icu(point(h, l)))
    .replace(/\\u([0-9a-f]{4})/g, (_, u) => icu(parseInt(u, 16)))
    .replace(/[^\x20-\x7e]/g, c => icu(c.charCodeAt(0)));
  if (/\\u|\{D[89A-F]..\}/.test(pattern)) throw new Error('emoji pattern not converted');
  return pattern;
}

const wrap = (items, separator) => items.reduce((lines, item) => {
  if ((lines[lines.length - 1] + item).length > 100) lines.push('');
  lines[lines.length - 1] += item + separator;
  return lines;
}, ['']);
const words = items => wrap(items, ' ').map((l, i, a) => '        ' + (i < a.length - 1 ? l + '\\' : l.trimEnd())).join('\n');

// What NFC needs, read off node's own normalize().
function normalization() {
  const hex = s => [...s].map(c => c.codePointAt(0).toString(16).toUpperCase());
  const composed = [], replaced = [], marks = [];
  for (let point = 0; point <= 0x10ffff; point++) {
    if ((point >= 0xd800 && point <= 0xdfff) || (point >= 0xac00 && point <= 0xd7a3)) continue;
    const c = String.fromCodePoint(point), parts = c.normalize('NFD');
    if (parts === c) {
      if ((c + '\u0334').normalize('NFD') !== c + '\u0334' || ('\u0345' + c).normalize('NFD') !== '\u0345' + c) marks.push(c);
    } else if (c.normalize() === c) {
      const last = [...parts].pop(), first = parts.slice(0, -last.length).normalize();
      if ([...first].length !== 1 || (first + last).normalize() !== c) throw new Error('no pair composes ' + hex(c));
      composed.push(`${hex(first)}+${hex(last)}=${hex(c)}`);
    } else replaced.push(`${hex(c)}=${hex(parts).join('+')}`);
  }
  // Marks of a lower class move in front of those of a higher one; only the order of classes matters.
  const movesBefore = (a, b) => (b + a).normalize('NFD') === a + b;
  const classes = [];
  for (const mark of marks) {
    let i = 0;
    while (i < classes.length && movesBefore(classes[i][0], mark)) i++;
    if (i < classes.length && !movesBefore(mark, classes[i][0])) classes[i].push(mark); else classes.splice(i, 0, [mark]);
  }
  const ranges = classes.map(members => members.map(c => c.codePointAt(0)).reduce((list, point) => {
    const last = list[list.length - 1];
    if (last && last[1] === point - 1) last[1] = point; else list.push([point, point]);
    return list;
  }, []).map(([a, b]) => (a === b ? [a] : [a, b]).map(n => n.toString(16).toUpperCase()).join('-')).join(','));
  console.log(`// Generated by testing/twitter_text_270101_v1.js from the Unicode ${process.versions.unicode} data of node. Do not edit.
//
// Copyright 1991-2026 Unicode, Inc. Licensed under the Unicode License v3
// (https://www.unicode.org/license.txt). License text: Resources/ThirdPartyNotices.txt

enum UnicodeNormalizationTables {
    /// first+second=composed
    static let composed = """
${words(composed)}
        """

    /// Characters that NFC never keeps: character=replacement
    static let replaced = """
${words(replaced)}
        """

    /// Combining marks, one word for each combining class, lowest class first.
    static let marks = """
${words(ranges)}
        """
}`);
}

function tables() {
  const hex = n => '0x' + n.toString(16).toUpperCase();
  const all = [...generic, ...country];
  const ascii = all.filter(t => /^[a-z]+$/.test(t)), other = all.filter(t => !/^[a-z]+$/.test(t));
  if (all.some(t => /[^a-z\u0080-\uffff]/.test(t))) throw new Error('a TLD is not made of plain letters');
  for (const t of other) if (ascii.includes(t.match(/^[a-z]*/)[0])) throw new Error(t + ' starts with a TLD of its own');
  const folds = [];
  for (const letter of new Set(other.join('').replace(/[a-z]/g, ''))) {
    const same = new RegExp('^' + letter + '$', 'i');
    for (let u = 0; u <= 0xffff; u++) {
      if (String.fromCharCode(u) !== letter && same.test(String.fromCharCode(u))) folds.push([u, letter.charCodeAt(0)]);
    }
  }
  if (new Set(folds.map(f => f[0])).size !== folds.length) throw new Error('two TLD letters fold to each other');

  const list = items => wrap(items, ', ').map(l => '        ' + l.trimEnd()).join('\n');
  const parts = emojiPattern().split('|').map((p, i, a) => i < a.length - 1 ? p + '|' : p);
  const patternLines = wrap(parts, '').map((l, i, a) => '        ' + l + (i < a.length - 1 ? '\\#' : '')).join('\n');

  console.log(`// Generated by testing/twitter_text_270101_v1.js from twitter-text 3.1.0. Do not edit.
//
// Copyright 2018 Twitter, Inc.
// Licensed under the Apache License, Version 2.0
// http://www.apache.org/licenses/LICENSE-2.0
// The emoji pattern is from twemoji-parser 11.0.2. Copyright Twitter Inc. Licensed under MIT.
// Changed from the original: the regular expressions are rewritten as lists of UTF-16 units and
// as an ICU pattern. License texts: Resources/ThirdPartyNotices.txt

enum TwitterTextTables {
    typealias Units = [ClosedRange<UInt16>]
${Object.entries(classes).map(([name, ranges]) => `
    static let ${name}: Units = [
${list(ranges.map(([a, b]) => hex(a) + '...' + hex(b)))}
    ]`).join('\n')}

    static let latinTopLevel = """
${words(ascii)}
        """

    /// In the order twitter-text tries them.
    static let otherTopLevel = """
${words(other)}
        """

    /// Letters that match a letter of \`otherTopLevel\` when case is ignored.
    static let folds: [UInt16: UInt16] = [
${list(folds.map(([a, b]) => hex(a) + ': ' + hex(b)))}
    ]

    static let emoji = #"""
${patternLines}
        """#
}`);
}

let state = +seedArgument || 1;
const random = () => {
  state |= 0; state = state + 0x6D2B79F5 | 0;
  let t = Math.imul(state ^ state >>> 15, 1 | state);
  t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t;
  return ((t ^ t >>> 14) >>> 0) / 4294967296;
};
const below = n => Math.floor(random() * n);
const pick = list => list[below(list.length)];
const many = (most, make) => Array.from({ length: below(most + 1) }, make).join('');
// Calls the maker whose share of 100 the draw falls in.
const choose = (...options) => {
  let draw = random() * 100;
  for (const [share, make] of options) { draw -= share; if (draw < 0) return make(); }
  return options[0][1]();
};
// Units at and next to the edges of every class are where a port goes wrong.
const edges = [...new Set(Object.values(classes).flat().flatMap(([a, b]) => [a - 1, a, b, b + 1]))]
  .filter(u => u >= 0 && u <= 0xffff && !(u >= 0xd800 && u <= 0xdfff)).map(u => String.fromCharCode(u));
const blocks = [[0, 0x7f], [0x80, 0x24f], [0x300, 0x36f], [0x370, 0x5ff], [0x600, 0x1fff], [0x2000, 0x2bff],
  [0x3000, 0x30ff], [0x4e00, 0x9fff], [0xac00, 0xd7a3], [0xe000, 0xffff], [0x1d400, 0x1d7ff], [0x1f000, 0x1faff],
  [0x20000, 0x2ffff], [0xe0000, 0xe01ef]];
const anything = () => { const [a, b] = pick(blocks); return String.fromCodePoint(a + below(b - a + 1)); };
const letter = () => String.fromCharCode(97 + below(26));
const word = () => letter() + many(8, letter);
const odd = () => random() < .5 ? pick(edges) : anything();
const anyCase = s => random() < .85 ? s : [...s].map(c => random() < .5 ? c.toUpperCase() : c).join('');
const label = () => choose([50, word], [10, () => word() + pick('-_') + word()], [10, () => word() + odd()],
  [8, () => odd() + word()], [6, () => '한글日本'.slice(0, 1 + below(4))], [4, () => 'xn--' + word()],
  [4, () => word().repeat(1 + below(12))], [3, () => '日'.repeat(1 + below(60))],
  [5, () => pick(['-a', 'a-', '_a', 'a_', '-', '_', 'a__b', '1', 'é'])]);
const top = () => anyCase(choose([30, () => 'com'], [20, () => pick(generic)], [25, () => pick(country)],
  [5, () => 'xn--' + word()], [10, word], [10, () => pick(generic) + pick(country)]));
const domain = () => many(3, () => label() + '.') + label() + '.' + top();
const pathPart = () => choose([45, word], [15, () => pick("!*';:=+,.$/%#[]-–_~@|&")], [8, () => '(' + word() + ')'],
  [6, () => '(' + many(1, word) + '(' + word() + ')' + many(1, word) + ')'], [6, () => pick('()')], [10, odd], [10, () => '/']);
const query = () => '?' + many(5, () => choose([70, word], [24, () => pick("!?*'@();:&=+$/%#[]-_.,~|")], [6, odd]));
const url = () => (random() < .5 ? anyCase(pick(['http://', 'https://'])) : '') + (random() < .1 ? anyCase('t.co') : domain())
  + (random() < .1 ? ':' + many(5, () => below(10)) : '') + (random() < .5 ? '/' + many(6, pathPart) : '')
  + (random() < .05 ? '/' + word().repeat(8) : '') + (random() < .25 ? query() : '');
const emojis = ['👍', '👍🏽', '👨‍👩‍👧‍👦', '👩🏽‍💻', '🏳️‍🌈', '🇰🇷', '🇰', '🇽🇽', '🏴󠁧󠁢󠁥󠁮󠁧󠁿', '🫠', '☺', '☺️', '☺\ufe0e', '✔', '⭐', '1️⃣', '1⃣', '#️⃣', '*️⃣',
  '❤️‍🔥', '🧑‍🚀', '\ufe0f', '\ufe0e', '\u200d', '🏽', '™', '™️', '🕵🏽‍♂️', '👁‍🗨'];
const marks = () => pick(['e', 'a', '한', '\u1112', 'ก', 'क', 'ا', 'o', 'Å', '가']) + many(4, () => String.fromCodePoint(
  pick([0x300, 0x301, 0x308, 0x323, 0x327, 0x345, 0x1161, 0x11a8, 0x5b0, 0x64e, 0x93c, 0x3099]) + below(3)));
const piece = () => choose([40, url], [15, () => pick(emojis) + many(1, () => pick(emojis))], [10, marks], [15, odd], [10, word],
  [10, () => many(4, odd)]);
const text = () => many(6, () => piece() + pick([' ', ' ', '\n', '', '', '、', '。', ':', '/', '@', '.']));
// Escaped, so that no editor or tool can normalise the texts.
const escaped = c => '\\u' + c.charCodeAt(0).toString(16).padStart(4, '0');
const line = t => JSON.stringify([t, parseTweet(t).weightedLength]).replace(/[^\x20-\x7e]/g, escaped);

const chosen = [
  '', ' ', 'hello', '안녕하세요', '日本語', 'ไทย', 'مرحبا', 'é', 'e\u0301', '\u1112\u1161\u11ab', 'ﬁ', '—…“”', '\u2010', '\u2028', '\u10ff\u1100',
  'example.com', 'EXAMPLE.COM', 'https://example.com/' + 'long'.repeat(60), 'https://example.com.', 'http://example.com:8080/a',
  'https://example.invalidtld', 'README.md v1.2 node.js main.swift e.g. a.b', 'me@example.com', 'mailto:me@example.com', '@example.com',
  '#example.com', '$example.com', '-example.com', '/example.com', 'aexample.com/x?y=z', 'naver.com에서', '네이버naver.com에서', '한국.com',
  '가나.한국', '가나.한국/path', 'https://例え.jp/x', 'https://example.com/안녕', 'https://example.com/привет', 'ftp://example.com',
  'http://localhost:3000', 'http://127.0.0.1/x', 'https://example.com/(paren)', 'https://example.com/(a(b)c)', 'https://example.com/(a',
  '(https://example.com)', 'https://example.com/a,b.', 'https://example.com?x=1&y=', 'example.com?x=1', 'https://t.co/abc',
  'https://t.co/abc/def', 'https://t.co/abc한글', 'http://t.co/' + 'a'.repeat(40), 'http://t.co/' + 'a'.repeat(41), 't.co/' + 'a'.repeat(41),
  'http://' + 'a'.repeat(63) + '.com', 'http://' + 'a'.repeat(64) + '.com', 'http://' + '日'.repeat(56) + '.com',
  'http://' + '日本'.repeat(30) + '.com', 'https://example.com/' + 'a'.repeat(4096), 'http://xn--日.com', 'http://xn--a.com日.한국',
  'xn--3e0b707e.xn--3e0b707e', 'a.comb한.a.com', 'a.com한.a.com/x', 'http://a_b.example.com', 'http://example_a.com', 'http://-a.com',
  'http://a-.com', 'http://www.xn--80abe5aohbnkjb.xn--p1ai/', 'ПРИМЕР.РФ', 'http://пример.рф', 'გამარჯობა.გე', '😀example.com', '😀.com',
  'example.com😀', 'a.com b.com c.com', 'a.com,b.com', 'a.com/b.com', 'a.comb.com', 'http://a.com\u200e', '\u202ahttp://a.com',
  ...emojis, ...emojis.map(e => 'a' + e + 'b'), '👍👍🏽👍', '👨‍👩‍👧‍👦👨‍👩‍👧‍👦', '0123456789#*', '©®™', 'g\u0308o\u0308', '\u212b A\u030a', '\ufdd0',
  '\ufeffexample.com', '\u0000a.com', '\uac00\u11a8', 'i\u05c9\u030c', 'http://\u0013\u3002' + '日'.repeat(51) + '.com',
];

function countEmoji() {
  const isEmoji = t => /^\p{RGI_Emoji}$/v.test(t);
  const points = Array.from({ length: 0x1fb00 }, (_, i) => i).filter(i => i < 0xd800 || i > 0xdfff).map(i => String.fromCodePoint(i));
  const single = points.filter(c => /\p{Emoji}/u.test(c)), tones = ['', ...'🏻🏼🏽🏾🏿'];
  const toned = single.flatMap(c => ['\ufe0f', ...tones].map(t => c + t)).filter(c => isEmoji(c) || c === '👁️' || c === '❤️');
  const flags = points.filter(c => /\p{Regional_Indicator}/u.test(c));
  const joined = toned.filter(c => /\p{Emoji_Modifier_Base}/u.test(c)).concat('🏳️', '🏴', '👁️', '❤️', '🐈', '🐕', '🐻', '🐦', '😮', '😵', '😶', '⛓️', '🍋', '🍄', '🙂');
  const seconds = toned.concat('♀️', '♂️', '⚕️', '⚖️', '✈️', '☠️', '➡️', '⬛');
  const all = new Set([...toned, ...flags.flatMap(a => flags.map(b => a + b)), ...[...'0123456789#*'].map(c => c + '\ufe0f\u20e3'),
    ...joined.flatMap(a => seconds.map(b => a + '\u200d' + b))].filter(isEmoji));
  const missed = [...all].filter(t => parseTweet(t).weightedLength !== 2);
  console.log(`not counted as one: ${missed.filter((_, i) => i % Math.ceil(missed.length / 20) === 0).join(' ')}`);
  console.log(`emoji: ${all.size - missed.length}/${all.size} count as one emoji in twitter-text ${version}`);
}

if (mode === 'tables') tables();
else if (mode === 'normalization') normalization();
else if (mode === 'emoji') countEmoji();
else if (mode === 'fuzz') for (let i = 0; i < +countArgument; i++) console.log(line(text()));
else if (mode === 'characters') for (let i = 0; i < +countArgument; i++) {
  const point = +seedArgument + i, c = String.fromCodePoint(point);
  if (point >= 0xd800 && point <= 0xdfff) continue;
  for (const t of [c, `x${c}.com`, `${c}a.com`, `a.com${c}`, `http://a.${c}`, `a.com/${c}`, `a.com/x${c}y`, `a.com?${c}b`]) console.log(line(t));
}
else if (mode === 'corpus') {
  const domains = [...generic, ...country].map(t => 'x.' + t);
  const texts = [...new Set([...chosen, ...domains, ...Array.from({ length: 3000 }, text)])];
  console.log('[\n' + texts.map(line).join(',\n') + '\n]');
} else throw new Error('tables, normalization, corpus, fuzz, characters or emoji?');
