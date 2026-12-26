import './dom';
import { afterEach, beforeEach, describe, expect, test } from 'bun:test';
import { $getRoot, $getSelection, type ElementNode } from 'lexical';

import { insertBlock, setStyle } from '../actions';
import { choosePhotos } from '../blocks/image';
import { readMarkdown } from '../markdown/blocks';
import { t } from '../texts';
import { act, Page, until } from './page';

let page: Page;
beforeEach(async () => void (page = await Page.open('')));
afterEach(() => page.close());

const cursor = (find: () => ElementNode | null) => act(() => page.editor.update(() => void find()!.selectEnd(), { discrete: true }));
/** One letter at a time, because `==`, `- ` and the like answer the letter that completes them. */
async function type(text: string) {
  for (const letter of text) await act(() => page.editor.update(() => $getSelection()!.insertText(letter), { discrete: true }));
}

describe('pasted web pages', () => {
  const cat = '<img src="https://example.com/cat.png" alt="Cat">', dog = '<img src="https://example.com/dog.png" alt="Dog">';
  const CAT = '![Cat](https://example.com/cat.png)', DOG = '![Dog](https://example.com/dog.png)';
  const link = (inside: string) => `<a href="https://example.com">${inside}</a>`;
  test('what is on screen is in the Markdown and the HTML too', async () => {
    for (const [html, markdown] of [
      [`<p>${link(cat)}</p>`, CAT],
      [`<p>a ${link(`see ${cat} this`)} b</p>`, `a [see](https://example.com)\n\n${CAT}\n\n[this](https://example.com) b`],
      [`<p>${link(cat)}${link(dog)}</p>`, `${CAT}\n\n${DOG}`],
      [`<ol><li>Open the menu ${cat} and choose Save</li><li>Quit<br>${link(dog)}</li></ol>`, `1. Open the menu and choose Save\n2. Quit\n\n${CAT}\n\n${DOG}`],
      [`<ul><li>${cat}</li><li>${link(dog)}</li></ul>`, `${CAT}\n\n${DOG}`],
      [`<h2>Title ${cat}</h2>`, `## Title\n\n${CAT}`],
      ['<ul><li>Prices <table><tr><td>a</td></tr><tr><td>1</td></tr></table></li></ul>', '- Prices\n\n| a |\n| --- |\n| 1 |'],
      ['<blockquote><p>First line.</p><p>Second line.</p></blockquote>', '> First line.\\\n> Second line.'],
      [`<blockquote><p>Buy:</p><ul><li>milk<ul><li>oat</li></ul></li><li>eggs</li></ul><p>${cat}</p><p>today</p></blockquote>`, `> Buy:\\\n> milk\\\n> oat\\\n> eggs\\\n> today\n\n${CAT}`],
      ['<blockquote>One <b>line</b></blockquote>', '> One **line**'],
      ['<blockquote>\n<div>a</div>\n<div>b</div>\n</blockquote>', '> a\\\n> b'],
      [`<ol><li><p>Step one</p><p>${cat}</p></li></ol>`, `1. Step one\n\n${CAT}`],
      [`<ul><li>a<ul><li>${cat}</li></ul></li><li>b</li></ul>`, `- a\n- b\n\n${CAT}`],
    ] as const) {
      await act(() => page.session.load({ id: html, markdown: '' }));
      await cursor($getRoot);
      await page.paste({ 'text/html': html, 'text/plain': 'x' });
      expect(page.markdown.trimEnd()).toBe(markdown);
      const pictures = (text: string) => text.match(/<img /g)?.length ?? 0;
      expect(pictures(page.session.html())).toBe(pictures(html));
    }
  });
  test('another note leaves no cursor behind, until the page is clicked', async () => {
    const page = await Page.open('one'), text = page.editor.getRootElement()!;
    for (const id of ['a', 'b']) {
      text.focus();
      expect(text.matches(':focus')).toBe(true);
      await act(() => page.session.load({ id, markdown: `new text of ${id}` }));
      expect(text.matches(':focus')).toBe(false);
    }
  });
  test('writing goes on below a picture, also in a section', async () => {
    await act(() => page.session.load({ id: 'section', markdown: '<details open>\n<summary>Trip</summary>\n\nDay 1\n\n</details>' }));
    await cursor(() => $getRoot().getFirstChildOrThrow<ElementNode>().getFirstChild());
    await page.paste({ 'text/html': link(cat), 'text/plain': 'x' });
    await type('On ');
    expect(page.markdown).toBe(`<details open>\n<summary>Trip</summary>\n\n${CAT}\n\nOn Day 1\n\n</details>`);
  });
  test('an older note that has such a picture in it looks as it did', async () => {
    const document = readMarkdown('- one');
    (document.root.children[0] as any).children[0].children.push({ type: 'image', version: 1, src: 'files/cat.png', alt: 'Cat' });
    await act(() => page.session.load({ id: 'old', markdown: '- one', document }));
    expect(globalThis.document.querySelector('li img')).not.toBeNull();
    expect(page.session.now().markdown).toBe('- one');
  });
});

