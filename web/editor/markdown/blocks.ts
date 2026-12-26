import {
  calloutIn, calloutOf, code, divider, documentOf, heading, image, itemsOf, joined, listsFrom, mark, paragraph, piecesOf, quote, samePieces, textOf, toggle,
  type FlatItem, type Origin, type Piece, type Saved, type SavedDocument, type SavedElement, type SavedList, type SavedTable,
} from './document';
import { address, hasSigns, keptIn, linkAt, NOTHING, readInline, writeInline, type Care, type Kept } from './inline';
import { alignOf, chartIn, chartOf, excess, savedTable, settledCell, tableAt, writeTable } from './table';

// Reads Markdown into the saved document and writes it back.
// A block nobody changed is written letter for letter as it was read. Markdown the editor has no block for is kept as
// a `raw` code block, so nothing in a note is ever lost or rewritten.

export function readMarkdown(source: string): SavedDocument {
  const document = documentOf(readBlocks(source.replace(/\r\n?/g, '\n'), true));
  if ((source.match(/\r\n/g)?.length ?? 0) * 2 > (source.match(/\n/g)?.length ?? 0)) document.root.$ = { lineEnd: '\r\n' };
  return document;
}

type Read = { nodes: Saved[]; end: number; soft?: boolean };

const HTML_BLOCK =
  /^ {0,3}<\/?(?:address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|search|section|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul)(?:[\s/>]|$)/i;
