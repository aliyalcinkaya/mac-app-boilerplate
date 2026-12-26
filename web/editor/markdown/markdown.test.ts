import { describe, expect, test } from 'bun:test';

import { outline, readMarkdown, writeMarkdown } from './blocks';
import {
  code, divider, documentOf, heading, image, listsFrom, paragraph, piecesOf, quote, toggle,
  type FlatItem, type Marks, type Piece, type Saved, type SavedDocument, type SavedElement,
} from './document';
import { savedTable } from './table';

/** More of both for a longer search: `ROUNDS=100000 SEED=5 bun test`. */
const ROUNDS = Number(process.env.ROUNDS ?? 6000);
const SEED = Number(process.env.SEED ?? 7);
const SEARCH_TIME = 60_000 + ROUNDS * 10;

const plain = (text: string, marks: Marks = {}): Piece => ({ text, marks });
const blocksOf = (source: string) => readMarkdown(source).root.children;
const item = (text: string, kind: FlatItem['kind'], level = 0, number = 1, checked = false): FlatItem => ({ level, kind, number, checked, pieces: text ? [plain(text)] : [] });
const reads = (source: string, expected: Saved[]) => expect(outline(blocksOf(source))).toBe(outline(expected));

describe('reading', () => {
  test('formatting', () => {
    reads('One **bold** and *italic* and ***both***', [paragraph([plain('One '), plain('bold', { bold: true }), plain(' and '), plain('italic', { italic: true }), plain(' and '), plain('both', { bold: true, italic: true })])]);
    reads('__bold__ _italic_ snake_case_name', [paragraph([plain('bold', { bold: true }), plain(' '), plain('italic', { italic: true }), plain(' snake_case_name')])]);
    const link = { url: 'https://example.com/x_(y)' };
    reads('<u>under</u> [a **b**](https://example.com/x_(y))', [paragraph([plain('under', { underline: true }), plain(' '), plain('a ', { link }), plain('b', { bold: true, link })])]);
    reads('2 * 3 * 4 and `a*b*c`', [paragraph([plain('2 * 3 * 4 and '), plain('a*b*c', { code: true })])]);
    reads('~~gone~~ ~kept~ ``a`b``', [paragraph([plain('gone', { strike: true }), plain(' ~kept~ '), plain('a`b', { code: true })])]);
    reads('<https://example.com>', [paragraph([plain('https://example.com', { link: { url: 'https://example.com' } })])]);
    reads('[a](x "Title")', [paragraph([plain('a', { link: { url: 'x', title: 'Title' } })])]);
  });
  test('blocks', () => {
    reads('# Title\nText below', [heading(1, [plain('Title')]), paragraph([plain('Text below')])]);
    reads('Title\n=====\n\nMore\n---', [heading(1, [plain('Title')]), heading(2, [plain('More')])]);
    reads('a\nb', [paragraph([plain('a\nb')])]);
    reads('---', [divider()]);
    reads('', [paragraph()]);
    reads('> quoted\n> twice', [quote([plain('quoted\ntwice')])]);
    reads('```swift\nlet a = 1\n\n- no\n```', [code('let a = 1\n\n- no', 'swift')]);
    reads('![A cat](files/cat.png "Tom")', [image('files/cat.png', 'A cat', 'Tom')]);
    reads('First\n\n\n\nafter a blank paragraph', [paragraph([plain('First')]), paragraph(), paragraph([plain('after a blank paragraph')])]);
    reads('| a | b |\n|:--|--:|\n| 1<br>2 | x \\| y |', [savedTable({ headers: ['a', 'b'], rows: [['1\n2', 'x | y']] }, ['left', 'right'])]);
    reads('<details>\n<summary>More</summary>\n\nInside\n\n- a\n\n</details>', [toggle(false, [paragraph([plain('More')]), paragraph([plain('Inside')]), ...listsFrom([item('a', 'bullet')])])]);
  });
  test('lists', () => {
    reads('- a\n  - b\n- c\n\n3. x\n1. y', [...listsFrom([item('a', 'bullet'), item('b', 'bullet', 1), item('c', 'bullet')]), ...listsFrom([item('x', 'number', 0, 3), item('y', 'number', 0, 4)])]);
    reads('- [ ] open\n- [x] done', listsFrom([item('open', 'check'), item('done', 'check', 0, 1, true)]));
    reads('1. a\n   - b\n     more\n2. c', listsFrom([item('a', 'number'), item('b\nmore', 'bullet', 1), item('c', 'number', 0, 2)]));
  });
});

