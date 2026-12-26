import { joined, sameLink, textOf, type Link, type Marks, type Piece } from './document';

// Reading and writing what is inside a line: bold, italic, `<u>`, `<mark>`, strikethrough, code and links.
// Anything else stays the text it is.

type Token = { text: string; marks: Marks } | { sign: string; count: number; size: number; opens: boolean; closes: boolean; marks: Marks };

const isSpace = (character: string) => /^\s$/u.test(character);
const isSign = (character: string) => /^[\p{P}\p{S}]/u.test(character);
const TAGS: Record<string, keyof Omit<Marks, 'link'>> = { u: 'underline', b: 'bold', strong: 'bold', i: 'italic', em: 'italic', s: 'strike', del: 'strike', mark: 'highlight' };
/** One without its other half is text here, but not in other apps. */
const OWN_TAG = /(?<!\\)<\/?(?:strong|mark|del|em|u|b|i|s)>/gi;
const ENTITIES: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', nbsp: '\u00a0' };

/** `isTitle` is for the title of a section, which stands in HTML and so has tags for code and links too. */
export function readInline(source: string, link?: Link, isTitle = false): Piece[] {
  const s = Array.from(source);
  const tokens: Token[] = [];
  let text = '', marks: Marks = link ? { link } : {};
  const flush = () => {
    if (text) tokens.push({ text, marks });
    text = '';
  };
  for (let i = 0; i < s.length; ) {
    const c = s[i]!;
    if (c === '\\' && i + 1 < s.length && s[i + 1]! < '\u0080' && isSign(s[i + 1]!)) {
      text += s[i + 1];
      i += 2;
      continue;
    }
    if (c === '`') {
      const end = codeEnd(s, i);
      if (end) {
        flush();
        tokens.push({ text: codeText(s.slice(i, end).join('')), marks: { ...marks, code: true } });
        i = end;
      } else while (s[i] === '`') (text += '`'), i++;
      continue;
    }
    if (c === '!' && s[i + 1] === '[') {
      // A picture between words stays as written.
      const found = linkAt(s, i + 1);
      if (found) {
        text += s.slice(i, found.end).join('');
        i = found.end;
        continue;
      }
    }
    if (c === '&') {
      const found = entityAt(s, i);
      if (found) {
        text += found.character;
        i = found.end;
        continue;
      }
    }
    if (c === '<' && isTitle) {
      const found = titleTag(s.slice(i).join(''), link);
      if (found) {
        flush();
        for (const piece of found.pieces) tokens.push({ text: piece.text, marks: { ...marks, ...piece.marks } });
        i += found.size;
        continue;
      }
    }
    if (c === '<') {
      const rest = s.slice(i, i + 9).join('').toLowerCase();
      const line = rest.match(/^<br ?\/?>/);
      if (line) {
        text += '\n';
        i += line[0].length;
        continue;
      }
      const tag = rest.match(/^<(\/?)(strong|mark|del|em|u|b|i|s)>/);
      const name = tag && TAGS[tag[2]!];
      // A tag without its other half is text.
      if (tag && name && (tag[1] ? marks[name] : s.slice(i).join('').toLowerCase().includes(`</${tag[2]}>`))) {
        flush();
        marks = { ...marks };
        if (tag[1]) delete marks[name];
        else marks[name] = true;
        i += tag[0].length;
        continue;
      }
      const end = link ? -1 : s.indexOf('>', i);
      const url = end < 0 ? '' : s.slice(i + 1, end).join('');
      if (/^(?:https?:\/\/|mailto:)[^\s<>]+$/i.test(url)) {
        flush();
        tokens.push({ text: url, marks: { ...marks, link: { url } } });
        i = end + 1;
        continue;
      }
    }
    if (c === '[' && !link) {
      const found = linkAt(s, i);
      if (found) {
        flush();
        for (const piece of readInline(found.label, found.link, isTitle)) tokens.push({ text: piece.text, marks: { ...marks, ...piece.marks } });
        i = found.end;
        continue;
      }
    }
    if (c === '*' || c === '_' || (c === '~' && s[i + 1] === '~')) {
      let end = i;
      while (s[end] === c) end++;
      if (c === '~' && end - i !== 2) {
        text += s.slice(i, end).join('');
        i = end;
        continue;
      }
      flush();
      const before = s[i - 1] ?? ' ', after = s[end] ?? ' ';
      const left = !isSpace(after) && (!isSign(after) || isSpace(before) || isSign(before));
      const right = !isSpace(before) && (!isSign(before) || isSpace(after) || isSign(after));
      const count = end - i;
      tokens.push(c === '_'
        ? { sign: c, count, size: count, opens: left && (!right || isSign(before)), closes: right && (!left || isSign(after)), marks }
        : { sign: c, count, size: count, opens: left, closes: right, marks });
      i = end;
      continue;
    }
    text += c;
    i++;
  }
  flush();
  return emphasised(tokens);
}

