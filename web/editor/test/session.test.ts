import { pause } from './dom';
import { afterEach, beforeEach, describe, expect, test } from 'bun:test';
import { $createParagraphNode, $createTextNode, $getRoot, $isElementNode, REDO_COMMAND, UNDO_COMMAND } from 'lexical';

import { readMarkdown, writeMarkdown } from '../markdown/blocks';
import type { SavedDocument } from '../markdown/document';
import { onNotice } from '../notice';
import type { Incoming } from '../protocol';
import { Session } from '../session';
import { addOption, editAxis, setFormat, setKind, styleOf } from '../table/format';
import { $isTableNode, type TableNode } from '../table/node';

let sent: [string, any][], session: Session, stop: () => void;
const all = (name: string) => sent.filter(([one]) => one === name).map(([, value]) => value);
const last = (name: string) => all(name).at(-1);
const load = (id: string, markdown?: string, more: Partial<Incoming['load']> = {}) => session.load({ id, markdown, ...more });
const write = (text: string) =>
  session.editor.update(() => {
    $getRoot().append($createParagraphNode().append($createTextNode(text)));
  }, { discrete: true });
const shown = () => session.editor.read(() => $getRoot().getTextContent());

beforeEach(() => {
  sent = [];
  document.body.innerHTML = '<div contenteditable="true"></div>';
  session = new Session((name, value) => void sent.push([name, value]));
  session.editor.setRootElement(document.body.firstElementChild as HTMLElement);
  stop = session.start();
});
afterEach(() => {
  stop();
  session.editor.setRootElement(null);
});

describe('loading', () => {
  test('opening a note reports no change', async () => {
    load('a', '* one\n* two\n\n<div>raw</div>');
    session.flush();
    await pause(400);
    expect(all('changed')).toEqual([]);
    expect(all('problem')).toEqual([]);
  });
  test('a change is reported once, with both forms, and counted', async () => {
    load('a', 'one');
    write('two');
    await pause(400);
    session.flush();
    expect(all('changed').map(({ id, revision, markdown }) => [id, revision, markdown])).toEqual([['a', 1, 'one\n\ntwo']]);
    expect(writeMarkdown(last('changed').document)).toBe('one\n\ntwo');
  });
  test('what is not saved yet is reported before another note shows', () => {
    load('a', 'one');
    write('two');
    load('b', 'other');
    expect(last('changed')).toMatchObject({ id: 'a', markdown: 'one\n\ntwo' });
    expect(shown()).toBe('other');
    expect(last('state')).toMatchObject({ id: 'b', canUndo: false, canRedo: false });
  });
  test('a newer version of the same note can be undone', () => {
    load('a', 'mine');
    load('a', 'theirs');
    expect(shown()).toBe('theirs');
    session.editor.dispatchCommand(UNDO_COMMAND, undefined);
    expect(shown()).toBe('mine');
    session.editor.dispatchCommand(REDO_COMMAND, undefined);
    expect(shown()).toBe('theirs');
  });
  test('the app may give back what it was told', () => {
    load('a', 'one');
    write('two');
    session.flush();
    const { editorState } = session.history.current!;
    load('a', last('changed').markdown);
    expect(session.history.current!.editorState).toBe(editorState);
  });
});