// Every one has to come back letter for letter.
const SAMPLES = [
  'Hello, world.', '', '\n', '\n\n\n', 'a\n', 'a\n\n', '\na', 'a  \nb', 'a\\\nb', 'a\nb\nc', '   a', 'trailing  ', 'a\n\n\nb', 'a\n\n\n\n\n\nb', 'a\n  \nb',
  '# Title\n\nText with **bold**, *italic*, <u>underline</u> and [a link](https://example.com/a?b=c&d=e).',
  '# Title #\nText', '#Not a title', '#', '## ', '####### seven', 'Title\n===', 'Title\n---', 'two\nlines\n---', 'two\nlines\n===',
  '- one\n- two\n    - inner\n- three\n\n1. first\n2. second\n\nBetween\n\n3. third',
  '* one\n* two\n\n+ three', '- a\n\n- b\n\n- c', '- a\n\n  second paragraph\n- b', '- a\n  - b\n    - c\n      - d', '1) a\n2) b', '1. a\n1. b\n1. c', '- a\n- [ ] b\n- c', '1. a\n\n   ```js\n   x\n   ```\n2. b', '- # title in a list', '- > quote in a list', '- - a', '10. a\n11. b', '  - a\n  - b', '-\n- b', '- a\nlazy', '- a\n\nb', '- [x]', '- [ ] open task\n- [x] done task', '* [X] big', '1. [ ] numbered', '- a\n\n\n\n- b', '- a\n    code?', '- a\n\n      code in a list',
  '| a | b |\n|---|---|\n| 1 | 2 |', '| a | b |\n|---|---|\n| 1<br>2 | 3<br> |', 'a | b\n---|---\n1 | 2', '|a|b|\n|:-|-:|\n|1|', '| a |\n|---|', '| `a\\|b` | c |\n| --- | :---: |\n| **x** | [y](z) |', '| a | b |\n|---|\n| 1 | 2 |', 'text\n| a |\n|---|\n| b |\ntext',
  '> quoted\n> twice', '> a\n>\n> b', '>a', '> > nested', '> - list\n> - in quote', '> [!NOTE]\n> Something', '> # Title', '> a\nlazy', '> ```\n> code\n> ```',
  '```swift\nlet a = b * c\n# not a heading\n\n- not a list\n```', '~~~\na\n~~~', '````md\n```\n````', '```\nnever closed', '``` js title="x"\na\n```', '    indented\n\n    code', '\tcode', '```\n```', '   ```\n   a\n   ```',
  '![alt](https://example.com/a.png) and `code *x*`', '![alt](a.png)', '![](a.png)', '![a](b.png "Title")', '![a](<my file.png>)', '![a][ref]', '![a](b.png){width=50}',
  'a & b < c > d, 100% #tag @name a_b_c ~x~', '<https://example.com>', 'https://example.com', '[a](<b c>)', "[a](b 'c')", '[a][b]\n\n[b]: https://example.com "Title"', '[b]: x\n[c]: y', 'Text[^1].\n\n[^1]: A note\n    that goes on.', '&copy; &nbsp; &#8212; &unknown;', '\\*not\\* \\# \\q',
  '---', '***', '* * *', '___', '- - -', 'a\n\n---\n\nb', 'a\n***\nb',
  '<div align="center">\n  <img src="a.png">\n</div>', '<div>\n\n**inside**\n\n</div>', '<!-- a comment -->', '<!--\na\n\nb\n-->\n\ntext', '<br>', 'a<br/>b', 'a <kbd>K</kbd> b', '<script>\nlet a\n\nlet b\n</script>', '<table>\n<tr><td>1</td></tr>\n</table>', '<video src="a.mp4"></video>', '<u>open', '<b>a</b> <i>b</i> <del>c</del>',
  '<details>\n<summary>More</summary>\n\nInside\n\n</details>', '<details open>\n<summary>A *b*</summary>\nInside\n</details>', '<details><summary>One line</summary>x</details>', '<details>\n<summary>A</summary>\n\n<details>\n<summary>B</summary>\n\nc\n\n</details>\n\n</details>', '<details>\nno summary\n</details>', '<details>\n<summary>never closed</summary>',
  '---\ntitle: A\ntags: [a, b]\n---\n\n# Text', '---\n\ntext\n\n---', '$$\nx = y\n$$', '$$x$$', 'Costs $5 and $6', ':::note\nHello\n:::', '[[Wiki link]] and ==mark== and H~2~O and x^2^', '{{< short code >}}', '- [ ] a\n    - [x] b', 'Term\n: Definition', '**a**b**', '*a **b* c**', '`` ` ``', '`a', '**bold\nover lines**', '***a** b*', '_a_b_', '**a**', '** a **', '\\', 'a\\', '\u00a0a', 'é 👩‍👩‍👧 日本語', '#\ttab', 'a\tb', '1986\\. A year', '1986. A year', '\\- a', '&#32; a',
];

