import { $isCodeNode } from '@lexical/code-core';
import { useLexicalComposerContext } from '@lexical/react/LexicalComposerContext';
import { LexicalTypeaheadMenuPlugin, MenuOption, useBasicTypeaheadTriggerMatch } from '@lexical/react/LexicalTypeaheadMenuPlugin';
import { $findMatchingParent } from '@lexical/utils';
import { $getSelection, $isRangeSelection, type LexicalEditor } from 'lexical';
import { ChartColumn, Clapperboard, Heading1, Heading2, Heading3, ImagePlus, Info, Lightbulb, List, ListChecks, ListCollapse, ListOrdered, Minus, Pilcrow, Quote, SquareCode, Table2, TriangleAlert, type LucideIcon } from 'lucide-react';
import { useMemo, useState } from 'react';
import { createPortal } from 'react-dom';
import { insertBlock, setStyle } from '../actions';
import { photos } from '../photos';
import type { Block, Style } from '../protocol';
import { t, type Text } from '../texts';

type Option = { key: string; name: Text; words: Text; Icon: LucideIcon; isBlock?: true; run: (editor: LexicalEditor) => void };
const style = (key: Style, name: Text, words: Text, Icon: LucideIcon): Option => ({ key, name, words, Icon, run: (editor) => setStyle(editor, key) });
const block = (key: Block, name: Text, words: Text, Icon: LucideIcon): Option => ({ key, name, words, Icon, isBlock: true, run: (editor) => insertBlock(editor, key) });

const OPTIONS: Option[] = [
  style('paragraph', 'paragraph', 'paragraphWords', Pilcrow),
  style('h1', 'heading1', 'headingWords', Heading1),
  style('h2', 'heading2', 'headingWords', Heading2),
  style('h3', 'heading3', 'headingWords', Heading3),
  style('bullet', 'bulletList', 'bulletListWords', List),
  style('number', 'numberList', 'numberListWords', ListOrdered),
  style('check', 'checkList', 'checkListWords', ListChecks),
  style('quote', 'quote', 'quoteWords', Quote),
  style('code', 'codeBlock', 'codeBlockWords', SquareCode),
  style('note', 'note', 'calloutWords', Info),
  style('tip', 'tip', 'calloutWords', Lightbulb),
  style('warning', 'warning', 'calloutWords', TriangleAlert),
  block('table', 'table', 'tableWords', Table2),
  block('chart', 'chart', 'chartWords', ChartColumn),
  block('toggle', 'toggle', 'toggleWords', ListCollapse),
  block('divider', 'divider', 'dividerWords', Minus),
  block('photo', 'photo', 'photoWords', ImagePlus),
  block('video', 'videoOrSound', 'videoWords', Clapperboard),
];
export const blockOptions = () => OPTIONS.filter((option) => option.key !== 'photo' || photos.canSave);

class Entry extends MenuOption {
  constructor(readonly option: Option) {
    super(option.key);
  }
}

/** Typing / offers blocks, and typing on finds one. */
export function SlashMenu() {
  const [editor] = useLexicalComposerContext();
  const [query, setQuery] = useState<string | null>(null);
  const matches = useBasicTypeaheadTriggerMatch('/', { allowWhitespace: true, minLength: 0 });
  const entries = useMemo(() => {
    const wanted = (query ?? '').trim().toLowerCase();
    return blockOptions().filter(({ name, words }) => `${t(name)}, ${t(words)}`.toLowerCase().includes(wanted)).map((option) => new Entry(option));
  }, [query]);
  const isCode = () => {
    const selection = $getSelection();
    return $isRangeSelection(selection) && !!$findMatchingParent(selection.anchor.getNode(), $isCodeNode);
  };
  return (
    <LexicalTypeaheadMenuPlugin<Entry>
      options={entries}
      onQueryChange={setQuery}
      triggerFn={(text) => (editor.isEditable() && !editor.read(isCode) ? matches(text, editor) : null)}
      onSelectOption={({ option }, typed, close) =>
        editor.update(() => {
          typed?.remove();
          option.run(editor);
          close();
        })}
      menuRenderFn={(anchor, { selectedIndex, selectOptionAndCleanUp, setHighlightedIndex }) =>
        anchor.current && entries.length
          ? createPortal(
              <div className="panel menu slash" role="listbox" aria-label={t('blocks')}>
                {entries.map((entry, at) => (
                  <button key={entry.key} id={`typeahead-item-${at}`} ref={(element) => entry.setRefElement(element)} type="button" role="option" tabIndex={-1} className="menu-item" aria-selected={selectedIndex === at}
                    onMouseEnter={() => setHighlightedIndex(at)} onMouseDown={(event) => event.preventDefault()}
                    onClick={() => {
                      setHighlightedIndex(at);
                      selectOptionAndCleanUp(entry);
                    }}>
                    <entry.option.Icon aria-hidden /><span>{t(entry.option.name)}</span>
                  </button>
                ))}
              </div>,
              anchor.current,
            )
          : null}
    />
  );
}