const HTML_UNTIL: [RegExp, RegExp][] = [
  [/^ {0,3}<(?:script|pre|style|textarea)(?:[\s>]|$)/i, /<\/(?:script|pre|style|textarea)>/i],
  [/^ {0,3}<!--/, /-->/],
  [/^ {0,3}<\?/, /\?>/],
  [/^ {0,3}<!\[CDATA\[/, /\]\]>/],
  [/^ {0,3}<![a-z]/i, />/],
];
const FENCE = /^( {0,3})(`{3,}|~{3,})\s*([^]*?)\s*$/;
const HEADING = /^ {0,3}(#{1,6})(?:[ \t]+([^]*?))?[ \t]*$/;
const DIVIDER = /^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$/;
const ITEM = /^([ \t]*)([-*+]|(\d{1,9})[.)])(?:( {1,4}|\t)([^]*))?$/;
const TASK = /^\[([ xX])\](?:[ \t]+([^]*))?$/;
const DEFINITION = /^ {0,3}\[((?:\\.|[^[\]\\])+)\]:[ \t]*\S/;
/** A label that ends inside a code span is no label. */
const isDefinition = (line: string) => (line.match(DEFINITION)?.[1]!.split('`').length ?? 0) % 2 === 1;
const blank = (line: string | undefined) => !line || /^[ \t]*$/.test(line);

/** Backticks with more of them on the same line are code between words. */
const fenceIn = (line: string) => {
  const found = line.match(FENCE);
  return found && !(found[2]!.startsWith('`') && found[3]!.includes('`')) ? found : null;
};

/** Where a paragraph or an item has to stop. */
const startsBlock = (lines: string[], at: number) => {
  const line = lines[at]!;
  return HEADING.test(line) || !!fenceIn(line) || DIVIDER.test(line) || ITEM.test(line) || /^ {0,3}>/.test(line) || HTML_BLOCK.test(line) || HTML_UNTIL.some(([start]) => start.test(line)) || /^\$\$/.test(line) || !!tableAt(lines, at);
};

/** `keep` remembers how each block was spelled. */
function readBlocks(source: string, keep = false): Saved[] {
  const lines = source.split('\n');
  const out: Saved[] = [];
  let at = 0, gap = '';
  /** Extra empty lines are empty paragraphs. Returns what is left of the space for the block below. */
  const empties = (space: string, count: number) => {
    while (count-- > 0) {
      const own = out.length ? space.slice(0, space.length - afterBreaks(space, 2).length) : '';
      const line = paragraph();
      if (keep && own && own !== '\n\n') note(line, { gap: own });
      out.push(line);
      space = space.slice(own.length);
    }
    return space;
  };
  while (at < lines.length) {
    const from = at;
    while (at < lines.length && blank(lines[at])) at++;
    const between = lines.slice(from, at);
    if (at === lines.length) {
      if (!out.length) out.push(paragraph());
      const tail = empties(gap + between.join('\n'), (between.length - (from ? 0 : 1)) >> 1);
      if (tail && keep) note(out.at(-1)!, { tail });
      break;
    }
    const space = empties(gap + between.map((line) => line + '\n').join(''), out.length ? (between.length - 1) >> 1 : between.length >> 1);
    const { nodes, end, soft } = readBlock(lines, at, !out.length, keep);
    const text = lines.slice(at, end).join('\n');
    const first = nodes[0]!;
    if (keep && (out.length ? space !== separator(out.at(-1)!, first) : space)) note(first, { gap: space });
    if (keep && nodes.length === 1) {
      if (soft) note(first, { soft: true });
      const now = writeBlock(first);
      if (now !== text) note(first, { text, now: mark(now) });
    }
    out.push(...nodes);
    at = end;
    gap = at < lines.length ? '\n' : '';
  }
  return out;
}

const note = (node: Saved, origin: Origin) => {
  node.$ = { ...node.$, markdown: { ...node.$?.markdown, ...origin } };
};
const afterBreaks = (text: string, count: number) => {
  let at = 0;
  while (count-- > 0) at = text.indexOf('\n', at) + 1 || text.length;
  return text.slice(at);
};
const raw = (text: string): Saved => {
  const node = code(text, '');
  note(node, { raw: true });
  return node;
};
const isRaw = (node: Saved) => node.type === 'code' && !!node.$?.markdown?.raw;

function readBlock(lines: string[], at: number, isFirst: boolean, keep: boolean): Read {
  const line = lines[at]!;
  const until = (test: (line: string, at: number) => boolean) => {
    let end = at + 1;
    while (end < lines.length && !test(lines[end]!, end)) end++;
    return end;
  };
  const rawTo = (end: number): Read => {
    while (end > at + 1 && blank(lines[end - 1])) end--;
    return { nodes: [raw(lines.slice(at, end).join('\n'))], end };
  };

  if (isFirst && at === 0 && /^---[ \t]*$/.test(line)) {
    const end = until((next) => /^(?:---|\.\.\.)[ \t]*$/.test(next));
    const inside = lines.slice(1, end);
    if (end < lines.length && inside.some((next) => /^[\w-]+:/.test(next)) && !inside.some(blank)) return rawTo(end + 1);
  }
  const fence = fenceIn(line);
  if (fence) {
    const [, indent, sign, language] = fence as unknown as [string, string, string, string];
    const end = until((next) => new RegExp(`^ {0,3}\\${sign[0]}{${sign.length},}[ \\t]*$`).test(next));
    const text = lines.slice(at + 1, end).map((next) => next.replace(new RegExp(`^ {0,${indent.length}}`), '')).join('\n');
    return { nodes: [code(text, language)], end: Math.min(end + 1, lines.length) };
  }
  const title = line.match(HEADING);
  if (title) return { nodes: [heading(title[1]!.length, readInline((title[2] ?? '').replace(/(?:^|[ \t]+)#+$/, '')))], end: at + 1 };
  if (DIVIDER.test(line)) return { nodes: [divider()], end: at + 1 };
  if (/^ {0,3}<details(?:\s+open(?:="[^"]*")?)?>/i.test(line)) {
    const found = readToggle(lines, at, keep);
    if (found) return found;
  }
  const chart = chartIn(line), drawn = chart && tableAt(lines, at + 1);
  if (drawn?.fits) return { nodes: [savedTable(drawn.data, drawn.align, chart)], end: drawn.end };
  for (const [start, stop] of HTML_UNTIL) {
    if (!start.test(line)) continue;
    let end = at;
    while (end < lines.length && !stop.test(end === at ? line.replace(start, '') : lines[end]!)) end++;
    return rawTo(Math.min(end + 1, lines.length));
  }
  if (HTML_BLOCK.test(line)) return rawTo(until(blank));
  if (/^\$\$/.test(line)) return rawTo(/^\$\$.*\S.*\$\$[ \t]*$/.test(line) ? at + 1 : Math.min(until((next) => /\$\$[ \t]*$/.test(next)) + 1, lines.length));
  if (isDefinition(line)) return rawTo(until((next, i) => blank(next) || (!/^[ \t]/.test(next) && !isDefinition(next) && !!i)));
  if (/^(?: {4}|\t)/.test(line) && !ITEM.test(line)) {
    let end = until((next) => !blank(next) && !/^(?: {4}|\t)/.test(next));
    while (blank(lines[end - 1])) end--;
    return { nodes: [code(lines.slice(at, end).map((next) => next.replace(/^(?: {4}|\t| +$)/, '')).join('\n'), '')], end };
  }
  if (/^ {0,3}>/.test(line)) {
    const end = until((next) => !/^ {0,3}>/.test(next));
    const inside = lines.slice(at, end).map((next) => next.replace(/^ {0,3}> ?/, '')), callout = calloutIn(inside[0]);
    if (callout) inside.shift();
    if (!inside.length) return { nodes: [quote([], callout)], end };
    const blocks = readBlocks(inside.join('\n'));
    if (!blocks.every((block) => block.type === 'paragraph')) return rawTo(end);
    const { pieces, breaks } = textLines(inside);
    return { nodes: [quote(pieces, callout)], end, soft: breaks === 'soft' };
  }
  const table = tableAt(lines, at);
  if (table && !table.fits) return rawTo(table.end);
  if (table) return { nodes: [savedTable(table.data, table.align)], end: table.end };
  if (ITEM.test(line)) return readList(lines, at, rawTo);

  const end = until((next, i) => blank(next) || startsBlock(lines, i) || /^ {0,3}=+[ \t]*$/.test(next));
  const inside = lines.slice(at, end);
  const under = lines[end]?.match(/^ {0,3}(=+|-+)[ \t]*$/);
  if (under && inside.length === 1) return { nodes: [heading(under[1]![0] === '=' ? 1 : 2, readInline(line.trim()))], end: end + 1 };
  if (under?.[1]![0] === '=') return { ...readText([...inside, lines[end]!]), end: end + 1 };
  return { ...readText(inside), end };
}

function readText(lines: string[]) {
  const alone = lines.length === 1 ? lines[0]!.trim() : '';
  if (alone.startsWith('![')) {
    const found = linkAt(Array.from(alone), 1);
    if (found && found.end === Array.from(alone).length) return { nodes: [image(found.link.url, textOf(readInline(found.label)), found.link.title)] };
  }
  const { pieces, breaks } = textLines(lines);
  return { nodes: [paragraph(pieces)], soft: breaks === 'soft' };
}

const endsInBreak = (line: string) => (line.match(/\\+$/)?.[0].length ?? 0) % 2 === 1;

/** Every line break in the source is one in the note. `breaks` says whether any of them is one in other apps too. */
function textLines(lines: string[]): { pieces: Piece[]; breaks?: 'soft' | 'hard' } {
  const texts = lines.map((line, at) => {
    const text = line.replace(/^[ \t]+/, '');
    if (at === lines.length - 1) return text;
    return endsInBreak(text) ? text.slice(0, -1) : text.replace(/ +$/, '');
  });
  const pieces = readInline(texts.join('\n')), count = pieces.filter((piece) => piece.text === '\n').length;
  // More breaks than lines come from `<br>`.
  const isHard = count >= lines.length || lines.slice(0, -1).some((line) => endsInBreak(line) || line.endsWith('  '));
  return count ? { pieces, breaks: isHard ? 'hard' : 'soft' } : { pieces };
}

function readToggle(lines: string[], at: number, keep: boolean): Read | null {
  let depth = 0, end = at, fence = '';
  for (; end < lines.length; end++) {
    const line = lines[end]!.replace(/(`+)[^`]+\1/g, '');
    const sign = fenceIn(lines[end]!)?.[2];
    if (fence ? sign?.startsWith(fence) : sign) fence = fence ? '' : sign!;
    if (fence) continue;
    depth += (line.match(/(?<!\\)<details[\s>]/gi) ?? []).length - (line.match(/(?<!\\)<\/details>/gi) ?? []).length;
    if (depth <= 0) break;
  }
  if (end >= lines.length) return null;
  const found = lines.slice(at, end + 1).join('\n').match(/^ {0,3}<details(\s+open(?:="[^"]*")?)?>\s*<summary>([^\n]*?)<\/summary>[ \t]*\n([^]*)<\/details>[ \t]*$/i);
  if (!found) return null;
  // The blank lines around the body belong to the tags.
  const body = found[3]!.replace(/^[ \t]*\n/, '').replace(/\n[ \t]*\n$|\n$/, '');
  return { nodes: [toggle(!!found[1], [paragraph(readInline(found[2]!, undefined, true)), ...readBlocks(body, keep)])], end: end + 1 };
}

const width = (space: string) => [...space].reduce((sum, character) => sum + (character === '\t' ? 4 : 1), 0);

function readList(lines: string[], start: number, rawTo: (end: number) => Read): Read {
  type Item = FlatItem & { lines: string[] };
  const items: Item[] = [];
  // Where the text of each open level begins.
  const levels: number[] = [];
  let at = start;
  for (; at < lines.length; at++) {
    const line = lines[at]!;
    if (blank(line)) {
      let next = at;
      while (next < lines.length && blank(lines[next])) next++;
      const goesOn = next < lines.length && next - at < 3 && !DIVIDER.test(lines[next]!) && (ITEM.test(lines[next]!) || width(lines[next]!.match(/^[ \t]*/)![0]) >= Math.max(2, levels[0]!));
      if (!goesOn) break;
      if (!ITEM.test(lines[next]!)) items.at(-1)!.lines.push(...Array(next - at).fill(''));
      at = next - 1;
      continue;
    }
    const found = DIVIDER.test(line) ? null : line.match(ITEM);
    if (!found) {
      const text = line.replace(/^[ \t]+/, '');
      const indented = text !== line;
      if (startsBlock([text, lines[at + 1] ?? ''], 0) || (indented && levels.length && width(line.slice(0, -text.length)) >= levels.at(-1)! + 4)) {
        // Something the editor cannot put in a list. A line at the margin ends it instead.
        if (!indented) break;
        let end = at;
        while (end < lines.length && (blank(lines[end]) || /^[ \t]/.test(lines[end]!) || ITEM.test(lines[end]!))) end++;
        return rawTo(end);
      }
      if (!indented && blank(lines[at - 1])) break;
      items.at(-1)!.lines.push(line);
      continue;
    }
    const indent = width(found[1]!);
    while (levels.length && indent < levels.at(-1)!) levels.pop();
    const text = found[5] ?? '';
    const task = !found[3] && text.match(TASK);
    const kind = found[3] ? 'number' : task ? 'check' : 'bullet';
    // A list of another kind is a block of its own.
    if (items.length && !levels.length && kind !== items[0]!.kind) break;
    // Text that starts with a block of its own, such as code, is more than a list can hold here.
    if (text && (fenceIn(text) || HEADING.test(text) || /^>/.test(text) || (ITEM.test(text) && !!text.match(ITEM)![4]) || /^ {4}/.test(found[4] ?? '') && /^ /.test(text))) {
      let end = at + 1;
      while (end < lines.length && (blank(lines[end]) ? /^[ \t]/.test(lines[end + 1] ?? '') : true) && !(startsBlock(lines, end) && !/^[ \t]/.test(lines[end]!) && !ITEM.test(lines[end]!))) end++;
      return rawTo(end);
    }
    const item: Item = { level: levels.length, kind, number: Number(found[3] ?? 1), checked: !!task && task[1] !== ' ', pieces: [], lines: [task ? (task[2] ?? '') : text] };
    items.push(item);
    levels.push(indent + (found[3] ? found[2]!.length : 1) + 1);
  }
  const breaks = items.map((item) => {
    const read = textLines(item.lines);
    item.pieces = read.pieces;
    return read.breaks;
  });
  while (blank(lines[at - 1])) at--;
  return { nodes: listsFrom(items), end: at, soft: breaks.includes('soft') && !breaks.includes('hard') };
}

/** What stands between two blocks. */
function separator(before: Saved, after: Saved) {
  if (before.type !== 'list' || after.type !== 'list') return '\n\n';
  return (before as SavedList).listType === 'number' === ((after as SavedList).listType === 'number') ? '\n' : '\n\n';
}

export function writeMarkdown(document: SavedDocument): string {
  const nodes = document.root.children;
  const text = spelledOut(nodes);
  return document.root.$?.lineEnd === '\r\n' ? text.replaceAll('\n', '\r\n') : text;
}

/** How often to look for the block that reads wrong, before all of them are spelled out. Keeps a long note quick. */
const ROUNDS = 8;

function spelledOut(nodes: Saved[]): string {
  let careful = new Set<number>(), text = writeBlocks(nodes), wrong = firstWrong(text, nodes);
  if (wrong === nodes.length) return text;
  // Markdown kept as written may no longer end where it did, such as a comment that has lost its `-->`.
  careful = new Set(nodes.flatMap((node, at) => (isRaw(node) && runsOn(node) ? [at] : [])));
  if (careful.size) wrong = firstWrong((text = writeBlocks(nodes, careful)), nodes, careful);
  // Two blocks can read differently side by side than alone. Only the one that does is spelled out more carefully.
  for (let round = 0; wrong < nodes.length; round++) {
    const better = round < ROUNDS && [[wrong], [wrong - 1], [wrong - 1, wrong]].some((tried) => {
      const more = new Set([...careful, ...tried]), next = writeBlocks(nodes, more), reached = firstWrong(next, nodes, more);
      if (reached <= wrong) return false;
      [careful, text, wrong] = [more, next, reached];
      return true;
    });
    if (!better) return writeBlocks(nodes, true);
  }
  return text;
}

const runsOn = (node: Saved) => {
  const pair = [raw(textOf(piecesOf((node as SavedElement).children))), paragraph([{ text: 'x', marks: {} }])];
  return firstWrong(writeBlocks(pair), pair) < pair.length;
};

/** The first block that a reader would not find in this text, or their number when all are there. */
function firstWrong(text: string, nodes: Saved[], careful: Careful = false): number {
  const found = parts(readBlocks(text)).flat(), wanted = parts(nodes, careful);
  let from = 0;
  for (const [at, own] of wanted.entries()) {
    if (own.some((part, i) => part !== found[from + i])) return at;
    from += own.length;
  }
  return found.length > from ? nodes.length - 1 : nodes.length;
}

/** Which blocks are spelled out with care. */
type Careful = boolean | Set<number>;
const isCareful = (careful: Careful, at: number) => careful === true || (careful !== false && careful.has(at));

function writeBlocks(nodes: Saved[], careful: Careful = false): string {
  let out = '', last = '';
  for (const [at, node] of nodes.entries()) {
    const before = nodes[at - 1];
    const carefully = (one: number) => isCareful(careful, one);
    const text = writeBlock(node, carefully(at));
    const gap = carefully(at) || carefully(at - 1) ? undefined : node.$?.markdown?.gap;
    const fits = gap !== undefined && (!before || (gap.includes('\n') && outline(readBlocks(last + gap + text)) === outline([before, node])));
    out += (fits ? gap : before ? separator(before, node) : '') + text;
    last = text;
  }
  return out + (careful === true ? '' : (nodes.at(-1)?.$?.markdown?.tail ?? ''));
}

/** What a reader has to find in the text again: everything but formatting that Markdown cannot say. */
export const outline = (nodes: Saved[]) => parts(nodes).flat().join('\n');

/** A newer text, with what Markdown cannot say, such as column kinds, colors and text sizes, for each block that still says the same as one in `shown`. */
export const withDetails = (next: SavedDocument, shown: SavedDocument): SavedDocument => ({ ...next, root: { ...next.root, children: detailed(next.root.children, shown.root.children) } });

function detailed(next: Saved[], shown: Saved[]): Saved[] {
  const known = new Map<string, Saved[]>();
  for (const node of shown) {
    const says = outline([node]), same = known.get(says);
    if (same) same.push(node);
    else known.set(says, [node]);
  }
  return next.map((node) => {
    const old = known.get(outline([node]))?.shift();
    if (!old) return node;
    const { $: { markdown: _, ...details } = {}, ...rest } = old, state = { ...details, ...(node.$?.markdown && { markdown: node.$.markdown }) };
    const inside = node.type === 'toggle' && { children: detailed((node as SavedElement).children, (old as SavedElement).children) };
    const both: Saved = { ...rest, ...inside, ...(Object.keys(state).length > 0 && { $: state }) };
    return writeBlock(both) === writeBlock(node) ? both : node;
  });
}

/** The same for each block. */
const parts = (nodes: Saved[], careful: Careful = false): string[][] => nodes.map((node, at) => partsOf(node, nodes[at - 1], isCareful(careful, at)).map((part) => JSON.stringify(part)));

function partsOf(node: Saved, before: Saved | undefined, careful: boolean): unknown[] {
  const pieces = 'children' in node ? piecesOf((node as SavedElement).children) : [];
  switch (node.type) {
    // Only the first number of a list counts; the rest follow from it.
    case 'list': return itemsOf(node as SavedList).map(({ level, kind, number, checked, pieces }, i) => [level, kind, kind === 'number' && !i && before?.type !== 'list' && number, kind === 'check' && checked, pieces]);
    case 'code': {
      if (!isRaw(node)) return [['code', (node as { language?: string }).language || '', textOf(pieces)]];
      if (careful) return [['code', 'markdown', textOf(pieces)]];
      // An edited raw block is whatever its Markdown now says.
      const read = readBlocks(textOf(pieces));
      return read.length === 1 && isRaw(read[0]!) ? [['raw', textOf(pieces)]] : read.flatMap((one, at) => partsOf(one, read[at - 1], false));
    }
    case 'table': {
      const table = node as SavedTable;
      // A reader keeps one that is too large as it is written.
      if (excess(table)) return [['raw', writeTable(table, alignOf(table))]];
      return [['table', table.headers.map(settledCell), table.rows.map((row) => row.map(settledCell)), alignOf(table).map((side) => side ?? '').join().replace(/,+$/, ''), chartOf(table) ?? '']];
    }
    case 'toggle': return [['toggle', (node as unknown as { open: boolean }).open, titleOf(node as SavedElement), parts(bodyOf(node as SavedElement), careful).flat()]];
    case 'image': return [['image', encoded((node as unknown as { src: string }).src), (node as unknown as { alt: string }).alt, (node as unknown as { title?: string }).title ?? '']];
    case 'heading': return [[(node as unknown as { tag: string }).tag, pieces]];
    case 'horizontalrule': return [['divider']];
    case 'quote': return [['quote', calloutOf(node) ?? '', pieces]];
    default: return [['text', pieces]];
  }
}
const encoded = (url: string) => url.replace(/\s/g, encodeURIComponent);
const titleOf = (node: SavedElement) => piecesOf(node.children[0] ? [node.children[0]] : []).map((piece) => (piece.text === '\n' ? { ...piece, text: ' ' } : piece));
const bodyOf = (node: SavedElement) => (node.children.length > 1 ? node.children.slice(1) : [paragraph()]);

function writeBlock(node: Saved, careful = false): string {
  const origin = node.$?.markdown;
  const now = spelled(node, careful, !!origin?.soft);
  if (careful || origin?.text === undefined) return now;
  if (origin.now === mark(now)) return origin.text;
  const kept = keptIn(origin.text);
  return kept.size ? spelled(node, careful, !!origin.soft, kept) : now;
}

function spelled(node: Saved, careful: boolean, soft: boolean, kept = NOTHING): string {
  const children = 'children' in node ? (node as SavedElement).children : [];
  switch (node.type) {
    case 'horizontalrule': return '---';
    case 'image': {
      const { src, alt, title } = node as unknown as { src: string; alt: string; title?: string };
      return `![${writeInline([{ text: alt.replaceAll('\n', ' '), marks: {} }], 'all')}](${address({ url: src, title })})`;
    }
    case 'table': {
      const table = node as SavedTable, chart = chartOf(table);
      return (chart ? `<!-- chart: ${chart} -->\n` : '') + writeTable(table, alignOf(table));
    }
    case 'code': {
      const text = textOf(piecesOf(children));
      if (isRaw(node) && !careful) return text;
      const longest = Math.max(2, ...Array.from(text.matchAll(/`{3,}/g), (match) => match[0].length));
      const fence = '`'.repeat(longest + 1);
      return `${fence}${((node as { language?: string }).language || (isRaw(node) ? 'markdown' : '')).replaceAll('`', '')}\n${text}\n${fence}`;
    }
    case 'heading': return safely(piecesOf(children), `${'#'.repeat(Number((node as unknown as { tag: string }).tag.slice(1)))} `, '', careful, false, kept);
    case 'quote': {
      const callout = calloutOf(node), pieces = piecesOf(children), head = callout ? `> [!${callout.toUpperCase()}]` : '';
      return callout && !pieces.length ? head : (head && `${head}\n`) + safely(pieces, '> ', '> ', careful, soft, kept);
    }
    case 'list': return writeList(node as SavedList, careful, soft, kept);
    case 'toggle': {
      const title = safely(titleOf(node as SavedElement), '', '', careful, false, kept, 'summary');
      return `<details${(node as unknown as { open: boolean }).open ? ' open' : ''}>\n<summary>${title}</summary>\n\n${writeBlocks(bodyOf(node as SavedElement), careful)}\n\n</details>`;
    }
    default: return safely(piecesOf(children), '', '', careful, soft, kept);
  }
}

function writeList(list: SavedList, careful: boolean, soft: boolean, kept: Kept): string {
  let last: FlatItem | undefined;
  // Where each level begins. Four spaces, or more below a long number.
  const starts = [0];
  return itemsOf(list).map((item) => {
    const sign = item.kind === 'number' ? `${item.number}. ` : item.kind === 'check' ? `- [${item.checked ? 'x' : ' '}] ` : '- ';
    const hang = ' '.repeat(item.kind === 'number' ? sign.length : 2);
    const start = starts[item.level] ?? item.level * 4;
    // The box of a check item belongs to its text, not to the sign of the list.
    starts[item.level + 1] = start + (item.kind === 'number' ? Math.max(4, sign.length) : 4);
    const text = safely(item.pieces, sign, hang, careful, soft, kept).split('\n').map((line) => ' '.repeat(start) + line).join('\n');
    const isOther = last?.level === item.level && (last.kind === 'number') !== (item.kind === 'number');
    // Right below a text, an empty item and a number other than 1 would belong to it.
    const joins = !!last && (last.kind === 'check' || last.pieces.length > 0) && last.level < item.level && (item.kind === 'number' ? item.number !== 1 || !item.pieces.length : item.kind === 'bullet' && !item.pieces.length);
    const between = !last ? '' : isOther || joins ? '\n\n' : '\n';
    last = item;
    return between + text;
  }).join('');
}

/** Spaces at the end of a line, so that a reader does not drop them. */
const tagged = (text: string) => text.replace(/[ \t]+$/, (end) => end.replaceAll(' ', '&#32;').replaceAll('\t', '&#9;'));

/** Whether other apps may read this another way than the editor does when nothing in it is escaped. */
function isUnclear(written: Piece[], kept: Kept): boolean {
  const pieces = written.map(({ text, marks }) => ({ text: [...kept.keys()].reduce((rest, own) => rest.replaceAll(own, '.'), text), marks }));
  // A line of `=` or `-` makes a heading of the one above it.
  if (/\n(?:=+|-+)[ \t]*(?:\n|$)/.test(textOf(pieces))) return true;
  // What looks like a tag or a comment does not show at all.
  if (/<[a-z/!?][^]*>/i.test(pieces.map(({ text, marks }) => (marks.code ? '' : text)).join(''))) return true;
  return pieces.some(({ text, marks }, at) => {
    if (marks.code) return false;
    // A backslash next to the one of a line break, and a picture.
    if ((text.endsWith('\\') && pieces[at + 1]?.text === '\n') || /!\[|~{3}/.test(text)) return true;
    return (pieces.length > 1 || Object.keys(marks).length > 0) && hasSigns(text, marks.link ? '*_~[' : '*_~');
  });
}

/** The plainest spelling that reads back as the same writing, after `first` on its first line and `hang` on the others. */
function safely(pieces: Piece[], first: string, hang: string, careful: boolean, soft: boolean, kept: Kept, place?: 'summary'): string {
  if (!pieces.length) return first.trimEnd() === '-' || /^\d+\. $|\] $/.test(first) ? first.trimEnd() : place ? '' : first.trimEnd();
  const oneLine = first.startsWith('#');
  const inQuote = first === '> ';
  const lined = (text: string, breaks: string, care: Care) => {
    if (place) return (care === 'html' ? text : tagged(text)).replaceAll('\n', '<br>');
    if (oneLine) return first + (care === 'plain' ? text : tagged(text).replace(/(^|[ \t])(#+)$/, '$1\\$2')).replaceAll('\n', '<br>');
    const lines = text.split('\n');
    // A break with nothing after it needs a tag: a backslash at the end is text.
    if (lines.length > 1 && !lines.at(-1)) lines.splice(-2, 2, lines.at(-2)! + '<br>');
    return lines.map((line, at) => {
      if (inQuote && !line) return at ? '>' : first;
      const next = lines[at + 1];
      const end = next === undefined || (inQuote && !next) ? '' : line && next ? breaks : '\\';
      return (at ? hang : first) + (inQuote && !next && care !== 'plain' ? tagged(line) : line) + end;
    }).join('\n');
  };
  const wanted = joined(pieces);
  const reads = (text: string) => {
    if (place) return samePieces(readInline(text, undefined, true), wanted) && !/(?<!\\)<\/?(?:summary|details)/i.test(text) && text === text.trim();
    if (/^\s|\s$/.test(text) && !text.startsWith(first)) return false;
    const blocks = readBlocks(text);
    if (blocks.length !== 1) return false;
    const block = blocks[0]!;
    if (block.type === 'list') {
      const items = itemsOf(block as SavedList);
      const sign = first.trimStart(), isCheck = sign.startsWith('- [');
      // To other apps an item can begin with a list, a heading or a quote.
      if (!isCheck && readBlocks(text.split('\n').map((line, at) => line.slice(at ? hang.length : first.length)).join('\n')).some((inside) => inside.type !== 'paragraph')) return false;
      return items.length === 1 && first !== '' && samePieces(items[0]!.pieces, wanted) && (items[0]!.kind === 'check') === isCheck;
    }
    const type = first.startsWith('#') ? 'heading' : first === '> ' ? 'quote' : 'paragraph';
    return block.type === type && !calloutOf(block) && samePieces(piecesOf((block as SavedElement).children), wanted);
  };
  const tries: [Care, string][] = [];
  if (place) tries.push(['html', ''], ['entities', '']);
  else if (!careful) {
    if (soft) tries.push(['plain', ''], ['needed', '']);
    tries.push(['plain', '\\'], ['needed', '\\']);
  }
  if (!place) tries.push(['all', '\\'], ['tags', '\\']);
  let text = '';
  for (const own of kept.size ? [kept, NOTHING] : [NOTHING]) {
    for (const [care, breaks] of tries) {
      if (care === 'plain' && isUnclear(wanted, own)) continue;
      text = lined(writeInline(wanted, care, own), breaks, care);
      if (reads(text)) return text;
    }
  }
  return text;
}