describe('keeping', () => {
  test.each(SAMPLES.map((sample) => [JSON.stringify(sample), sample]))('%s', (_, sample) => {
    expect(writeMarkdown(readMarkdown(sample))).toBe(sample);
    // The document alone is enough, after it has been saved.
    expect(writeMarkdown(JSON.parse(JSON.stringify(readMarkdown(sample))))).toBe(sample);
  });

  test('all of them in one note', () => {
    const note = SAMPLES.filter((sample) => sample.trim()).join('\n\n');
    expect(writeMarkdown(readMarkdown(note))).toBe(note);
  });

  test('an edit changes its own block only', () => {
    const random = generator(3);
    // These run to the end of the note, so nothing can stand below them.
    const open = new Set(['```\nnever closed']);
    const around = SAMPLES.filter((sample) => sample.trim() && sample === sample.trim() && !open.has(sample) && !sample.startsWith('---\ntitle'));
    for (let round = 0; round < 1500; round++) {
      const [above, below] = [random.of(around), random.of(around)];
      const note = readMarkdown(`${above}\n\nchange me\n\n${below}`);
      const at = note.root.children.findIndex((node) => 'children' in node && piecesOf((node as SavedElement).children)[0]?.text === 'change me');
      if (at < 0) continue;
      (note.root.children[at] as SavedElement).children = paragraph([plain('changed '), plain('here', { bold: true })]).children;
      expect(writeMarkdown(note)).toBe(`${above}\n\nchanged **here**\n\n${below}`);
    }
  });

  test('a changed list keeps what the others look like', () => {
    const note = readMarkdown('Intro\nline\n\n* a\n* b\n\n#  Title  #\n\nEnd\n');
    (note.root.children[1] as SavedElement).children.pop();
    expect(writeMarkdown(note)).toBe('Intro\nline\n\n- a\n\n#  Title  #\n\nEnd\n');
  });
});

// Text a person types is not Markdown, whatever it looks like.
const TYPED = [
  '# not a heading', '- not a list', '1. not a list', '12) no', '*stars*', '**', 'a*b*c', '[x](y)', '[x]', '[ ] a', '\\', '\\*', 'ends \\', '<u>', '<b>x</b>', '&amp;', '&#32;', '`', '``x`', '  leading', 'trailing  ', ' ', '\t', '```', '~~~', '~~x~~', '~',
  'a\n- b', 'a\n# b', 'a \n b', 'a\\\nb', '\n', 'a\n', '<br>', 'a<br>', 'a\n\n', 'a\n\n\nb', '---', '***', '===', 'a\n===', 'a\n---', '_x_', '<https://a.b>', '![a](b)', '👩‍👩‍👧 é', '+ x', '-', '1.', '> x', '| a |\n|---|', 'a | b\n--- | ---\nc | d', '<div>', '<!-- x -->', '<details>', '</details>', '<summary>', '$$', '[a]: b', '[^1]: b', '    code', '\u00a0', '\u2028', '*', '__a__', '`a` b `c`', '`a', '\\\\', ']', ')', '<', '>', '!', '![', '&', '&lt', ':::',
];
const MARKS: Marks[] = [{}, { bold: true }, { italic: true, link: { url: 'https://example.com/a(b' } }, { strike: true, underline: true }, { bold: true, italic: true, strike: true, underline: true }];

const survives = (note: SavedDocument) => {
  const markdown = writeMarkdown(note);
  const back = outline(readMarkdown(markdown).root.children);
  const wanted = outline(note.root.children);
  if (back !== wanted) throw new Error(`${JSON.stringify(markdown)}\n reads as ${back}\n not       ${wanted}`);
  expect(writeMarkdown(readMarkdown(markdown))).toBe(markdown);
};

