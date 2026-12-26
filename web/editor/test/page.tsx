import { pause } from './dom';
import { PASTE_COMMAND } from 'lexical';
import { createRef } from 'react';
import { flushSync } from 'react-dom';
import { createRoot, type Root } from 'react-dom/client';

import { App } from '../app';
import { Session } from '../session';
import type { Finder } from '../tools/find';

export const act = async (action: () => void) => {
  flushSync(action);
  await pause(20);
};
/** Looks again until it is there, because a menu or an answer can take longer on a busy Mac. */
export async function until<Found>(what: string, find: () => Found): Promise<NonNullable<Found>> {
  for (let tries = 0; tries < 250; tries++) {
    const found = find();
    if (found) return found;
    await pause(20);
  }
  throw new Error(`Never there: ${what}`);
}

/** What a browser hands over with a paste, a copy or a cut. */
export function clipboard(name: 'paste' | 'copy' | 'cut', types: Record<string, string> = {}) {
  const data = new DataTransfer();
  for (const [type, text] of Object.entries(types)) data.setData(type, text);
  return new ClipboardEvent(name, { clipboardData: data, bubbles: true, cancelable: true });
}

/** The whole editor, as the app shows it. */
export class Page {
  /** Every `changed`, newest last. */
  readonly reports: { id: string; markdown: string }[] = [];
  readonly session = new Session((name, value: any) => void (name === 'changed' && this.reports.push(value)));
  readonly editor = this.session.editor;
  private root!: Root;

  static async open(markdown: string) {
    document.body.innerHTML = '<div id="editor"></div>';
    const page = new Page();
    page.root = createRoot(document.getElementById('editor')!);
    await act(() => page.root.render(<App session={page.session} settings={{}} finder={createRef<Finder>()} />));
    await act(() => page.session.load({ id: 'a', markdown }));
    return page;
  }
  close = () => act(() => this.root.unmount());

  get markdown() {
    return this.session.now().markdown;
  }
  /** At the cursor. */
  paste = (types: Record<string, string>) => act(() => void this.editor.dispatchCommand(PASTE_COMMAND, clipboard('paste', types)));
}