/** CommonMark's rules for emphasis. */
function emphasised(tokens: Token[]): Piece[] {
  for (let at = 0; at < tokens.length; ) {
    const closer = tokens[at]!;
    if (!('sign' in closer) || !closer.closes || !closer.count) {
      at++;
      continue;
    }
    let from = at - 1;
    for (; from >= 0; from--) {
      const token = tokens[from]!;
      if (!('sign' in token) || token.sign !== closer.sign || !token.count || !token.opens) continue;
      if ((token.closes || closer.opens) && (token.size + closer.size) % 3 === 0 && (token.size % 3 || closer.size % 3)) continue;
      break;
    }
    if (from < 0) {
      at++;
      continue;
    }
    const opener = tokens[from] as Extract<Token, { sign: string }>;
    const used = opener.count >= 2 && closer.count >= 2 ? 2 : 1;
    const name = closer.sign === '~' ? 'strike' : used === 2 ? 'bold' : 'italic';
    for (let i = from + 1; i < at; i++) {
      const token = tokens[i]!;
      // An unmatched sign between two that match is plain text.
      tokens[i] = { text: 'sign' in token ? token.sign.repeat(token.count) : token.text, marks: { ...token.marks, [name]: true } };
    }
    opener.count -= used;
    closer.count -= used;
  }
  return joined(tokens.map((token) => ('sign' in token ? { text: token.sign.repeat(token.count), marks: token.marks } : token)));
}

function codeEnd(s: string[], start: number): number | null {
  let i = start;
  while (s[i] === '`') i++;
  const size = i - start;
  while (i < s.length) {
    if (s[i] !== '`') {
      i++;
      continue;
    }
    const from = i;
    while (s[i] === '`') i++;
    if (i - from === size) return i;
  }
  return null;
}

function codeText(span: string) {
  const size = span.match(/^`+/)![0].length;
  const text = span.slice(size, -size);
  return /^ .*[^ ].* $/su.test(text) || /^ [^ ] $/su.test(text) ? text.slice(1, -1) : text;
}

function entityAt(s: string[], start: number) {
  const end = s.indexOf(';', start);
  if (end < 0 || end - start > ENTITY_SIZE) return null;
  const name = s.slice(start + 1, end).join(''), code = Number(name.match(/^#(\d+)$/)?.[1] ?? 0);
  const isLetter = code === 9 || (code >= 32 && code < 0xd800) || (code > 0xdfff && code < 0x110000);
  const character = isLetter ? String.fromCodePoint(code) : ENTITIES[name];
  return character ? { character, end: end + 1 } : null;
}
const ENTITY_SIZE = 9;

/** `<code>` and `<a>` at the start of this text. */
function titleTag(text: string, link?: Link): { pieces: Piece[]; size: number } | null {
  const plain = (part: string) => part.replace(/&#?\w+;/g, (entity) => entityAt(Array.from(entity), 0)?.character ?? entity);
  const code = text.match(/^<code>([^\n]+?)<\/code>/i);
  if (code) return { pieces: [{ text: plain(code[1]!), marks: { code: true, ...(link && { link }) } }], size: Array.from(code[0]).length };
  const found = link ? null : text.match(/^<a href="([^"\n]+)"(?: title="([^"\n]*)")?>([^\n]+?)<\/a>/i);
  if (!found) return null;
  const to: Link = found[2] ? { url: plain(found[1]!), title: plain(found[2]) } : { url: plain(found[1]!) };
  return { pieces: readInline(found[3]!, to, true), size: Array.from(found[0]).length };
}

export function linkAt(s: string[], start: number): { label: string; link: Link; end: number } | null {
  let i = start + 1, depth = 1;
  for (; i < s.length; i++) {
    if (s[i] === '\\') i++;
    else if (s[i] === '`') i = (codeEnd(s, i) ?? i + 1) - 1;
    else if (s[i] === '[') depth++;
    else if (s[i] === ']' && --depth === 0) break;
  }
  if (i <= start + 1 && s[start - 1] !== '!') return null;
  if (s[i] !== ']' || s[i + 1] !== '(') return null;
  const label = s.slice(start + 1, i).join('');
  let url = '';
  i += 2;
  if (s[i] === '<') {
    const end = s.indexOf('>', i);
    if (end < 0) return null;
    url = s.slice(i + 1, end).join('').replaceAll(' ', '%20');
    i = end + 1;
  } else {
    for (depth = 0; i < s.length; i++) {
      const c = s[i]!;
      if (c === '\\' && s[i + 1] && isSign(s[i + 1]!)) url += s[++i];
      else if (isSpace(c) || (c === ')' && depth === 0)) break;
      else {
        if (c === '(') depth++;
        if (c === ')') depth--;
        url += c;
      }
    }
  }
  while (s[i] === ' ') i++;
  let title = '';
  const closing = { '"': '"', "'": "'", '(': ')' }[s[i] ?? ''];
  if (closing) {
    for (i++; i < s.length && s[i] !== closing; i++) title += s[i] === '\\' && s[i + 1] && isSign(s[i + 1]!) ? s[++i] : s[i];
    i++;
    while (s[i] === ' ') i++;
  }
  if (s[i] !== ')' || !url || /\n/.test(title)) return null;
  return { label, link: title ? { url, title } : { url }, end: i + 1 };
}

