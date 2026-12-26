import './dom';
import { expect, test } from 'bun:test';
import MarkdownIt from 'markdown-it';

import { outline, readMarkdown, writeMarkdown } from '../markdown/blocks';
import {
  code, divider, documentOf, heading, image, joined, listsFrom, paragraph, piecesOf, quote, textOf, toggle, type FlatItem, type Link, type Marks, type Piece, type Saved, type SavedElement, type SavedList, type SavedTable,
} from '../markdown/document';
import { readInline } from '../markdown/inline';
import { savedTable, type Align } from '../markdown/table';

// The editor's own reader can agree with its writer on Markdown that nobody else reads that way. So this asks another one.

const parser = new MarkdownIt({ html: true });
type Token = ReturnType<typeof parser.parse>[number];
const NAMES: Record<string, keyof Omit<Marks, 'link'>> = { strong: 'bold', b: 'bold', em: 'italic', i: 'italic', s: 'strike', del: 'strike', u: 'underline', code: 'code' };
const plain = (text: string, marks: Marks = {}): Piece => ({ text, marks });
const linkTo = (url: string, title: string | null): Link => ({ url: decodeURI(url), ...(title && { title }) });

/** What another app shows for a text. A line break without a sign is a space there. */
function piecesIn(tokens: Token[]): Piece[] {
  const out: Piece[] = [], open: Marks[] = [{}];
  for (const token of tokens) {
    const { type, content } = token, marks = open.at(-1)!;
    const html = type === 'html_inline' ? content.match(/^<(\/?)(\w+)>$/) : null, name = NAMES[html ? html[2]! : token.tag];
    if (type === 'softbreak') out.push(plain(' '));
    else if (type === 'hardbreak' || html?.[2] === 'br') out.push(plain('\n'));
    else if (type === 'code_inline') out.push(plain(content, { ...marks, code: true }));
    else if (type === 'link_open') open.push({ ...marks, link: linkTo(token.attrGet('href')!, token.attrGet('title')) });
    else if (type.endsWith('_open') || (html && name && !html[1])) open.push({ ...marks, [name!]: true });
    else if (type.endsWith('_close') || (html && name)) open.pop();
    else out.push(plain(content, marks));
  }
  return joined(out);
}

/** What a browser shows for the title of a section. */
const shown = (node: Node, marks: Marks = {}): Piece[] =>
  [...node.childNodes].flatMap((child) => {
    if (child.nodeType === 3) return [plain(child.textContent!, marks)];
    const element = child as HTMLElement, name = NAMES[element.localName], url = element.getAttribute('href');
    return shown(element, { ...marks, ...(name && { [name]: true }), ...(url && { link: linkTo(url, element.getAttribute('title')) }) });
  });

