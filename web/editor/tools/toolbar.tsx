import { REDO_COMMAND, UNDO_COMMAND, type LexicalEditor } from 'lexical';
import { Bold, ChevronDown, Code, Highlighter, ImagePlus, Italic, Link2, List, ListChecks, ListOrdered, Plus, Redo2, SquareCode, Strikethrough, Underline, Undo2, type LucideIcon } from 'lucide-react';
import { EDIT_LINK, insertBlock, setStyle, setTextSize, toggleMark, type Mark } from '../actions';
import { isCallout } from '../markdown/document';
import { photos } from '../photos';
import type { State, Style } from '../protocol';
import { t, type Text } from '../texts';
import { Menu, MenuChoice, MenuChoices, MenuContent, MenuItem, MenuTrigger } from '../ui/menu';
import { blockOptions } from './slash';

export const STYLES: [Style, Text][] = [['paragraph', 'paragraph'], ['h1', 'heading1'], ['h2', 'heading2'], ['h3', 'heading3'], ['quote', 'quote'], ['code', 'codeBlock']];
const SIZES = ['12px', '14px', '16px', '18px', '24px', '32px'];
const MARKS: [Mark, Text, string, LucideIcon][] = [
  ['bold', 'bold', '⌘B', Bold], ['italic', 'italic', '⌘I', Italic], ['underline', 'underline', '⌘U', Underline], ['strikethrough', 'strikethrough', '', Strikethrough], ['highlight', 'highlight', '⇧⌘E', Highlighter], ['code', 'inlineCode', '', Code],
];
const LISTS: [Style, Text, LucideIcon][] = [['bullet', 'bulletList', List], ['number', 'numberList', ListOrdered], ['check', 'checkList', ListChecks]];

function Tool({ Icon, name, keys = '', on, disabled, onClick }: { Icon: LucideIcon; name: string; keys?: string; on?: boolean; disabled?: boolean; onClick: () => void }) {
  // Pressing a tool leaves the cursor in the text.
  return (
    <button type="button" className="tool" title={`${name} ${keys}`.trim()} aria-label={name} aria-pressed={on} disabled={disabled} onMouseDown={(event) => event.preventDefault()} onClick={onClick}>
      <Icon aria-hidden />
    </button>
  );
}

export function Toolbar({ editor, state }: { editor: LexicalEditor; state: State }) {
  const styleName = STYLES.find(([style]) => style === state.style)?.[1] ?? (['bullet', 'number', 'check'].includes(state.style) ? 'list' : /^h[4-6]$/.test(state.style) ? 'smallHeading' : isCallout(state.style) ? state.style : 'style');
  // The cursor goes back into the text when a menu closes.
  const back = (event: Event) => {
    event.preventDefault();
    editor.focus();
  };
  return (
    <div className="toolbar" role="toolbar" aria-label={t('formatting')}>
      <Menu>
        <MenuTrigger className="tool wide-tool" title={t('style')} aria-label={`${t('style')}: ${t(styleName)}`}>{t(styleName)}<ChevronDown aria-hidden /></MenuTrigger>
        <MenuContent onCloseAutoFocus={back}>
          <MenuChoices value={state.style} onValueChange={(style) => setStyle(editor, style as Style)}>
            {STYLES.map(([style, name]) => <MenuChoice key={style} value={style}><span className={`style-${style}`}>{t(name)}</span></MenuChoice>)}
          </MenuChoices>
        </MenuContent>
      </Menu>
      <Menu>
        <MenuTrigger className="tool wide-tool" title={t('textSize')} aria-label={`${t('textSize')}: ${state.textSize.replace('px', '') || t('standardSize')}`}>{state.textSize.replace('px', '') || t('size')}<ChevronDown aria-hidden /></MenuTrigger>
        <MenuContent onCloseAutoFocus={back}>
          <MenuChoices value={state.textSize} onValueChange={(size) => setTextSize(editor, size)}>
            {['', ...SIZES].map((size) => <MenuChoice key={size} value={size}>{size.replace('px', '') || t('standardSize')}</MenuChoice>)}
          </MenuChoices>
        </MenuContent>
      </Menu>
      <span className="tool-line" />
      {MARKS.map(([mark, name, keys, Icon]) => <Tool key={mark} Icon={Icon} name={t(name)} keys={keys} on={state[mark]} onClick={() => toggleMark(editor, mark)} />)}
      <Tool Icon={Link2} name={t('link')} keys="⌘K" on={!!state.link} onClick={() => editor.dispatchCommand(EDIT_LINK, undefined)} />
      <span className="tool-line" />
      {LISTS.map(([style, name, Icon]) => <Tool key={style} Icon={Icon} name={t(name)} on={state.style === style} onClick={() => setStyle(editor, style)} />)}
      <Tool Icon={SquareCode} name={t('codeBlock')} on={state.style === 'code'} onClick={() => setStyle(editor, state.style === 'code' ? 'paragraph' : 'code')} />
      <span className="tool-line" />
      {photos.canSave && <Tool Icon={ImagePlus} name={t('addPhotos')} onClick={() => insertBlock(editor, 'photo')} />}
      <Menu>
        <MenuTrigger className="tool" title={t('blocks')} aria-label={t('blocks')}><Plus aria-hidden /></MenuTrigger>
        <MenuContent onCloseAutoFocus={back}>
          {blockOptions().filter((option) => option.isBlock).map(({ key, name, Icon, run }) => <MenuItem key={key} onSelect={() => run(editor)}><Icon aria-hidden />{t(name)}</MenuItem>)}
        </MenuContent>
      </Menu>
      <span className="tool-line" />
      <Tool Icon={Undo2} name={t('undo')} keys="⌘Z" disabled={!state.canUndo} onClick={() => editor.dispatchCommand(UNDO_COMMAND, undefined)} />
      <Tool Icon={Redo2} name={t('redo')} keys="⇧⌘Z" disabled={!state.canRedo} onClick={() => editor.dispatchCommand(REDO_COMMAND, undefined)} />
    </div>
  );
}
