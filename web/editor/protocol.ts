import { shell } from '../shared/shell';
import type { Callout, SavedDocument } from './markdown/document';

// Everything the page and the app say to each other. The names are the names of ShellWeb messages.

export type Style = 'paragraph' | 'h1' | 'h2' | 'h3' | 'quote' | 'code' | 'bullet' | 'number' | 'check' | Callout;
export type Block = 'table' | 'chart' | 'toggle' | 'divider' | 'photo' | 'video';

export type Command =
  | { name: 'undo' | 'redo' | 'bold' | 'italic' | 'underline' | 'strikethrough' | 'highlight' | 'code' | 'link' | 'selectAll' | 'moveUp' | 'moveDown' }
  | { name: 'find' | 'findNext' | 'findPrevious' | 'useSelectionForFind' | 'closeFind' }
  /** Puts the cursor where it was, or at the start or end. */
  | { name: 'focus'; value?: 'start' | 'end' }
  | { name: 'style'; value: Style }
  | { name: 'insert'; value: Block }
  /** `16px`, or empty for the standard size. */
  | { name: 'textSize'; value: string };

export type Incoming = {
  /** Before the first `load`. */
  configure: {
    texts?: Record<string, string>; label?: string; placeholder?: string; language?: string; toolbar?: boolean; photos?: boolean;
    /** The scheme of the app's own addresses. With it, typing `[[` offers what the app has, and such a link can be opened. */
    links?: string;
  };
  /** Shows a document. The same `id` again puts a newer version in place, as a change the person can undo.
   *  Can be written in unless `editable` says otherwise. */
  load: { id: string; markdown?: string; document?: SavedDocument | null; editable?: boolean };
  editable: boolean;
  command: Command;
  /** Answered by `exported`. */
  export: { request: string; format: 'html' };
  /** Asks for the newest `changed` right now. Answered by `flushed`, after it. */
  flush: { request: string };
};

export type State = {
  id: string;
  canUndo: boolean;
  canRedo: boolean;
  bold: boolean;
  italic: boolean;
  underline: boolean;
  strikethrough: boolean;
  highlight: boolean;
  code: boolean;
  /** The address of the link the cursor is in. */
  link: string | null;
  /** `other` is anything a style cannot be named for, such as a table. */
  style: Style | 'h4' | 'h5' | 'h6' | 'other';
  textSize: string;
  hasSelection: boolean;
  isEmpty: boolean;
  /** Where the cursor is. A cell and a field, such as the one for an address, have undo steps of their own until they close. */
  place: 'text' | 'cell' | 'field';
};

/** Something of the app's own, such as another note. */
export type Target = { url: string; title: string; detail?: string };
export type Photo = { src: string; alt?: string };

export type Outgoing = {
  ready: { version: 1 };
  changed: { id: string; revision: number; document: SavedDocument; markdown: string };
  state: State;
  exported: { request: string; html: string };
  flushed: { request: string };
  openLink: { url: string };
  /** What the app has to link to. It answers with `Target`s. */
  findLinks: { query: string };
  /** Plays a video of a web site, outside the page. */
  playVideo: { url: string; name: string };
  /** The app answers with the photos the person chose, or the films and sounds. */
  pickPhotos: { kind: 'photo' | 'video' };
  /** `data` is base64. The app answers with the photo as the document should keep it. */
  savePhoto: { type: string; name: string; data: string };
  /** Films and sounds that were just dropped or pasted. The app finds the files itself and answers like `pickPhotos`. */
  saveFiles: { from: 'drop' | 'paste'; names: string[] };
  problem: { kind: 'page' | 'document'; message: string };
};

export function send<Name extends keyof Outgoing>(name: Name, value: Outgoing[Name]) {
  shell().send(name, value).catch((error: unknown) => console.warn(`${name}:`, error));
}
export const ask = <Reply, Name extends keyof Outgoing>(name: Name, value: Outgoing[Name]) => shell().send<Reply>(name, value);