describe('a newer version while the person types', () => {
  const undo = () => session.editor.dispatchCommand(UNDO_COMMAND, undefined);
  const reports = () => all('changed').map(({ revision, markdown }) => [revision, markdown]);
  test('both texts are reported, the last one is on screen, and the typed one is one undo away', async () => {
    load('a', 'one');
    write('typed');
    load('a', 'theirs');
    expect(reports()).toEqual([[1, 'one\n\ntyped'], [2, 'theirs']]);
    expect(shown()).toBe('theirs');
    undo();
    expect(shown()).toBe('one\n\ntyped');
    await pause(400);
    expect(reports().at(-1)).toEqual([3, 'one\n\ntyped']);
  });
  test('it takes the place of what was reported before', () => {
    load('a', 'one');
    write('typed');
    session.flush();
    load('a', 'theirs');
    expect(reports()).toEqual([[1, 'one\n\ntyped'], [2, 'theirs']]);
    load('a', 'one');
    expect(reports().at(-1)).toEqual([3, 'one']);
  });
  test.each([
    { ...readMarkdown('theirs'), format: 2 },
    { format: 1, root: { type: 'root', children: [{ type: 'card' }] } },
  ])('one that cannot be read is not reported', async (document) => {
    load('a', 'one');
    write('typed');
    load('a', undefined, { document: document as any });
    await pause(400);
    expect(reports()).toEqual([[1, 'one\n\ntyped']]);
    expect(last('problem').kind).toBe('document');
    expect(session.editor.isEditable()).toBe(false);
    load('a', 'fine');
    expect(reports().at(-1)).toEqual([2, 'fine']);
  });
  test('an older report that comes back does not replace what was typed since', () => {
    load('a', 'one');
    write('two');
    session.flush();
    const { markdown, document } = last('changed');
    const mixed = { root: { ...document.root, children: document.root.children.map((node: object) => Object.fromEntries(Object.entries(node).reverse())) }, format: document.format };
    write('three');
    for (const more of [{}, { document }, { document: mixed }]) load('a', markdown, more);
    expect(shown()).toBe('one\n\ntwo\n\nthree');
    session.flush();
    expect(reports()).toEqual([[1, 'one\n\ntwo'], [2, 'one\n\ntwo\n\nthree']]);
  });
  test('nothing is reported when nothing was typed', () => {
    load('a', 'one');
    load('a', 'theirs');
    session.flush();
    expect(reports()).toEqual([]);
  });
  test('one that waits for a letter is dropped when another note shows', async () => {
    const root = session.editor.getRootElement()!, { isComposing } = session.editor;
    load('a', 'one');
    session.editor.isComposing = () => true;
    load('a', 'older');
    load('a', 'newer');
    expect(shown()).toBe('one');
    session.editor.isComposing = isComposing;
    root.dispatchEvent(new Event('compositionend'));
    await pause(20);
    expect(shown()).toBe('newer');
    session.editor.isComposing = () => true;
    load('a', 'late');
    session.editor.isComposing = isComposing;
    load('b', 'other');
    root.dispatchEvent(new Event('compositionend'));
    await pause(20);
    expect(shown()).toBe('other');
  });
});

test('a file with Windows line ends keeps them', () => {
  const lines = (text: string) => text.replaceAll('\n', '\r\n');
  load('a', lines('one\n\n* a\n* b\n'));
  write('two');
  expect(session.now().markdown).toBe(lines('one\n\n* a\n* b\n\ntwo'));
  load('b', 'one');
  write('two');
  expect(session.now().markdown).toBe('one\n\ntwo');
});

test('a text that does not fit in a cell changes nothing', () => {
  const notices: string[] = [], stopNotices = onNotice((message) => void notices.push(message));
  load('t', '| a |\n| --- |\n| 1 |');
  session.editor.update(() => {
    const node = $getRoot().getFirstChild() as unknown as TableNode;
    node.setCell(0, 0, 'x'.repeat(5001));
    node.setHeader(0, 'x'.repeat(501));
  }, { discrete: true });
  expect(session.now().markdown).toBe('| a |\n| --- |\n| 1 |');
  expect(notices).toHaveLength(2);
  stopNotices();
});