describe('the title of a section stays a title', () => {
  const section = (title: string, body: string) => `<details open>\n<summary>${title}</summary>\n\n${body}\n\n</details>`;
  const $title = () => $getRoot().getFirstChildOrThrow<ElementNode>().getFirstChild<ElementNode>();
  test('when it is made a list', async () => {
    for (const style of ['bullet', 'number', 'check'] as const) {
      await act(() => page.session.load({ id: style, markdown: section('Shopping', 'Milk and eggs') }));
      await cursor($title);
      await act(() => setStyle(page.editor, style));
      expect(page.markdown.trimEnd()).toBe(section('Shopping', 'Milk and eggs'));
      await type('!');
      expect(page.markdown.trimEnd()).toBe(section('Shopping!', 'Milk and eggs'));
    }
  });
  test('also above a list', async () => {
    await act(() => page.session.load({ id: 'list', markdown: section('Shopping', '- Milk\n- Eggs') }));
    await cursor($title);
    await act(() => setStyle(page.editor, 'bullet'));
    expect(page.markdown.trimEnd()).toBe(section('Shopping', '- Milk\n- Eggs'));
  });
  test('when it is typed like a list', async () => {
    await cursor($getRoot);
    await act(() => insertBlock(page.editor, 'toggle'));
    await type('- Shopping');
    expect(page.markdown.trimEnd()).toBe(section('Shopping', ''));
  });
  test('when a table, a picture or a divider goes into it', async () => {
    await cursor($getRoot);
    await act(() => insertBlock(page.editor, 'toggle'));
    await act(() => insertBlock(page.editor, 'table'));
    expect(page.markdown).toStartWith('<details open>\n<summary></summary>\n\n| Name | Notes |');
    expect(page.session.html()).toContain('<table>');
  });
});

test('equal signs around a word highlight it', async () => {
  await cursor($getRoot);
  await type('Buy ==milk== and **eggs** now');
  expect(document.querySelectorAll('.marked').length).toBe(1);
  expect(page.markdown).toBe('Buy <mark>milk</mark> and **eggs** now');
});

test('a photo that comes after another note is open goes nowhere', async () => {
  let answer = (_: unknown) => {};
  window.shell = { send: () => new Promise((done) => (answer = done)) } as any;
  const add = async (id: string) => {
    const added = choosePhotos(page.editor);
    if (id) await act(() => page.session.load({ id, markdown: 'Note B' }));
    answer([{ src: 'files/cat.png', alt: 'cat' }]);
    await act(() => void 0);
    await added;
  };
  await add('');
  expect(page.markdown.trimEnd()).toBe('![cat](files/cat.png)');
  await add('b');
  expect(page.markdown).toBe('Note B');
  await until('the notice', () => document.querySelector('.notice')!.textContent === t('photoFailed'));
  delete (window as any).shell;
});