function read(markdown: string): Saved[] {
  const tokens = parser.parse(markdown, {});
  let at = 0;
  function items(level: number): FlatItem[] {
    const found: FlatItem[] = [], isNumber = tokens[at]!.type === 'ordered_list_open';
    let number = Number(tokens[at]!.attrGet('start') ?? 1);
    for (at++; !tokens[at]!.type.endsWith('list_close'); at++) {
      const { type, children, content } = tokens[at]!;
      if (type.endsWith('list_open')) found.push(...items(level + 1));
      else if (type === 'list_item_open') found.push({ level, kind: isNumber ? 'number' : 'bullet', number: number++, checked: false, pieces: [] });
      else if (type === 'inline') {
        const item = found.at(-1)!, [first, ...rest] = piecesIn(children!), box = isNumber ? null : content.match(/^\[([ x])\] /);
        // A second paragraph in an item is one more than was written.
        if (item.pieces.length || !first) throw new Error('Not an item of this editor');
        // Other apps show the box of an empty item as text.
        if (!isNumber && !rest.length && /^\[[ x]\]$/.test(content)) Object.assign(item, { kind: 'check', checked: content === '[x]' });
        else item.pieces = box ? joined([{ ...first, text: first.text.slice(4) }, ...rest]) : [first, ...rest];
        if (box) Object.assign(item, { kind: 'check', checked: box[1] === 'x' });
      } else if (!/^(?:paragraph|list_item)_/.test(type)) throw new Error(`${type} in a list`);
    }
    return found;
  }
  function table(): SavedTable {
    const rows: string[][] = [], align: (Align | undefined)[] = [];
    for (; tokens[at]!.type !== 'table_close'; at++) {
      const token = tokens[at]!;
      if (token.type === 'tr_open') rows.push([]);
      if (token.type === 'th_open') align.push(token.attrGet('style')?.split(':')[1] as Align | undefined);
      if (token.type === 'inline') rows.at(-1)!.push(textOf(piecesIn(token.children!)));
    }
    return savedTable({ headers: rows[0]!, rows: rows.slice(1) }, align);
  }
  function blocks(): Saved[] {
    const out: Saved[] = [], list: FlatItem[] = [];
    for (; at < tokens.length; at++) {
      const token = tokens[at]!, { type, content } = token;
      if (type.endsWith('list_open')) {
        list.push(...items(0));
        continue;
      }
      out.push(...listsFrom(list.splice(0)));
      if (type === 'blockquote_close' || content.trim() === '</details>') return out;
      if (type === 'inline') {
        const [first, ...rest] = token.children!, { tag } = tokens[at - 1]!;
        if (first?.type === 'image' && !rest.length) out.push(image(decodeURI(first.attrGet('src')!), first.content, first.attrGet('title') ?? ''));
        else out.push(tag === 'p' ? paragraph(piecesIn(token.children!)) : heading(Number(tag[1]), piecesIn(token.children!)));
      } else if (type === 'blockquote_open') {
        at++;
        out.push(quote(blocks().flatMap((block, i) => [...(i ? [plain('\n\n')] : []), ...piecesOf((block as SavedElement).children)])));
      } else if (type === 'fence') out.push(code(content.replace(/\n$/, ''), token.info));
      else if (type === 'hr') out.push(divider());
      else if (type === 'table_open') out.push(table());
      else if (type === 'html_block') {
        const page = document.createElement('div');
        page.innerHTML = content;
        const title = page.querySelector('summary');
        if (!title) throw new Error(`${content} is no block of this editor`);
        at++;
        out.push(toggle(page.querySelector('details')!.open, [paragraph(joined(shown(title))), ...blocks()]));
      } else if (!/^(?:paragraph|heading)_/.test(type)) throw new Error(`${type} is no block of this editor`);
    }
    return [...out, ...listsFrom(list)];
  }
  return blocks();
}

/** Without what no Markdown can say: empty lines. Cells are Markdown for the editor, and text for a reader. */
const sayable = (nodes: Saved[]): Saved[] =>
  nodes.flatMap((node): Saved[] => {
    if (node.type === 'paragraph' && !piecesOf((node as SavedElement).children).length) return [];
    if (node.type === 'toggle') {
      const [title, ...body] = (node as SavedElement).children;
      return [{ ...node, children: [title!, ...sayable(body)] } as SavedElement];
    }
    const table = node as SavedTable, text = (cell: string) => textOf(readInline(cell));
    return [node.type === 'table' ? ({ ...table, headers: table.headers.map(text), rows: table.rows.map((row) => row.map(text)) } as SavedTable) : node];
  });

function agrees(nodes: Saved[]): string {
  const markdown = writeMarkdown(documentOf(nodes)), ours = outline(sayable(nodes));
  let theirs = '';
  try {
    theirs = outline(sayable(read(markdown)));
  } catch (error) {
    theirs = String(error);
  }
  if (theirs !== ours) {
    const [a, b] = [theirs.split('\n'), ours.split('\n')], at = b.findIndex((line, i) => line !== a[i]);
    throw new Error(`${JSON.stringify(markdown)}\n reads as ${a[at < 0 ? b.length : at]}\n not       ${b[at]}`);
  }
  return markdown;
}

const item = (text: string, kind: FlatItem['kind'], level = 0, number = 1, checked = false): FlatItem => ({ level, kind, number, checked, pieces: [plain(text)] });
const KINDS = ['bullet', 'number', 'check'] as const;

/** Changes the last word of the note, as a person would. */
function edited(source: string): Saved[] {
  const nodes = readMarkdown(source).root.children;
  let node: any = nodes.at(-1);
  while (node.children) node = node.children.at(-1);
  node.text += '!';
  return nodes;
}

test('lists in lists', () => {
  expect(agrees(listsFrom([item('a', 'check'), item('b', 'check', 1, 1, true), item('c', 'check', 2), item('d', 'check')]))).toBe('- [ ] a\n    - [x] b\n        - [ ] c\n- [ ] d');
  expect(agrees(edited('- [ ] a\n  - [x] b\n  - c\n- [x] d'))).toBe('- [ ] a\n    - [x] b\n    - c\n- [x] d!');
  for (const number of [0, 1, 9, 100, 123456]) {
    for (const first of KINDS) for (const second of KINDS) for (const third of KINDS) {
      agrees(listsFrom([item('a', first, 0, number), item('b', second, 1, number), item('c', third, 2, number), item('d', second, 1), item('e', first)]));
    }
  }
});