describe('the saved document', () => {
  const colored = (text: string): SavedDocument => {
    const document = readMarkdown(text);
    (document.root.children[0] as any).children[0].style = 'font-size: 24px;';
    return document;
  };
  const size = () => session.editor.read(() => session.editor.getEditorState().toJSON().root.children[0] as any).children[0].style;
  test('is used while it says the same as the Markdown', () => {
    load('a', 'text', { document: colored('text') });
    expect(size()).toBe('font-size: 24px;');
  });
  test('is used too when an older version has spelled the same in another way', () => {
    const markdown = 'Press \\<kbd>K\\</kbd>';
    load('a', markdown, { document: colored('Press <kbd>K</kbd>') });
    expect(size()).toBe('font-size: 24px;');
    expect(session.now().markdown).toBe(markdown);
    const section = readMarkdown('<details>\n<summary>T</summary>\n\nx ![i](a.png)\n\n</details>');
    (section.root.children[0] as any).children[1].children[0].style = 'font-size: 24px;';
    load('b', '<details>\n<summary>T</summary>\n\nx \\!\\[i\\](a.png)\n\n</details>', { document: section });
    expect(session.now().document).toContain('font-size: 24px;');
    expect(all('changed')).toEqual([]);
  });
  test('gives way to Markdown that somebody else has changed', () => {
    load('a', 'changed', { document: colored('text') });
    expect(shown()).toBe('changed');
    expect(size()).toBe('');
    expect(all('problem')).toEqual([]);
  });
  test('keeps what Markdown cannot say when only the Markdown of the note on screen changes', () => {
    const saved = readMarkdown('# Trip\n\n| Seen | Cost |\n| --- | --- |\n| [x] | 1200 |\n\nlast\n\n\n\nsmall');
    (saved.root.children[1] as any).$ = { tableFormat: { row: [], column: [{ kind: 'checkbox' }, { kind: 'number', background: 'green' }], headerRow: true, headerColumn: false } };
    const markdown = writeMarkdown(saved), longer = markdown.replace('# Trip\n\n', '# Trip\n\nShort.\n\n').replace('last', 'new');
    load('a', markdown, { document: saved });
    load('a', longer);
    const table = () => session.editor.read(() => $getRoot().getChildren().find($isTableNode)!);
    expect(session.editor.read(() => styleOf(table()).column)).toEqual([{ kind: 'checkbox' }, { kind: 'number', background: 'green' }]);
    // The app has only the Markdown of this one, so it is told, although nobody typed.
    expect(all('changed')).toHaveLength(1);
    expect(last('changed')).toMatchObject({ id: 'a', revision: 1, markdown: longer });
    expect(JSON.stringify(last('changed').document)).toContain('"green"');
    session.editor.dispatchCommand(UNDO_COMMAND, undefined);
    expect(shown()).not.toContain('Short.');
    expect(session.now().markdown).toBe(markdown);
    expect(last('state').canUndo).toBe(false);
  });
  test('is not reported for a newer version that says nothing more', () => {
    load('a', '# Trip\n\n**one** and *two*\n\n- [ ] a\n\n| a |\n| :-- |\n| 1 |');
    load('a', '# Trip\n\nShort.\n\n**one** and *two*\n\n- [ ] a\n\n| a |\n| :-- |\n| 1 |');
    expect(all('changed')).toEqual([]);
  });
  test('can be broken without losing the note', () => {
    load('a', 'text', { document: { format: 1, root: { type: 'root', children: [{ type: 'nonsense' }] } } as any });
    expect(shown()).toBe('text');
    expect(last('problem').kind).toBe('document');
    expect(session.editor.isEditable()).toBe(true);
  });
  test('cannot be written over when it could not be read', () => {
    load('a', undefined, { document: { ...readMarkdown('text'), format: 2 } as any });
    expect(last('problem').kind).toBe('document');
    session.setEditable(true);
    expect(session.editor.isEditable()).toBe(false);
    session.flush();
    expect(all('changed')).toEqual([]);
    load('b', 'fine');
    expect(session.editor.isEditable()).toBe(true);
  });
});

