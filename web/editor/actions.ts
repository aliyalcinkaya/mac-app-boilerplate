import { $createCodeNode, $isCodeNode } from '@lexical/code-core';
import { $isLinkNode } from '@lexical/link';
import { $isListNode, INSERT_CHECK_LIST_COMMAND, INSERT_ORDERED_LIST_COMMAND, INSERT_UNORDERED_LIST_COMMAND, ListNode, REMOVE_LIST_COMMAND } from '@lexical/list';
import { $createHorizontalRuleNode } from '@lexical/react/LexicalHorizontalRuleNode';
import { $createHeadingNode, $createQuoteNode, $isHeadingNode, $isQuoteNode } from '@lexical/rich-text';
import { $getSelectionStyleValueForProperty, $patchStyleText, $setBlocksType } from '@lexical/selection';
import { $findMatchingParent, $getNearestNodeOfType } from '@lexical/utils';
import { $createParagraphNode, $getRoot, $getSelection, $isParagraphNode, $isRangeSelection, createCommand, FORMAT_TEXT_COMMAND, type LexicalCommand, type LexicalEditor, type RangeSelection } from 'lexical';
import { $calloutOf, $createCallout } from './blocks/callout';
import { choosePhotos } from './blocks/image';
import { $insertToggle } from './blocks/toggle';
import { isCallout } from './markdown/document';
import type { Block, State, Style } from './protocol';
import { markCell, writtenCell } from './table/marks';
import { $insertBlock, $insertChart, $insertTable } from './table/node';

// What the toolbar, the / menu and the app's own menus can do to the text.

export const EDIT_LINK: LexicalCommand<void> = createCommand('EDIT_LINK');
export const ADD_VIDEO: LexicalCommand<void> = createCommand('ADD_VIDEO');
export type Mark = 'bold' | 'italic' | 'underline' | 'strikethrough' | 'highlight' | 'code';

export function toggleMark(editor: LexicalEditor, mark: Mark) {
  if (!editor.isEditable()) return;
  const cell = writtenCell();
  if (cell) return markCell(cell, mark);
  editor.update(() => {
    if (!$getSelection()) $getRoot().selectEnd();
    editor.dispatchCommand(FORMAT_TEXT_COMMAND, mark);
  });
}

const LISTS = { bullet: INSERT_UNORDERED_LIST_COMMAND, number: INSERT_ORDERED_LIST_COMMAND, check: INSERT_CHECK_LIST_COMMAND };

function $selected() {
  const selection = $getSelection() ?? $getRoot().selectEnd();
  return $isRangeSelection(selection) ? selection : null;
}

export function setStyle(editor: LexicalEditor, style: Style) {
  if (!editor.isEditable()) return;
  editor.update(() => {
    const selection = $selected();
    if (!selection) return;
    const now = $styleOf(selection);
    if (style === 'bullet' || style === 'number' || style === 'check') {
      // Choosing the list the text is in already takes it out again.
      editor.dispatchCommand(now === style ? REMOVE_LIST_COMMAND : LISTS[style], undefined);
    } else if (style === 'code' && !selection.isCollapsed()) {
      const text = selection.getTextContent();
      selection.insertNodes([$createCodeNode()]);
      const inside = $getSelection();
      if ($isRangeSelection(inside)) inside.insertRawText(text);
    } else {
      const make = () => (style === 'paragraph' ? $createParagraphNode() : style === 'quote' ? $createQuoteNode() : isCallout(style) ? $createCallout(style) : style === 'code' ? $createCodeNode() : $createHeadingNode(style));
      $setBlocksType(selection, make);
    }
  });
}

export function insertBlock(editor: LexicalEditor, block: Block) {
  if (!editor.isEditable()) return;
  if (block === 'photo') return void choosePhotos(editor);
  if (block === 'video') return void editor.dispatchCommand(ADD_VIDEO, undefined);
  editor.update(() => {
    if (!$selected()) return;
    if (block === 'toggle') $insertToggle();
    else if (block === 'table') $insertTable();
    else if (block === 'chart') $insertChart();
    else {
      const rule = $createHorizontalRuleNode();
      $insertBlock(rule);
      rule.selectNext(0, 0);
    }
  });
}

export function setTextSize(editor: LexicalEditor, size: string) {
  if (!editor.isEditable() || (size && !/^\d{1,3}px$/.test(size))) return;
  editor.update(() => {
    const selection = $getSelection();
    if ($isRangeSelection(selection)) $patchStyleText(selection, { 'font-size': size || null });
  });
}

function $styleOf(selection: RangeSelection): State['style'] {
  const node = selection.anchor.getNode(), block = node.getTopLevelElement();
  if ($isHeadingNode(block)) return block.getTag();
  if ($isQuoteNode(block)) return $calloutOf(block) ?? 'quote';
  if ($isCodeNode(block)) return 'code';
  if ($isListNode(block)) return $getNearestNodeOfType(node, ListNode)?.getListType() ?? 'bullet';
  return $isParagraphNode(block) ? 'paragraph' : 'other';
}

export type Marks = Pick<State, Mark | 'link' | 'style' | 'textSize' | 'hasSelection' | 'isEmpty'>;
export const NO_MARKS: Marks = { bold: false, italic: false, underline: false, strikethrough: false, highlight: false, code: false, link: null, style: 'other', textSize: '', hasSelection: false, isEmpty: true };

export function $marks(): Marks {
  const selection = $getSelection(), root = $getRoot(), first = root.getFirstChild();
  const isEmpty = root.getChildrenSize() < 2 && (!first || ($isParagraphNode(first) && first.isEmpty()));
  if (!$isRangeSelection(selection)) return { ...NO_MARKS, isEmpty, hasSelection: !!selection };
  return {
    bold: selection.hasFormat('bold'),
    italic: selection.hasFormat('italic'),
    underline: selection.hasFormat('underline'),
    strikethrough: selection.hasFormat('strikethrough'),
    highlight: selection.hasFormat('highlight'),
    code: selection.hasFormat('code'),
    link: $findMatchingParent(selection.anchor.getNode(), $isLinkNode)?.getURL() ?? null,
    style: $styleOf(selection),
    textSize: $getSelectionStyleValueForProperty(selection, 'font-size', ''),
    hasSelection: !selection.isCollapsed(),
    isEmpty,
  };
}