test('an item that is more than one step deeper than the one above it', () => {
  expect(agrees(listsFrom([item('a', 'bullet'), item('b', 'bullet', 2), item('c', 'bullet', 1)]))).toBe('- a\n    - b\n    - c');
  const first = listsFrom([item('x', 'bullet'), item('a', 'bullet', 1), item('b', 'bullet')]);
  (first[0] as SavedList).children.shift();
  expect(agrees(first)).toBe('- a\n- b');
});

test('text in angle brackets shows', () => {
  for (const text of ['Vec<T>', 'if a<b and c>d', 'Vec<string> and List<T>', 'see <!-- x --> y', '</p> x', '<?php ?>', 'a <T>\nb']) {
    agrees([paragraph([plain(text)])]);
    agrees([quote([plain(text)])]);
    agrees([paragraph([plain('A '), plain(text, { bold: true })])]);
    if (!text.includes('\n')) agrees([heading(2, [plain(text)])]);
  }
  expect(agrees([paragraph([plain('a<b and c>d')])])).toBe('a\\<b and c>d');
  expect(agrees([paragraph([plain('1 < 2, x<y')])])).toBe('1 < 2, x<y');
  for (const source of ['Use Vec&lt;String&gt; in the tail', 'Vec\\<String> in the tail']) expect(agrees(edited(source))).toBe('Use Vec\\<String> in the tail\\!'.slice(source.startsWith('U') ? 0 : 4));
});

test('pictures and tags between words stay when something else changes', () => {
  for (const source of [
    'Click ![icon](icon.png) to open.', 'Press <kbd>K</kbd> now.', 'H<sub>2</sub>O is water.', '[![Build](https://x.org/b.svg)](https://x.org) Status', '**Tip:** a \\*b\\* <kbd>K</kbd> c',
    '# A <img src="a.png?x=1&amp;y=2" width=20> b', '> Press <kbd>K</kbd>\\\n> now', '- one ![icon](icon.png) a\n- two', '1. one <kbd>K</kbd> a\n    - two', 'a <!-- note --> b', '<kbd>K</kbd> first',
    '<details>\n<summary>Press <kbd>K</kbd></summary>\n\nx\n\n</details>',
  ]) {
    const now = writeMarkdown(documentOf(edited(source)));
    expect(now.replace(/\\?!(\n\n<\/details>)?$/, '$1')).toBe(source);
    // Again, as when the note is saved and changed once more.
    expect(writeMarkdown(documentOf(edited(now)))).toStartWith(now.replace(/\\?!(\n\n<\/details>)?$/, ''));
  }
});

test('the same signs show when a person types them', () => {
  const typed = (source: string, text: string) => {
    const nodes = readMarkdown(source).root.children as any[];
    nodes[0].children.at(-1).text += text;
    return writeMarkdown(documentOf(nodes));
  };
  expect(typed('Press <kbd>K</kbd> now', ' <T> ![a](b)')).toBe('Press <kbd>K</kbd> now \\<T> \\!\\[a\\](b)');
  // In the file these were text as well.
  expect(typed('`<kbd>` and \\<sup>', ' <kbd>')).toBe('`<kbd>` and \\<sup> \\<kbd>');
  expect(typed('<b>x</b> and', ' <b>')).toBe('**x** and \\<b>');
});

test('a list that starts at 0', () => {
  expect(agrees(edited('0. a\n1. b'))).toBe('0. a\n1. b!');
});

test('line breaks keep what they are', () => {
  const kinds = (source: string) => {
    const wanted = writeMarkdown(documentOf(edited(source)));
    return [wanted, parser.renderInline(wanted.replace(/^(?:>|-) ?/gm, '')).match(/<br>/g)?.length ?? 0];
  };
  expect(kinds('a  \nb')).toEqual(['a\\\nb!', 1]);
  expect(kinds('a   \nb\\\nc')).toEqual(['a\\\nb\\\nc!', 2]);
  expect(kinds('a\nb')).toEqual(['a\nb!', 0]);
  expect(kinds('a \nb')).toEqual(['a\nb!', 0]);
  // One kind for a block: a real break is never lost.
  expect(kinds('a\nb  \nc')).toEqual(['a\\\nb\\\nc!', 2]);
  expect(kinds('a<br>b\nc')).toEqual(['a\\\nb\\\nc!', 2]);
  expect(kinds('> a  \n> b')).toEqual(['> a\\\n> b!', 1]);
  expect(kinds('- a\n  b\n- c  \n  d')).toEqual(['- a\\\n  b\n- c\\\n  d!', 2]);
});