/** How careful the writer is. Each caller tries the plainest first and keeps the first that reads back as the same writing. */
export type Care = 'plain' | 'needed' | 'all' | 'tags' | TitleCare;
/** For HTML: tags for all formatting. `entities` also spells out signs that this reader would take for Markdown. */
type TitleCare = 'html' | 'entities';

type Open = 'link' | 'bold' | 'italic' | 'strike' | 'underline' | 'highlight';

/** Pictures and tags that show as text here, and how the file spells them. */
export type Kept = ReadonlyMap<string, string>;
export const NOTHING: Kept = new Map();
const KEPT = /\\[^]|(`+)[^`]+\1|(!\[(?:\\.|[^\]\\])*\]\((?:\\.|[^()\\]|\([^()]*\))*\)|<(?!br ?\/?>|https?:|mailto:)[a-z/!?][^<>\n]*>)/gi;

/** Those in this Markdown. The same signs can also stand there as mere text, and then nobody can tell which is which. */
export function keptIn(source: string): Kept {
  const found = [...source.matchAll(KEPT)].flatMap(([, , own]) => own ?? []), kept = new Map<string, string>();
  const shown = found.length ? textOf(readInline(source).filter(({ marks }) => !marks.code)) : '';
  for (const own of new Set(found)) {
    const text = textOf(readInline(own)), times = shown.split(text).length - 1;
    // None at all is formatting, such as `<b>`.
    if (times && times !== found.filter((one) => one === own).length) return NOTHING;
    if (times) kept.set(text, own);
  }
  return kept;
}

export function writeInline(pieces: Piece[], care: Care, kept = NOTHING): string {
  let out = '', open: Open[] = [], link: Link | undefined;
  const isHtml = care === 'html' || care === 'entities', tags = isHtml || care === 'tags';
  const signs: Record<Exclude<Open, 'link'>, [string, string]> = {
    bold: tags ? ['<b>', '</b>'] : ['**', '**'],
    italic: tags ? ['<i>', '</i>'] : ['*', '*'],
    strike: tags ? ['<del>', '</del>'] : ['~~', '~~'],
    underline: ['<u>', '</u>'],
    highlight: ['<mark>', '</mark>'],
  };
  const close = (name: Open) => {
    out += name !== 'link' ? signs[name][1] : isHtml ? '</a>' : `](${address(link!)})`;
    if (name === 'link') link = undefined;
  };
  const state = { atLineStart: true, digits: false };
  const write = (text: string): string => {
    for (const [shown, own] of kept) {
      const at = text.indexOf(shown);
      if (at < 0) continue;
      const before = write(text.slice(0, at));
      state.atLineStart = state.digits = false;
      return before + own + write(text.slice(at + shown.length));
    }
    if (isHtml) return entities(text, state, care === 'entities');
    return care === 'plain' ? text.replace(OWN_TAG, '\\$&') : escape(text, state, care === 'needed');
  };
  for (const [at, { text, marks: own }] of pieces.entries()) {
    // A line break takes the formatting that goes on after it.
    const before = pieces[at - 1]?.marks, after = pieces.slice(at + 1).find((piece) => piece.text !== '\n')?.marks;
    const marks = text === '\n' ? (before && after ? common(open, link, after) : {}) : own;
    const wanted: Open[] = [];
    if (marks.link) wanted.push('link');
    for (const name of ['highlight', 'bold', 'italic', 'strike', 'underline'] as const) if (marks[name]) wanted.push(name);
    // A link cannot hold the end of something that began before it, so links go outside.
    const changesLink = !sameLink(link, marks.link);
    while (open.length && (changesLink || !open.every((name) => wanted.includes(name)))) close(open.pop()!);
    for (const name of wanted) {
      if (open.includes(name)) continue;
      out += name !== 'link' ? signs[name][0] : isHtml ? opened(marks.link!) : '[';
      if (name === 'link') link = marks.link;
      open.push(name);
    }
    if (text !== '\n' && own.code) {
      out += isHtml ? `<code>${quoted(text)}</code>` : codeSpan(text);
      state.atLineStart = false;
    } else out += write(text);
  }
  while (open.length) close(open.pop()!);
  return out;
}

