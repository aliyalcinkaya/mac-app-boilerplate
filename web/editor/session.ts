import { $isCodeNode, CodeNode } from '@lexical/code-core';
import { createEmptyHistoryState } from '@lexical/history';
import { AutoLinkNode, LinkNode } from '@lexical/link';
import { ListItemNode, ListNode } from '@lexical/list';
import { HorizontalRuleNode } from '@lexical/react/LexicalHorizontalRuleNode';
import { HeadingNode, QuoteNode } from '@lexical/rich-text';
import { mergeRegister } from '@lexical/utils';
import {
  $createParagraphNode, $getNodeByKey, $getRoot, $getState, $parseSerializedNode, $setSelection, $setState, CAN_REDO_COMMAND, CAN_UNDO_COMMAND, COMMAND_PRIORITY_LOW, createEditor, createState, HISTORY_MERGE_TAG,
  HISTORY_PUSH_TAG, SKIP_DOM_SELECTION_TAG, type LexicalEditor, type SerializedLexicalNode,
} from 'lexical';
import { $marks, NO_MARKS } from './actions';
import { registerCallouts } from './blocks/callout';
import { ImageNode } from './blocks/image';
import { quotesOnPages } from './blocks/paste';
import { ToggleNode } from './blocks/toggle';
import { LOADED, registerUndo } from './history';
import { outline, readMarkdown, withDetails, writeMarkdown } from './markdown/blocks';
import type { Origin, SavedDocument } from './markdown/document';
import { documentHtml } from './markdown/html';
import { photos } from './photos';
import type { Incoming, Outgoing, State } from './protocol';
import { t } from './texts';
import { TableNode } from './table/node';

const PAUSE = 300;

const theme = {
  text: { underline: 'u', strikethrough: 's', underlineStrikethrough: 'u s', highlight: 'marked' },
  list: { checklist: 'checks', listitemChecked: 'ticked', listitemUnchecked: 'open', nested: { listitem: 'nested' } },
  hr: 'rule',
  hrSelected: 'selected',
};
/** Of the Markdown file. Inside the note it is always one letter. */
const lineEnd = createState('lineEnd', { parse: (value) => (value === '\r\n' ? value : '\n') });
const origin = createState('markdown', { parse: (value) => (value ?? {}) as Origin });

/** The app may keep the parts of a document in another order. `textFormat` and `textStyle` only repeat the first letter of a paragraph. */
const sorted = (document: SavedDocument | null) =>
  JSON.stringify(document, (name, part) => (name === 'textFormat' || name === 'textStyle' ? undefined : part && typeof part === 'object' && !Array.isArray(part) ? Object.fromEntries(Object.entries(part).sort(([a], [b]) => (a < b ? -1 : 1))) : part));

type Send = <Name extends keyof Outgoing>(name: Name, value: Outgoing[Name]) => void;

/** One document at a time: shows what the app loads and reports what the person changes. */
export class Session {
  readonly editor: LexicalEditor;
  readonly history = createEmptyHistoryState();
  state: State = { ...NO_MARKS, id: '', canUndo: false, canRedo: false, place: 'text' };
  private id = '';
  private revision = 0;
  /** What the app knows. */
  private known = { document: '', markdown: '' };
  private timer: ReturnType<typeof setTimeout> | undefined;
  private isChecking = false;
  private mayWrite = true;
  private isLost = false;
  private waiting: Incoming['load'] | undefined;
  private watchers = new Set<() => void>();

  constructor(private send: Send) {
    this.editor = createEditor({
      namespace: 'ShellEditor',
      nodes: [HeadingNode, QuoteNode, ListNode, ListItemNode, LinkNode, AutoLinkNode, CodeNode, HorizontalRuleNode, ToggleNode, ImageNode, TableNode],
      theme,
      html: { import: quotesOnPages },
      onError: (error) => {
        if (this.isChecking) throw error;
        console.error(error);
        send('problem', { kind: 'page', message: error.message });
      },
    });
  }

  /** After the page is drawn, so that undo is there to record from the first document on. */
  start() {
    const { editor } = this;
    return mergeRegister(
      registerUndo(editor, this.history),
      editor.registerUpdateListener(({ dirtyElements, dirtyLeaves, tags }) => {
        this.report();
        if ((!dirtyElements.size && !dirtyLeaves.size) || tags.has(LOADED)) return;
        clearTimeout(this.timer);
        this.timer = setTimeout(() => this.flush(), PAUSE);
      }),
      editor.registerCommand(CAN_UNDO_COMMAND, (canUndo) => (this.report({ canUndo }), false), COMMAND_PRIORITY_LOW),
      editor.registerCommand(CAN_REDO_COMMAND, (canRedo) => (this.report({ canRedo }), false), COMMAND_PRIORITY_LOW),
      registerCallouts(editor),
      // Markdown the editor has no block for says so.
      editor.registerMutationListener(CodeNode, (changes) => {
        editor.read(() => {
          for (const [key, change] of changes) {
            const node = change === 'destroyed' ? null : $getNodeByKey(key);
            if ($isCodeNode(node) && $getState(node, origin).raw) editor.getElementByKey(key)?.setAttribute('data-raw', t('keptAsWritten'));
          }
        });
      }),
    );
  }

