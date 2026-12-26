import { pause } from './dom';
import { afterEach, beforeEach, describe, expect, test } from 'bun:test';
import { $getRoot, $isElementNode, type ElementNode } from 'lexical';
import { createRef } from 'react';
import { flushSync } from 'react-dom';
import { createRoot, type Root } from 'react-dom/client';

import { setStyle, toggleMark } from '../actions';
import { setOwnScheme } from '../addresses';
import { App } from '../app';
import { moveLines } from '../blocks/move';
import { readMarkdown, writeMarkdown } from '../markdown/blocks';
import { documentHtml } from '../markdown/html';
import { Session } from '../session';
import type { Finder } from '../tools/find';

describe('in Markdown', () => {
  test('a highlight is a tag that other apps show too', () => {
    for (const text of ['a <mark>b</mark> c', '<mark>**a** b</mark>', '- <mark>a</mark>', '# <mark>a</mark>']) {
      expect(writeMarkdown(readMarkdown(text))).toBe(text);
      expect(JSON.stringify(readMarkdown(text))).toContain('"format":128');
    }
    expect(documentHtml(readMarkdown('a <mark>b</mark>'))).toBe('<p>a <mark>b</mark></p>');
    expect(writeMarkdown(readMarkdown('<mark>open'))).toBe('<mark>open');
  });
  test('a callout is a quote with its kind on the first line', () => {
    for (const text of ['> [!NOTE]\n> One.\n> Two.', '> [!warning]\n> One', '> [!TIP]', '> [!CAUTION]\n> **a** <mark>b</mark>']) {
      const note = readMarkdown(text);
      expect(note.root.children.length).toBe(1);
      expect(note.root.children[0]!.$?.callout).toBe(text.match(/\w+/)![0].toLowerCase());
      expect(writeMarkdown(note)).toBe(text);
    }
    expect(documentHtml(readMarkdown('> [!TIP]\n> Look'))).toBe('<blockquote class="callout tip"><strong>Tip</strong><br>Look</blockquote>');
  });
  test('a quote that only looks like one stays a quote', () => {
    for (const text of ['> [!NOTE] more', '> [!NOBODY]\n> text', '> text\n> [!NOTE]', '> \\[!NOTE]\n> text']) {
      const note = readMarkdown(text);
      expect(note.root.children[0]!.$?.callout).toBeUndefined();
      expect(writeMarkdown(note)).toBe(text);
    }
  });
});

describe('on the page', () => {
  let session: Session, root: Root, saved: string, asked: string[];
  const act = async (action: () => void) => {
    flushSync(action);
    await pause(20);
  };
  const markdown = () => (session.flush(), saved);
  const all = (name: string) => [...document.querySelectorAll<HTMLElement>(name)];
  /** Puts the cursor into the block, or the item of a list, with this text. */
  const goTo = (text: string, end = text) =>
    act(() => session.editor.update(() => {
      const find = (node: ElementNode, wanted: string): ElementNode | undefined => {
        for (const child of node.getChildren()) {
          if (!$isElementNode(child)) continue;
          const inner = find(child, wanted);
          if (inner) return inner;
          if (child.getTextContent() === wanted) return child;
        }
      };
      const from = find($getRoot(), text)!.getFirstDescendant()!, to = find($getRoot(), end)!.getLastDescendant()!;
      const selection = from.selectStart();
      selection.focus.set(to.getKey(), to.getTextContentSize(), 'text');
    }));
  beforeEach(async () => {
    asked = [];
    (globalThis as any).shell = {
      theme: {}, on: () => () => {},
      send: async (name: string, value: any) => (name === 'findLinks' ? (asked.push(value.query), [{ url: 'notebook://notes/1', title: 'Paper prices', detail: 'Note' }, { url: 'javascript:1', title: 'Bad' }]) : null),
    };
    document.body.innerHTML = '<div id="editor"></div>';
    session = new Session((name, value: any) => void (name === 'changed' && (saved = value.markdown)));
    root = createRoot(document.getElementById('editor')!);
    await act(() => root.render(<App session={session} settings={{ links: 'notebook' }} finder={createRef<Finder>()} />));
    setOwnScheme('notebook');
  });
  afterEach(async () => {
    setOwnScheme('');
    await act(() => root.unmount());
  });
  const open = (text: string) => act(() => session.load({ id: 'a', markdown: text }));

  test('a callout has its name on the page, and becomes a text again', async () => {
    await open('> [!WARNING]\n> Wet paint');
    expect(all('blockquote').map((one) => [one.dataset.callout, one.dataset.name])).toEqual([['warning', 'Warning']]);
    await goTo('Wet paint');
    expect(session.state.style).toBe('warning');
    await act(() => setStyle(session.editor, 'quote'));
    expect(all('blockquote')[0]!.dataset.callout).toBeUndefined();
    expect(markdown()).toBe('> Wet paint');
    await act(() => setStyle(session.editor, 'tip'));
    expect(markdown()).toBe('> [!TIP]\n> Wet paint');
  });
  test('a highlight goes on and off', async () => {
    await open('Wet paint');
    await goTo('Wet paint');
    await act(() => toggleMark(session.editor, 'highlight'));
    expect(markdown()).toBe('<mark>Wet paint</mark>');
    expect(session.state.highlight).toBe(true);
    await act(() => toggleMark(session.editor, 'highlight'));
    expect(markdown()).toBe('Wet paint');
  });

  const move = (up: boolean) => act(() => moveLines(session.editor, up));
  test('a line moves over the one next to it, and stays at the edge', async () => {
    await open('one\n\n| a |\n|---|\n| b |\n\nthree');
    await goTo('three');
    await move(true);
    expect(markdown()).toBe('one\n\nthree\n\n| a |\n|---|\n| b |');
    await move(true);
    await move(true);
    expect(markdown()).toBe('three\n\none\n\n| a |\n|---|\n| b |');
    await move(false);
    expect(markdown()).toBe('one\n\nthree\n\n| a |\n|---|\n| b |');
  });
  test('several lines move together', async () => {
    await open('one\n\ntwo\n\nthree\n\nfour');
    await goTo('two', 'three');
    await move(false);
    expect(markdown()).toBe('one\n\nfour\n\ntwo\n\nthree');
  });
  test('an item takes its inner list along, and numbers follow', async () => {
    await open('1. one\n2. two\n    1. inner\n3. three');
    await goTo('three');
    await move(true);
    expect(markdown()).toBe('1. one\n2. three\n3. two\n    1. inner');
    await goTo('two');
    await move(true);
    expect(markdown()).toBe('1. one\n2. two\n    1. inner\n3. three');
    await goTo('inner');
    await move(true);
    expect(markdown()).toBe('1. one\n2. two\n    1. inner\n3. three');
  });
  test('[[ offers what the app has, and links to it', async () => {
    await open('See ');
    await act(() => session.editor.update(() => void $getRoot().selectEnd().insertText('[[pap')));
    await pause(100);
    expect(asked.at(-1)).toBe('pap');
    expect(all('[role="option"]').map((one) => one.textContent)).toEqual(['Paper pricesNote']);
    await act(() => all('[role="option"]')[0]!.click());
    expect(markdown()).toBe('See [Paper prices](notebook://notes/1)');
  });
});