test('every kind of block passes through the editor unchanged', () => {
  const samples = [
    '# A\n\n###### b', 'a **b** *c* ~~d~~ <u>e</u> `f` ***g***', 'a\\\nb', '> q\n> r', '- a\n    - b\n        - c\n- d', '3. a\n4. b', '- [ ] a\n- [x] b', '```js\nx\n\n  y\n```',
    '| a | b |\n| :-- | --: |\n| 1<br>2 | \\| |', '<details open>\n<summary>T **b**</summary>\n\n- a\n\n| x |\n| --- |\n| 1 |\n\n</details>', '![a](files/x.png "t")', '[l](https://example.com "t")', '---\n\n***',
    '<div>\nraw\n</div>', '[^1]: note', '* star\n* list', 'a\n\n\n\nb', '# ', 'Term\n: Definition', '&amp; \\* 1\\. x', '    indented code', 'a\tb', '',
  ];
  const everything = samples.filter(Boolean).join('\n\n');
  for (const sample of [...samples, everything]) {
    load(sample || 'empty', sample);
    write('');
    session.editor.update(() => void $getRoot().getLastChild()?.remove(), { discrete: true });
    expect(session.now().markdown).toBe(sample);
    expect(all('problem')).toEqual([]);
  }
});

test('editing one block leaves the spelling of the others alone', () => {
  load('a', '* star\n* list\n\nTitle\n=====\n\nlast');
  write('new');
  session.flush();
  expect(last('changed').markdown).toBe('* star\n* list\n\nTitle\n=====\n\nlast\n\nnew');
});

describe('tables', () => {
  const edit = (change: (node: TableNode) => void) => {
    session.editor.update(() => {
      const node = $getRoot().getFirstChild();
      if ($isTableNode(node)) change(node.getWritable());
    }, { discrete: true });
    return session.now().markdown;
  };
  const style = () => session.editor.read(() => styleOf($getRoot().getFirstChild() as unknown as TableNode));
  beforeEach(() => load('t', '| a | b |\n| --- | --- |\n| 1 | 2 |\n| 3 | 4 |'));

  test('rows and columns', () => {
    expect(edit((node) => editAxis(node, 'row', 1, 'duplicate'))).toBe('| a | b |\n| --- | --- |\n| 1 | 2 |\n| 1 | 2 |\n| 3 | 4 |');
    expect(edit((node) => editAxis(node, 'row', 3, 'move', 1))).toBe('| a | b |\n| --- | --- |\n| 3 | 4 |\n| 1 | 2 |\n| 1 | 2 |');
    expect(edit((node) => editAxis(node, 'column', 0, 'move', 1))).toBe('| b | a |\n| --- | --- |\n| 4 | 3 |\n| 2 | 1 |\n| 2 | 1 |');
    expect(edit((node) => editAxis(node, 'column', 1, 'delete'))).toBe('| b |\n| --- |\n| 4 |\n| 2 |\n| 2 |');
  });
  test('kinds and colors move with their column and stay in the document', () => {
    edit((node) => {
      setKind(node, 1, 'status');
      addOption(node, 1, 'New');
      setFormat(node, 'column', 1, { background: 'blue' });
      editAxis(node, 'column', 1, 'move', 0);
    });
    expect(style().column[0]).toMatchObject({ kind: 'status', background: 'blue' });
    expect(style().column[0]!.options!.map(({ label }) => label)).toEqual(['2', '4', 'New']);
    session.flush();
    const { document, markdown } = last('changed');
    load('again', markdown, { document: JSON.parse(JSON.stringify(document)) });
    expect(style().column[0]).toMatchObject({ kind: 'status', background: 'blue' });
  });
});

test('Markdown without a block of its own is marked as kept', async () => {
  load('a', '<div>x</div>\n\n```\ncode\n```');
  await pause();
  expect([...document.querySelectorAll('[data-raw]')].map((element) => element.textContent)).toEqual(['<div>x</div>']);
  expect(session.editor.read(() => $getRoot().getChildren().every($isElementNode))).toBe(true);
});
