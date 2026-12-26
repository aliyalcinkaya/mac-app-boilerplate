import { $createLinkNode, $isLinkNode, TOGGLE_LINK_COMMAND, type LinkMatcher } from '@lexical/link';
import { useLexicalComposerContext } from '@lexical/react/LexicalComposerContext';
import { $findMatchingParent } from '@lexical/utils';
import { $createTextNode, $getNearestNodeFromDOMNode, $getRoot, $getSelection, $isRangeSelection, $setSelection, COMMAND_PRIORITY_EDITOR, type LexicalEditor, type RangeSelection } from 'lexical';
import { useEffect, useRef, useState } from 'react';
import { EDIT_LINK } from '../actions';
import { completeAddress, isLink } from '../addresses';
import { send } from '../protocol';
import { t } from '../texts';
import { Popover, PopoverAnchor, PopoverContent } from '../ui/popover';
import { paint } from './paint';

/** Addresses that become links while they are typed. */
export const matchers: LinkMatcher[] = [
  (text) => {
    const match = /\b(?:https?:\/\/|mailto:)[^\s<>"‘’“”]+/i.exec(text);
    if (!match) return null;
    let url = match[0].replace(/[.,!?;:'*_]+$/, '');
    // A closing bracket belongs to the address only when it was opened in it.
    while (url.endsWith(')') && url.split(')').length > url.split('(').length) url = url.slice(0, -1);
    return isLink(url) ? { index: match.index, length: url.length, text: url, url } : null;
  },
];

/** The address as it is written. On screen Lexical blanks the ones it does not know. */
export const addressOf = (editor: LexicalEditor, anchor: Element) =>
  editor.read(() => {
    const node = $getNearestNodeFromDOMNode(anchor);
    return ($isLinkNode(node) ? node.getURL() : null) ?? anchor.getAttribute('href') ?? '';
  });

/** Where a panel for the cursor goes. */
export function cursorBox(editor: LexicalEditor, range: RangeSelection | null): DOMRect {
  const inPage = getSelection(), box = (range && inPage?.rangeCount ? inPage.getRangeAt(0) : null)?.getBoundingClientRect() ?? new DOMRect();
  // An empty line has no box of its own.
  return box.height ? box : ((range ? editor.getElementByKey(range.anchor.key) : editor.getRootElement())?.getBoundingClientRect() ?? box);
}

type Editing = { url: string; selection: RangeSelection | null; box: DOMRect };

export function LinkEditor() {
  const [editor] = useLexicalComposerContext();
  const [editing, setEditing] = useState<Editing | null>(null);
  const [typed, setTyped] = useState('');
  const [isWrong, setWrong] = useState(false);
  const anchor = useRef({ getBoundingClientRect: () => new DOMRect() });

  useEffect(() => editor.registerCommand(EDIT_LINK, () => {
    if (!editor.isEditable()) return true;
    const selection = $getSelection(), range = $isRangeSelection(selection) ? selection : null;
    const url = range ? ($findMatchingParent(range.anchor.getNode(), $isLinkNode)?.getURL() ?? '') : '';
    const inPage = getSelection(), dom = range && inPage?.rangeCount ? inPage.getRangeAt(0) : null, box = cursorBox(editor, range);
    anchor.current = { getBoundingClientRect: () => box };
    // The field takes the focus, so the page has to show what the link will be for.
    paint('chosen', dom && !dom.collapsed ? [dom.cloneRange()] : []);
    setTyped(url);
    setWrong(false);
    setEditing({ url, selection: range?.clone() ?? null, box });
    return true;
  }, COMMAND_PRIORITY_EDITOR), [editor]);

  function close() {
    setEditing(null);
    paint('chosen', []);
    editor.focus();
  }
  function apply(url: string | null) {
    editor.update(() => {
      if (editing?.selection) $setSelection(editing.selection.clone());
      const selection = $getSelection() ?? $getRoot().selectEnd();
      if (!$isRangeSelection(selection)) return;
      if (url && !editing?.url && selection.isCollapsed()) selection.insertNodes([$createLinkNode(url).append($createTextNode(typed.trim()))]);
      else editor.dispatchCommand(TOGGLE_LINK_COMMAND, url);
    });
    close();
  }
  return (
    <Popover open={!!editing} onOpenChange={(open) => !open && close()}>
      <PopoverAnchor virtualRef={anchor} />
      <PopoverContent className="form" aria-label={t('link')} onCloseAutoFocus={(event) => event.preventDefault()}>
        <form onSubmit={(event) => {
          event.preventDefault();
          if (!typed.trim()) return editing?.url ? apply(null) : close();
          // What a note had before is kept even when this page could not open it.
          const url = typed === editing?.url ? typed : completeAddress(typed);
          if (url) apply(url);
          else setWrong(true);
        }}>
          <label>{t('address')}
            <input className="field" autoFocus spellCheck={false} placeholder="example.com" value={typed} aria-invalid={isWrong || undefined}
              onChange={(event) => {
                setTyped(event.target.value);
                setWrong(false);
              }} />
          </label>
          {isWrong && <p className="wrong" role="alert">{t('wrongAddress')}</p>}
          <div className="form-buttons">
            {editing?.url && <button type="button" onClick={() => send('openLink', { url: editing.url })}>{t('openLink')}</button>}
            {editing?.url && <button type="button" onClick={() => apply(null)}>{t('removeLink')}</button>}
            <button type="submit" className="main">{t('finish')}</button>
          </div>
        </form>
      </PopoverContent>
    </Popover>
  );
}