test('the title of a section is HTML', () => {
  const title = (pieces: Piece[]) => agrees([toggle(false, [paragraph(pieces), paragraph([plain('x')])])]).split('\n')[1];
  expect(title([plain('Big', { bold: true }), plain(' '), plain('i', { italic: true }), plain('s', { strike: true }), plain('u', { underline: true })])).toBe('<summary><b>Big</b> <i>i</i><del>s</del><u>u</u></summary>');
  expect(title([plain('a <b> & `c`', { code: true })])).toBe('<summary><code>a &lt;b&gt; &amp; `c`</code></summary>');
  expect(title([plain('here', { link: { url: 'https://example.com/?a=1&b="', title: 'T "x"' } })])).toBe('<summary><a href="https://example.com/?a=1&amp;b=&quot;" title="T &quot;x&quot;">here</a></summary>');
  expect(title([plain('Q&A, 2 * 3, snake_case')])).toBe('<summary>Q&amp;A, 2 * 3, snake_case</summary>');
  for (const text of ['**x**', '[x](y)', '`x`', '\\*', '&amp;', '&copy', '&#42;', '</summary>', '<b>x</b>', '<!-- x', 'a\\', '~~x~~', '# x', '![x](y)', '<code>x</code>', '*']) {
    for (const marks of [{}, { bold: true }, { code: true }, { link: { url: 'https://example.com' } }] as Marks[]) title([plain(text, marks), plain(' end')]);
  }
  // Notes that have Markdown in a title keep it until somebody changes the section.
  const old = '<details>\n<summary>A **b**</summary>\n\nx\n\n</details>';
  expect(writeMarkdown(readMarkdown(old))).toBe(old);
  expect(writeMarkdown(documentOf(edited(old)))).toBe('<details>\n<summary>A <b>b</b></summary>\n\nx!\n\n</details>');
});

test('random notes', () => {
  let state = Number(process.env.SEED ?? 7);
  const below = (limit: number) => {
    state = (Math.imul(state, 1103515245) + 12345) & 0x7fffffff;
    return Math.floor((state / 0x80000000) * limit);
  };
  const of = <T>(list: readonly T[]): T => list[below(list.length)]!;
  const WORDS = ['a', 'word', 'two words', '1.', '-', '#', '*', '**', '_', 'a_b', '`', '[x]', '(y)', '<b>', '&amp;', '|', '~~', '!', '\\', 'é', '=', '+', '>', '1986. A'];
  const text = () => Array.from({ length: 1 + below(3) }, () => of(WORDS)).join(of([' ', '', ' ']));
  const pieces = (breaks = true): Piece[] =>
    joined(Array.from({ length: 1 + below(3) }, (_, at) => {
      const marks: Marks = {};
      if (!below(4)) marks.bold = true;
      if (!below(4)) marks.italic = true;
      if (!below(6)) marks.strike = true;
      if (!below(6)) marks.underline = true;
      if (!below(6)) marks.code = true;
      if (!below(6)) marks.link = { url: 'https://example.com/a(b)?c=d&e', ...(below(2) ? { title: 'T' } : {}) };
      return [...(at && breaks && !below(4) ? [plain('\n')] : []), plain(text(), marks)];
    }).flat());
  const block = (depth = 0): Saved[] => {
    switch (below(depth ? 8 : 9)) {
      case 0: return [heading(1 + below(6), pieces(false))];
      case 1: case 2: {
        let deepest = 0;
        return listsFrom(Array.from({ length: 1 + below(6) }, () => {
          const level = below(deepest + 1);
          deepest = Math.min(level + 1, 3);
          return { level, kind: of(KINDS), number: of([0, 1, 7, 120]), checked: !below(2), pieces: below(6) ? pieces() : [] };
        }));
      }
      case 3: return [quote(pieces())];
      case 4: return [code(text(), of(['', 'swift']))];
      case 5: return [divider()];
      case 6: return [savedTable({ headers: ['A', 'x | y'], rows: [[of(['1', 'two words', '1\n2']), 'b']] }, [of([undefined, 'left', 'right', 'center'] as const)])];
      case 8: return [toggle(!below(2), [paragraph(pieces(false)), ...block(1), ...block(1)])];
      default: return [paragraph(pieces())];
    }
  };
  let wrong = 0;
  for (let round = 0; round < Number(process.env.ROUNDS ?? 3000); round++) {
    const nodes: Saved[] = [];
    for (let count = 1 + below(4); count > 0; count--) nodes.push(...block().filter((node) => node.type !== 'list' || nodes.at(-1)?.type !== 'list'));
    try { agrees(nodes); } catch (error) { if (wrong++ < 25) console.log(String(error)); }
  }
  expect(wrong).toBe(0);
}, 60_000);
