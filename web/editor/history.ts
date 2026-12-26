import { registerHistory, type HistoryState } from '@lexical/history';
import { $isRangeSelection, type EditorState, type LexicalEditor } from 'lexical';

/** The tag of an update that shows what the app has loaded. */
export const LOADED = 'loaded';
/** Typing without a longer pause is undone in one go. */
const PAUSE = 1000;

const cursor = ({ _selection: selection }: EditorState) =>
  $isRangeSelection(selection) ? [selection.anchor, selection.focus].map(({ key, offset }) => `${key} ${offset}`).join() : '';

/**
 * WebKit reports the cursor again after every letter. The history would take that for something else being done,
 * and undo one letter at a time.
 */
export function registerUndo(editor: LexicalEditor, history: HistoryState) {
  const listen = editor.registerUpdateListener.bind(editor);
  editor.registerUpdateListener = (listener) => listen((update) => {
    const { dirtyElements, dirtyLeaves, tags, prevEditorState, editorState } = update;
    if (dirtyElements.size || dirtyLeaves.size || tags.size || cursor(prevEditorState) !== cursor(editorState)) listener(update);
  });
  const stop = registerHistory(editor, history, PAUSE);
  delete (editor as Partial<LexicalEditor>).registerUpdateListener;
  return stop;
}
