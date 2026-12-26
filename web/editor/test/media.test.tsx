import { pause } from './dom';
import { afterEach, beforeEach, describe, expect, test } from 'bun:test';
import { $getRoot } from 'lexical';
import { createRef } from 'react';
import { flushSync } from 'react-dom';
import { createRoot, type Root } from 'react-dom/client';

import { mediaOf, webVideo } from '../addresses';
import { App } from '../app';
import { readMarkdown, writeMarkdown } from '../markdown/blocks';
import { documentHtml } from '../markdown/html';
import { Session } from '../session';
import type { Finder } from '../tools/find';

describe('the address of a video', () => {
  const id = 'dQw4w9WgXcQ', youtube = (more = '') => `https://www.youtube-nocookie.com/embed/${id}?autoplay=1${more}`;
  test.each([
    [`https://www.youtube.com/watch?v=${id}`, youtube()],
    [`https://youtu.be/${id}?si=abc&t=1m5s`, youtube('&start=65')],
    [`https://m.youtube.com/watch?list=x&v=${id}&t=42`, youtube('&start=42')],
    [`https://www.youtube.com/shorts/${id}`, youtube()],
    ['https://vimeo.com/76979871', 'https://player.vimeo.com/video/76979871?autoplay=1&dnt=1'],
    ['https://vimeo.com/76979871/ab12cd34ef#t=30s', 'https://player.vimeo.com/video/76979871?autoplay=1&dnt=1&h=ab12cd34ef#t=30s'],
    ['https://www.loom.com/share/0123456789abcdef0123456789abcdef?sid=1', 'https://www.loom.com/embed/0123456789abcdef0123456789abcdef?autoplay=1'],
  ])('%s', (address, player) => expect(webVideo(address)?.player).toBe(player));
  test.each([
    'https://www.youtube.com/', 'https://www.youtube.com/@apple', 'https://www.youtube.com/watch?v=short', `https://youtube.com.example.org/watch?v=${id}`, `https://example.org/watch?v=${id}`,
    `javascript:alert(1)//youtu.be/${id}`, 'https://vimeo.com/channels/staffpicks', 'https://www.loom.com/looms', 'files/a.mp4', '',
  ])('%p is none', (address) => expect(webVideo(address)).toBeNull());
  test('a file is what its name ends with', () => {
    expect(['files/a.mp4', 'files/a.MOV', 'files/a.mp3', 'files/a.m4a', 'files/a.png', 'data:video/mp4;base64,AA', 'data:audio/mpeg;base64,AA', 'data:image/png;base64,a.mp4'].map(mediaOf))
      .toEqual(['video', 'video', 'sound', 'sound', 'photo', 'video', 'sound', 'photo']);
  });
});

const FILM = '![Talk](files/0A.mp4)', SOUND = '![Song](files/0B.mp3)', WEB = '![](https://youtu.be/dQw4w9WgXcQ)';

test('films and sounds are written like photos', () => {
  const text = [FILM, SOUND, WEB].join('\n\n'), note = readMarkdown(text);
  expect(note.root.children.map((one) => one.type)).toEqual(['image', 'image', 'image']);
  expect(writeMarkdown(note)).toBe(text);
  const html = documentHtml(note);
  expect(html).toContain('<video controls src="files/0A.mp4"');
  expect(html).toContain('<audio controls src="files/0B.mp3"');
  expect(html).toContain('<a href="https://youtu.be/dQw4w9WgXcQ">');
});

describe('on the page', () => {
  let session: Session, root: Root, sent: [string, any][];
  const act = async (action: () => void) => {
    flushSync(action);
    await pause(20);
  };
  const all = (name: string) => [...document.querySelectorAll<HTMLElement>(name)];
  beforeEach(async () => {
    sent = [];
    (globalThis as any).shell = { theme: {}, on: () => () => {}, send: async (name: string, value: unknown) => (sent.push([name, value]), []) };
    document.body.innerHTML = '<div id="editor"></div>';
    session = new Session(() => {});
    root = createRoot(document.getElementById('editor')!);
    await act(() => root.render(<App session={session} settings={{}} finder={createRef<Finder>()} />));
  });
  afterEach(() => act(() => root.unmount()));

  test('a web video loads nothing until Play is pressed, and then the app plays it', async () => {
    await act(() => session.load({ id: 'a', markdown: `${FILM}\n\n${SOUND}\n\n${WEB}` }));
    expect([all('video').length, all('audio').length, all('iframe').length, all('.video-card').length, all('img').length]).toEqual([1, 1, 0, 1, 0]);
    expect(all('video')[0]!.getAttribute('src')).toEndWith('.mp4#t=0.1');
    await act(() => all('.play')[0]!.click());
    expect(sent).toEqual([['playVideo', { url: 'https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ?autoplay=1', name: 'Video on YouTube' }]]);
  });

  const paste = (text: string) =>
    act(() => {
      const items = new DataTransfer();
      items.setData('text/plain', text);
      document.querySelector('[contenteditable]')!.dispatchEvent(new ClipboardEvent('paste', { clipboardData: items, bubbles: true, cancelable: true }));
    });
  const types = () => session.editor.read(() => $getRoot().getChildren().map((one) => one.getType()));
  test('an address pasted on an empty line becomes the video', async () => {
    await act(() => session.load({ id: 'a', markdown: '' }));
    await act(() => session.editor.update(() => void $getRoot().selectEnd()));
    await paste('https://youtu.be/dQw4w9WgXcQ');
    expect(types()).toContain('image');
  });
  test('and stays an address inside a text', async () => {
    await act(() => session.load({ id: 'a', markdown: 'See' }));
    await act(() => session.editor.update(() => void $getRoot().selectEnd()));
    await paste('https://youtu.be/dQw4w9WgXcQ');
    expect(types()).not.toContain('image');
  });
});