function common(open: Open[], link: Link | undefined, after: Marks): Marks {
  const marks: Marks = {};
  if (open.includes('link') && sameLink(link, after.link)) marks.link = link;
  else if (open.includes('link')) return marks;
  for (const name of open) if (name !== 'link' && after[name]) marks[name] = true;
  return marks;
}

function codeSpan(text: string) {
  const longest = Math.max(0, ...Array.from(text.matchAll(/`+/g), (match) => match[0].length));
  const fence = '`'.repeat(longest + 1);
  const pad = text.startsWith('`') || text.endsWith('`') || /^ .*[^ ].* $/su.test(text) || /^ [^ ] $/su.test(text) ? ' ' : '';
  return fence + pad + text + pad + fence;
}

export function address({ url, title }: Link) {
  const plain = Array.from(url, (c) => ('\\()<>'.includes(c) ? `\\${c}` : /\s/.test(c) ? encodeURIComponent(c) : c)).join('');
  return title ? `${plain} "${title.replace(/["\\]/g, '\\$&').replaceAll('\n', ' ')}"` : plain;
}

const quoted = (text: string) => text.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');
const opened = ({ url, title }: Link) => `<a href="${quoted(url)}"${title ? ` title="${quoted(title)}"` : ''}>`;

function entities(text: string, state: { atLineStart: boolean }, isCareful: boolean) {
  const s = Array.from(text);
  return s.map((c, i) => {
    const isFirst = state.atLineStart;
    state.atLineStart &&= isSpace(c);
    if (c === '<') return '&lt;';
    if (c === '&' && /[#\w]/.test(s[i + 1] ?? '#')) return '&amp;';
    return isCareful && ((isFirst && ' \t'.includes(c)) || (c === '\\' && !s.slice(i + 1).join('').trim()) || ('\\`*_[]!~'.includes(c) && matters(s, i))) ? `&#${c.codePointAt(0)};` : c;
  }).join('');
}

function escape(text: string, state: { atLineStart: boolean; digits: boolean }, onlyNeeded: boolean) {
  let out = '';
  const s = Array.from(text);
  for (const [i, c] of s.entries()) {
    if (c === '\n') {
      out += c;
      state.atLineStart = true;
      state.digits = false;
      continue;
    }
    if (state.atLineStart && isSpace(c)) {
      out += c === ' ' ? '&#32;' : c === '\t' ? '&#9;' : c;
      continue;
    }
    const startsBlock = (state.atLineStart && '#+-=~|>$'.includes(c)) || (state.digits && '.)'.includes(c));
    if (startsBlock || ('\\`*_[]<&!~'.includes(c) && (!onlyNeeded || matters(s, i)))) out += '\\';
    state.digits = (state.atLineStart || state.digits) && /[0-9]/.test(c);
    state.atLineStart = false;
    out += c;
  }
  return out;
}

export const hasSigns = (text: string, signs: string) => Array.from(text).some((c, i, s) => signs.includes(c) && matters(s, i));

/** Whether a sign could mean something here. A sign at the edge of its text always may. */
function matters(s: string[], i: number) {
  const c = s[i]!, before = s[i - 1], after = s[i + 1];
  switch (c) {
    case '\\': return after === undefined || isSign(after);
    case '&': return !!entityAt(s, i) || s.length - i <= ENTITY_SIZE;
    case '<': return after === undefined || /[a-z/!?]/i.test(after);
    case '!': return after === undefined || after === '[';
    case '~': return after === undefined || before === undefined || after === '~' || before === '~';
    case '*': return !(before && after && isSpace(before) && isSpace(after));
    case '_': return !(before && after && ((isSpace(before) && isSpace(after)) || /^[\p{L}\p{N}]{2}$/u.test(before + after)));
    default: return true;
  }
}
