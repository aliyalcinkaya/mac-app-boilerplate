import { $isCodeNode } from '@lexical/code-core';
import { $createLinkNode } from '@lexical/link';
import { useLexicalComposerContext } from '@lexical/react/LexicalComposerContext';
import { LexicalTypeaheadMenuPlugin, MenuOption } from '@lexical/react/LexicalTypeaheadMenuPlugin';
import { $findMatchingParent } from '@lexical/utils';
import { $createTextNode, $getSelection, $isRangeSelection } from 'lexical';
import { FileText } from 'lucide-react';
import { useEffect, useState } from 'react';
import { createPortal } from 'react-dom';
import { isLink } from '../addresses';
import { ask, type Target } from '../protocol';
import { t } from '../texts';

class Entry extends MenuOption {
  constructor(readonly target: Target) {
    super(target.url);
  }
}

/** `[[` and the start of a name. */
const typedIn = (text: string) => {
  const match = /\[\[([^[\]\n]{0,75})$/.exec(text);
  return match && { leadOffset: match.index, matchingString: match[1]!, replaceableString: match[0] };
};

/** Typing [[ offers what the app has, such as other notes, and links to it. */
export function MentionMenu() {
  const [editor] = useLexicalComposerContext();
  const [query, setQuery] = useState<string | null>(null);
  const [entries, setEntries] = useState<Entry[]>([]);
  useEffect(() => {
    if (query === null) return setEntries([]);
    let isLate = false;
    ask<Target[], 'findLinks'>('findLinks', { query: query.trim() }).then(
      (found) => void (isLate || setEntries(found.filter((one) => isLink(one.url)).map((one) => new Entry(one)))),
      () => void (isLate || setEntries([])),
    );
    return () => void (isLate = true);
  }, [query]);
  const isCode = () => {
    const selection = $getSelection();
    return $isRangeSelection(selection) && (selection.hasFormat('code') || !!$findMatchingParent(selection.anchor.getNode(), $isCodeNode));
  };
  return (
    <LexicalTypeaheadMenuPlugin<Entry>
      options={entries}
      onQueryChange={setQuery}
      triggerFn={(text) => (editor.isEditable() && !editor.read(isCode) ? typedIn(text) : null)}
      onSelectOption={({ target }, typed, close) =>
        editor.update(() => {
          const link = $createLinkNode(target.url).append($createTextNode(target.title));
          typed?.replace(link);
          link.selectNext(0, 0);
          close();
        })}
      menuRenderFn={(anchor, { selectedIndex, selectOptionAndCleanUp, setHighlightedIndex }) =>
        anchor.current && query !== null
          ? createPortal(
              <div className="panel menu slash" role="listbox" aria-label={t('linkTo')}>
                {entries.map((entry, at) => (
                  <button key={entry.key} id={`typeahead-item-${at}`} ref={(element) => entry.setRefElement(element)} type="button" role="option" tabIndex={-1} className="menu-item" aria-selected={selectedIndex === at}
                    onMouseEnter={() => setHighlightedIndex(at)} onMouseDown={(event) => event.preventDefault()}
                    onClick={() => {
                      setHighlightedIndex(at);
                      selectOptionAndCleanUp(entry);
                    }}>
                    <FileText aria-hidden /><span className="cut">{entry.target.title}</span>{entry.target.detail && <small>{entry.target.detail}</small>}
                  </button>
                ))}
                {!entries.length && <p className="menu-empty">{t('nothingToLink')}</p>}
              </div>,
              anchor.current,
            )
          : null}
    />
  );
}