test.each(TYPED.map((text) => [JSON.stringify(text), text]))('typed text stays text: %s', (_, text) => {
  for (const marks of MARKS) {
    const pieces = [plain(text, marks)];
    const shapes: Saved[][] = [
      [paragraph(pieces)], [quote(pieces)], [heading(2, pieces)], [toggle(true, [paragraph(pieces.filter(() => !text.includes('\n'))), paragraph(pieces)])],
      ...(['bullet', 'number', 'check'] as const).map((kind) => listsFrom([{ ...item('', kind), pieces }, { ...item('', kind, 1), pieces }])),
      [paragraph([plain('a')]), paragraph(pieces), paragraph([plain('b')])],
    ];
    for (const shape of shapes) survives(documentOf(shape));
  }
  for (const shape of [[code(text, 'x')], [image('a b', text.replaceAll('\n', ' '), 'say "hi"')], [savedTable({ headers: [text, 'b'], rows: [['a', text]] })]]) survives(documentOf(shape));
});

test('random notes survive', () => {
  const random = generator(SEED);
  const parts = ['a', 'word', ' ', '  ', '*', '**', '_', '`', '[', ']', '(', ')', '<', '>', 'u', '/', '\\', '#', '-', '+', '1.', '2)', '!', '&', 'amp;', '~', '~~', '|', '.', ',', 'é', '\n', '<u>', '</b>', '](x)', '\t', '=', '"', '---', '$$', ':', '[x]', '<!--', '-->', '```'];
  const text = (most: number) => Array.from({ length: 1 + random.below(most) }, () => random.of(parts)).join('');
  const pieces = (oneLine = false) =>
    Array.from({ length: random.below(4) }, () => {
      const marks: Marks = {};
      if (random.below(3) === 0) marks.bold = true;
      if (random.below(3) === 0) marks.italic = true;
      if (random.below(4) === 0) marks.underline = true;
      if (random.below(5) === 0) marks.strike = true;
      if (random.below(6) === 0) marks.code = true;
      if (random.below(5) === 0) marks.link = { url: 'https://example.com/a%20b)' };
      const written = text(4);
      return plain(oneLine ? written.replaceAll('\n', '') : written, marks);
    });
  const block = (depth: number): Saved[] => {
    switch (random.below(depth ? 9 : 10)) {
      case 0: return [heading(1 + random.below(6), pieces())];
      case 1: case 2: {
        let deepest = 0;
        return listsFrom(Array.from({ length: 1 + random.below(5) }, () => {
          const level = Math.min(random.below(3), deepest);
          deepest = level + 1;
          return { level, kind: random.of(['bullet', 'number', 'check'] as const), number: 1, checked: random.below(2) === 0, pieces: pieces() };
        }));
      }
      case 3: return [quote(pieces())];
      case 4: return [code(text(6), random.of(['', 'swift']))];
      case 5: return [divider()];
      case 6: return [savedTable({ headers: [text(3), text(3)], rows: [[text(3), text(3)]] }, [random.of([undefined, 'left', 'right', 'center'] as const)])];
      case 9: return [toggle(random.below(2) === 0, [paragraph(pieces(true)), ...Array.from({ length: 1 + random.below(2) }, () => block(1)).flat()])];
      default: return [paragraph(pieces())];
    }
  };
  for (let round = 0; round < ROUNDS; round++) {
    const nodes: Saved[] = [];
    // Two lists side by side are one in Markdown.
    for (let count = 1 + random.below(5); count > 0; count--) nodes.push(...block(0).filter((node) => node.type !== 'list' || nodes.at(-1)?.type !== 'list'));
    survives(documentOf(nodes));
  }
}, SEARCH_TIME);

test('any Markdown at all is kept', () => {
  const random = generator(SEED + 1);
  const parts = ['a', 'word ', '\n', '\n', '\n\n', '\n    ', '\n  ', '\n\t', '- ', '* ', '1. ', '2) ', '[ ] ', '# ', '> ', '```', '~~~', '---', '===', '|', '|---|', '| a |', ':-:', '<div>', '</div>', '<!--', '-->', '<details>', '<summary>', '</summary>', '</details>', '$$', '[a]: b', '![a](b)', '\\', '`', '**', '_', '<br>', '&#32;', '  ', '\u00a0', '\u2028'];
  for (let round = 0; round < ROUNDS * 2; round++) {
    const source = Array.from({ length: 1 + random.below(14) }, () => random.of(parts)).join('');
    const back = writeMarkdown(readMarkdown(source));
    if (back !== source) throw new Error(`${JSON.stringify(source)}\n became ${JSON.stringify(back)}`);
  }
}, SEARCH_TIME);

