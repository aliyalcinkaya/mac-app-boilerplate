import { $getRoot, $selectAll, REDO_COMMAND, UNDO_COMMAND } from 'lexical';
import { createRef } from 'react';
import { flushSync } from 'react-dom';
import { createRoot } from 'react-dom/client';
import { followTheme, shell } from '../shared/shell';
import { EDIT_LINK, insertBlock, setStyle, setTextSize, toggleMark } from './actions';
import { setOwnScheme } from './addresses';
import { App } from './app';
import { moveLines } from './blocks/move';
import { photos } from './photos';
import { send, type Command, type Incoming } from './protocol';
import { Session } from './session';
import { writtenCell } from './table/marks';
import { setTexts } from './texts';
import type { Finder } from './tools/find';

const session = new Session(send), { editor } = session;
const finder = createRef<Finder>();
const root = createRoot(document.getElementById('editor')!);
let settings: Incoming['configure'] = {};
let isShown = false;
const draw = () => flushSync(() => root.render(<App session={session} settings={settings} finder={finder} />));

const selected = () => getSelection()?.toString().trim().split('\n')[0] ?? '';

function command(given: Command) {
  if (!isShown) return;
  switch (given.name) {
    case 'undo': return void editor.dispatchCommand(UNDO_COMMAND, undefined);
    case 'redo': return void editor.dispatchCommand(REDO_COMMAND, undefined);
    case 'bold': case 'italic': case 'underline': case 'strikethrough': case 'highlight': case 'code': return toggleMark(editor, given.name);
    case 'link': return void editor.dispatchCommand(EDIT_LINK, undefined);
    case 'style': return setStyle(editor, given.value);
    case 'moveUp': return moveLines(editor, true);
    case 'moveDown': return moveLines(editor, false);
    case 'insert': return insertBlock(editor, given.value);
    case 'textSize': return setTextSize(editor, given.value);
    case 'selectAll':
      editor.update(() => void $selectAll());
      return editor.focus();
    case 'focus':
      if (given.value) editor.update(() => void (given.value === 'start' ? $getRoot().selectStart() : $getRoot().selectEnd()));
      return editor.focus();
    case 'find': return finder.current?.open();
    case 'findNext': return finder.current?.step(1);
    case 'findPrevious': return finder.current?.step(-1);
    case 'useSelectionForFind': return void (selected() && finder.current?.open(selected()));
    case 'closeFind': return finder.current?.close();
  }
}

const listeners: { [Name in keyof Incoming]: (value: Incoming[Name]) => void } = {
  configure(value) {
    settings = { ...settings, ...value };
    if (value.texts) setTexts(value.texts);
    if (value.photos !== undefined) photos.canSave = value.photos;
    if (value.links !== undefined) setOwnScheme(value.links);
    if (value.language) document.documentElement.lang = value.language;
    if (isShown) draw();
  },
  load(value) {
    if (!isShown) draw();
    isShown = true;
    session.load(value);
  },
  editable: (value) => session.setEditable(value),
  command,
  export: ({ request }) => send('exported', { request, html: session.html() }),
  flush({ request }) {
    session.flush();
    send('flushed', { request });
  },
};

followTheme();
for (const [name, listener] of Object.entries(listeners)) shell().on(name, listener as (value: unknown) => void);
window.addEventListener('error', (event) => {
  // Only says that a menu will be placed one frame later.
  if (!event.message.startsWith('ResizeObserver loop')) send('problem', { kind: 'page', message: event.message });
});
for (const name of ['focusin', 'focusout']) {
  window.addEventListener(name, () => session.report({ place: writtenCell() ? 'cell' : document.activeElement?.matches('input:not([type=checkbox]), textarea') ? 'field' : 'text' }));
}
for (const name of ['pagehide', 'visibilitychange', 'blur']) window.addEventListener(name, () => session.flush());

// For apps that have no menu for these.
const KEYS: Record<string, Command> = { f: { name: 'find' }, g: { name: 'findNext' }, G: { name: 'findPrevious' }, e: { name: 'useSelectionForFind' }, k: { name: 'link' }, E: { name: 'highlight' } };
const MOVES: Record<string, Command> = { ArrowUp: { name: 'moveUp' }, ArrowDown: { name: 'moveDown' } };
window.addEventListener('keydown', (event) => {
  const given = !event.metaKey || event.altKey ? undefined : !event.ctrlKey ? KEYS[event.shiftKey ? event.key.toUpperCase() : event.key] : event.shiftKey ? undefined : MOVES[event.key];
  if (!given || (['link', 'moveUp', 'moveDown'].includes(given.name) && (event.target as Element).closest('input,textarea'))) return;
  event.preventDefault();
  event.stopPropagation();
  command(given);
}, { capture: true });

send('ready', { version: 1 });