  watch = (watcher: () => void) => {
    this.watchers.add(watcher);
    return () => void this.watchers.delete(watcher);
  };
  report(change: Partial<State> = {}) {
    const next = { ...this.state, ...this.editor.read($marks), ...change, id: this.id };
    if (JSON.stringify(next) === JSON.stringify(this.state)) return;
    this.state = next;
    this.send('state', next);
    for (const watcher of this.watchers) watcher();
  }

  load(value: Incoming['load']) {
    const { editor } = this, isSame = value.id === this.id;
    this.waiting = undefined;
    if (isSame && editor.isComposing()) {
      // Replacing the text now would break the letter that is being put together. A later load takes the place of this one.
      this.waiting = value;
      editor.getRootElement()?.addEventListener('compositionend', () => setTimeout(() => this.waiting === value && this.load(value)), { once: true });
      return;
    }
    const mayWrite = value.editable ?? (isSame ? this.mayWrite : true);
    // The app may give back what it was just told, while the person types on. That is nothing newer.
    if (isSame && this.isKnown(value)) return this.setEditable(mayWrite);
    // The typed text goes to the app first, and stays one undo step away here.
    this.flush();
    const read = this.read(value), isText = !!read && read !== value.document;
    // The app has only the Markdown now. What that cannot say is still on screen.
    const document = isSame && isText ? withDetails(read, JSON.parse(this.known.document)) : read;
    const hasMore = document !== read && sorted(document) !== sorted(read);
    this.isLost = !document;
    this.setEditable(mayWrite);
    editor.update(() => {
      $setSelection(null);
      const blocks = (document?.root.children ?? []).map((node) => $parseSerializedNode(node as SerializedLexicalNode));
      $setState($getRoot(), lineEnd, document?.root.$?.lineEnd === '\r\n' ? '\r\n' : '\n');
      $getRoot().clear().append(...(blocks.length ? blocks : [$createParagraphNode()]));
    }, { discrete: true, tag: [LOADED, SKIP_DOM_SELECTION_TAG, isSame ? HISTORY_PUSH_TAG : HISTORY_MERGE_TAG] });
    // The new text has no cursor yet. A page that keeps the keyboard would show one above the first line.
    if (editor.getRootElement()?.matches(':focus')) editor.blur();
    this.known = this.now();
    if (isSame) {
      // Whatever was reported before, the last report is what is on screen. Nothing was, so far, when the revision is 0.
      // One that could not be read left an empty page, which must not take the place of the stored note.
      if ((this.revision || hasMore) && !this.isLost) this.tell(this.saved());
      return;
    }
    this.id = photos.note = value.id;
    this.revision = 0;
    Object.assign(this.history, { current: { editor, editorState: editor.getEditorState() }, undoStack: [], redoStack: [] });
    this.report({ canUndo: false, canRedo: false });
    globalThis.scrollTo?.(0, 0);
  }

  private isKnown({ document, markdown }: Incoming['load']) {
    if (this.isLost || (markdown ?? (document ? this.known.markdown : '')) !== this.known.markdown) return false;
    return !document || sorted(document) === sorted(JSON.parse(this.known.document));
  }

  setEditable(mayWrite: boolean) {
    this.mayWrite = mayWrite;
    // Writing into a page that could not be read would replace what it holds.
    this.editor.setEditable(mayWrite && !this.isLost);
  }

  /** The saved document, unless the Markdown was changed by somebody else since. Nothing if it cannot be read. */
  private read({ document, markdown }: Incoming['load']): SavedDocument | null {
    if (document) {
      try {
        this.isChecking = true;
        if (document.format !== 1) throw new Error(`This document has format ${document.format}.`);
        this.editor.parseEditorState({ root: document.root } as never);
        if (markdown === undefined || writeMarkdown(document) === markdown) return document;
        // An older version of the editor may have spelled the same in another way.
        const read = readMarkdown(markdown);
        if (outline(read.root.children) === outline(document.root.children)) return withDetails(read, document);
      } catch (error) {
        this.send('problem', { kind: 'document', message: error instanceof Error ? error.message : String(error) });
        if (markdown === undefined) return null;
      } finally {
        this.isChecking = false;
      }
    }
    return readMarkdown(markdown ?? '');
  }

  private saved = (): SavedDocument => ({ format: 1, root: this.editor.getEditorState().toJSON().root as unknown as SavedDocument['root'] });
  now() {
    const document = this.saved();
    return { document: JSON.stringify(document), markdown: writeMarkdown(document) };
  }

  /** Reports what has changed since the last time, if anything has. */
  flush() {
    clearTimeout(this.timer);
    if (this.timer === undefined || !this.id) return;
    this.timer = undefined;
    const document = this.saved(), text = JSON.stringify(document);
    if (text === this.known.document) return;
    this.known = { document: text, markdown: writeMarkdown(document) };
    this.tell(document);
  }
  private tell(document: SavedDocument) {
    this.send('changed', { id: this.id, revision: ++this.revision, document, markdown: this.known.markdown });
  }

  html = () => documentHtml(this.saved());
}