test('deeper items stand below long numbers and long labels', () => {
  const list = documentOf(listsFrom([item('a', 'number', 0, 100), item('b', 'bullet', 1), item('c', 'number', 0, 101)]));
  expect(writeMarkdown(list)).toBe('100. a\n     - b\n101. c');
  survives(list);
  survives(documentOf([paragraph([plain('a`]: b', { link: { url: 'x' } }), plain('`')])]));
});

test('a space after a backslash in a title leaves the rest of the note alone', () => {
  const rest = '* star\n* list\n\nAn _old_ note[^1] with **bold** text\n\n';
  for (const space of [' ', '\t']) {
    const note = readMarkdown(`${rest}<details>\n<summary>Files in C:\\temp\\</summary>\n\nx\n\n</details>\n\n<div align="center">Hi</div>`);
    const title = (note.root.children[2] as SavedElement).children[0] as SavedElement;
    title.children = paragraph([plain(`Files in C:\\temp\\${space}`)]).children;
    expect(writeMarkdown(note)).toStartWith(rest);
    survives(note);
  }
});

test('a table that does not fit is kept as it is written', () => {
  const row = (width: number) => `|${' x |'.repeat(width)}`, rule = (width: number) => `|${' --- |'.repeat(width)}`;
  const tables = {
    uneven: '| a | b |\n| --- | --- |\n| 1<br>2 | 2 | 3 \\| 4 |',
    wide: [row(21), rule(21), row(21)].join('\n'),
    long: [row(1), rule(1), ...Array(501).fill(row(1))].join('\n'),
    cell: `| a |\n| --- |\n| ${'x'.repeat(5001)} |`,
    heading: `| ${'x'.repeat(501)} |\n| --- |\n| 1 |`,
  };
  for (const table of Object.values(tables)) {
    const note = readMarkdown(`${table}\n\nbelow`);
    expect(note.root.children).toHaveLength(2);
    (note.root.children[1] as SavedElement).children = paragraph([plain('changed')]).children;
    expect(writeMarkdown(note)).toBe(`${table}\n\nchanged`);
    const edited = table.replace(/x \|$|4 \|$|1 \|$/, 'new |');
    (note.root.children[0] as SavedElement).children = code(edited, '').children;
    expect(writeMarkdown(note)).toBe(`${edited}\n\nchanged`);
  }
});

test('Windows line ends stay', () => {
  for (const note of ['a\r\n\r\n* b\r\n* c\r\n', '```\r\nx\r\n```', 'a\r\nb\r\nc']) expect(writeMarkdown(readMarkdown(note))).toBe(note);
  expect(writeMarkdown(readMarkdown('a\r\nb\nc\nd'))).toBe('a\nb\nc\nd');
});

test('an open comment above a long note is quick, and only it is spelled out', () => {
  const rest = Array.from({ length: 800 }, (_, at) => `* item ${at}\n\nText ${at}\nmore`).join('\n\n');
  const note = readMarkdown(`<!-- c -->\n\n${rest}`);
  (note.root.children[0] as SavedElement).children = code('<!-- c', '').children;
  const start = process.cpuUsage();
  expect(writeMarkdown(note)).toBe(`\`\`\`markdown\n<!-- c\n\`\`\`\n\n${rest}`);
  expect(process.cpuUsage(start).user / 1000).toBeLessThan(3000); // Not the clock, which also counts what else the Mac does.
});

test('a long note is quick', () => {
  const note = SAMPLES.filter((sample) => sample.trim()).join('\n\n').repeat(40);
  const start = process.cpuUsage();
  const read = readMarkdown(note);
  writeMarkdown(read);
  expect(note.length).toBeGreaterThan(80_000);
  expect(process.cpuUsage(start).user / 1000).toBeLessThan(3000); // Not the clock, which also counts what else the Mac does.
});

function generator(seed: number) {
  let state = seed;
  const next = () => {
    state = (state + 0x6d2b79f5) | 0;
    let value = Math.imul(state ^ (state >>> 15), 1 | state);
    value = (value + Math.imul(value ^ (value >>> 7), 61 | value)) ^ value;
    return ((value ^ (value >>> 14)) >>> 0) / 4294967296;
  };
  const below = (limit: number) => Math.floor(next() * limit);
  return { below, of: <T>(list: readonly T[]): T => list[below(list.length)]! };
}
